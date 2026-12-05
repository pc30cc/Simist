package com.example.simcompanion.protocol

import com.example.simcompanion.protocol.v1.CapabilityId
import com.example.simcompanion.protocol.v1.CapabilityReport
import com.example.simcompanion.protocol.v1.CapabilityState
import com.example.simcompanion.protocol.v1.Channel
import com.example.simcompanion.protocol.v1.CloseReason
import com.example.simcompanion.protocol.v1.Direction
import com.example.simcompanion.protocol.v1.Envelope
import com.example.simcompanion.protocol.v1.Heartbeat
import com.example.simcompanion.protocol.v1.Hello
import com.example.simcompanion.protocol.v1.PeerRole
import com.example.simcompanion.protocol.v1.Ping
import com.example.simcompanion.protocol.v1.Pong
import com.example.simcompanion.protocol.v1.Ready
import com.example.simcompanion.protocol.v1.SyntheticEvent
import com.google.protobuf.ByteString
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import kotlin.random.Random

/** LK1 driver (LINK.md sections 5 and 9) over an in-memory transport with a virtual clock. */
class LinkDriverTest {

    // ---- Virtual clock ----

    private class FakeClock : LinkClock {
        private class Entry(val due: Long, val order: Int, val task: () -> Unit) { var cancelled = false }

        var now = 0L
        private var order = 0
        private val entries = mutableListOf<Entry>()

        override fun nowMs() = now
        override fun schedule(delayMs: Long, task: () -> Unit): LinkTimer {
            val e = Entry(now + delayMs, order++, task)
            entries += e
            return LinkTimer { e.cancelled = true }
        }

        /** Run every timer due within [ms], in time order, calling [between] after each. */
        fun advance(ms: Long, between: () -> Unit = {}) {
            val end = now + ms
            while (true) {
                val next = entries.filter { !it.cancelled && it.due <= end }
                    .minWithOrNull(compareBy<Entry>({ it.due }, { it.order })) ?: break
                entries.remove(next)
                now = maxOf(now, next.due) // an overdue timer (after jump) runs late, at the current time
                next.task()
                between()
            }
            now = end
        }

        /** Time passes while nothing runs: the whole process was paused (SIGSTOP, freezer). */
        fun jump(ms: Long) { now += ms }
    }

    // ---- In-memory link: units are delivered when the test pumps the network ----

    private class Net {
        val pending = ArrayDeque<() -> Unit>()
        /** Units vanish: the connection stays up while nothing gets through (device run, TEST_RESULTS #82). */
        var blackHole = false
        /** Delivery pauses; units wait, in order, until it ends. */
        var stalled = false
        /** Units are delivered inside send(): a peer's records can queue up while its driver is busy. */
        var synchronous = false
        fun pump() {
            var guard = 0
            while (!stalled && pending.isNotEmpty()) {
                check(++guard < 100_000) { "network did not settle" }
                pending.removeFirst().invoke()
            }
        }
    }

    private class PipeEnd(private val net: Net, override val maxUnitBytes: Int = 182) : UnitTransport {
        lateinit var peer: PipeEnd
        private var handler: ((ByteArray) -> Unit)? = null
        var closed = false
        val sentUnits = mutableListOf<ByteArray>()
        /** Runs inside send(), after the unit is taken: a transport failing inside the send (device run 20261205-125741 B4). */
        var onSend: (() -> Unit)? = null

        override fun send(unit: ByteArray) {
            check(!closed) { "send on a closed transport" }
            sentUnits += unit
            onSend?.invoke()
            if (net.blackHole) return
            val p = peer
            if (net.synchronous && !net.stalled) {
                if (!p.closed) p.handler?.invoke(unit)
                return
            }
            net.pending.addLast { if (!p.closed) p.handler?.invoke(unit) }
        }

        override fun onReceive(handler: (ByteArray) -> Unit) { this.handler = handler }
        override fun close() { closed = true }
    }

    private class Recorder : LinkDriver.Listener {
        val states = mutableListOf<LinkState>()
        val indications = mutableListOf<LinkIndication?>()
        var ready: NegotiationOutcome.Agreed? = null
        var readyCount = 0
        var peerCapabilities: List<CapabilityReport> = emptyList()
        var authenticated: Boolean? = null
        val envelopes = mutableListOf<Envelope>()
        val diagnostics = mutableListOf<String>()
        /** Pairing codes and READYs in call order: "code NNNNNN" / "ready". */
        val readyAndCodes = mutableListOf<String>()

        override fun onStatus(state: LinkState, indication: LinkIndication?) { states += state; indications += indication }
        override fun onReady(agreed: NegotiationOutcome.Agreed, peerCapabilities: List<CapabilityReport>, authenticated: Boolean) {
            ready = agreed; readyCount++; this.peerCapabilities = peerCapabilities; this.authenticated = authenticated
            readyAndCodes += "ready"
        }
        override fun onPairingConfirmed(code: String) { readyAndCodes += "code $code" }
        override fun onEnvelope(envelope: Envelope) { envelopes += envelope }
        override fun onDiagnostic(line: String) { diagnostics += line }
    }

    /** Gateway (peripheral) and companion (central) drivers over one simulated BLE world. */
    private class World(
        seed: Int = 7,
        gwAuth: LinkAuthenticator = DevelopmentNoAuthentication,
        coAuth: LinkAuthenticator = DevelopmentNoAuthentication,
        coRenewal: SessionRenewalPolicy? = null,
    ) {
        val clock = FakeClock()
        val net = Net()
        var advertising = false
        var scanning = false
        var reportedThisScan = false
        var reachable = true
        /** The gateway's disconnect request is ignored: the radio link stays up (on the phones, TEST_RESULTS #106). */
        var gatewayDisconnectIgnored = false
        var gwEnd: PipeEnd? = null
        var coEnd: PipeEnd? = null
        var advertiseStarts = 0
        var connects = 0
        var gwErased = 0
        val gwRec = Recorder()
        val coRec = Recorder()

        val gwPort = object : LinkPort {
            override fun startDiscovery() { advertising = true; advertiseStarts++ }
            override fun stopDiscovery() { advertising = false }
            override fun openConnection() {}
            override fun closeConnection() { if (!gatewayDisconnectIgnored) breakLink(fromGateway = true) }
            override fun eraseTrust() { gwErased++ }
        }
        val coPort = object : LinkPort {
            override fun startDiscovery() { scanning = true; reportedThisScan = false }
            override fun stopDiscovery() { scanning = false }
            override fun openConnection() { net.pending.addLast { connect() } }
            override fun closeConnection() { breakLink(fromGateway = false) }
            override fun eraseTrust() {}
        }

        val gwCaps = listOf(
            CapabilityReport.newBuilder().setId(CapabilityId.CAPABILITY_ID_LOCAL_TRANSPORT)
                .setState(CapabilityState.CAPABILITY_STATE_PREREQUISITES_PRESENT).build(),
        )
        val gateway = LinkDriver(
            PeerRole.PEER_ROLE_ANDROID_GATEWAY, gwPort, clock, gwAuth, "0.1.0 (1)",
            capabilities = { gwCaps }, random = Random(seed), restartDiscoveryWhenIdle = true, listener = gwRec,
        )
        val companion = LinkDriver(
            PeerRole.PEER_ROLE_IOS_COMPANION, coPort, clock, coAuth, "0.1.0 (1)",
            random = Random(seed + 1), sessionRenewal = coRenewal, listener = coRec,
        )

        private fun connect() {
            connects++
            if (!reachable || !advertising) {
                companion.onConnectFailed()
                return
            }
            val g = PipeEnd(net)
            val c = PipeEnd(net)
            g.peer = c
            c.peer = g
            gwEnd = g
            coEnd = c
            // The peripheral learns of the central when it subscribes, just before the central is told.
            gateway.onConnected(g)
            companion.onConnected(c)
        }

        fun breakLink(fromGateway: Boolean) {
            val g = gwEnd ?: return
            val c = coEnd ?: return
            gwEnd = null
            coEnd = null
            if (fromGateway) {
                net.pending.addLast { companion.onLinkLost(c) }
            } else {
                net.pending.addLast { gateway.onLinkLost(g) }
            }
        }

        /** The radio drops the connection: both sides are told. */
        fun radioLoss() {
            val g = gwEnd ?: return
            val c = coEnd ?: return
            gwEnd = null
            coEnd = null
            g.close()
            c.close()
            gateway.onLinkLost(g)
            companion.onLinkLost(c)
        }

        /** Deliver everything in flight, and let the scanner see an advertising gateway. */
        fun settle() {
            var guard = 0
            while (true) {
                check(++guard < 10_000) { "world did not settle" }
                net.pump()
                if (scanning && advertising && reachable && !reportedThisScan && gwEnd == null) {
                    reportedThisScan = true
                    companion.onPeerFound()
                    continue
                }
                if (net.pending.isEmpty() || net.stalled) return
            }
        }

        fun advance(ms: Long) = clock.advance(ms) { settle() }
    }

    private fun readyWorld(): World {
        val w = World()
        w.gateway.start()
        w.companion.start()
        w.settle()
        assertEquals(LinkState.READY, w.gateway.state)
        assertEquals(LinkState.READY, w.companion.state)
        return w
    }

    // ---- Lifecycle ----

    @Test
    fun bothRolesReachReadyThroughNv1() {
        val w = readyWorld()
        assertEquals(
            listOf(LinkState.DISCOVERING, LinkState.CONNECTING, LinkState.AUTHENTICATING, LinkState.NEGOTIATING, LinkState.READY),
            w.coRec.states,
        )
        assertEquals(
            listOf(LinkState.DISCOVERING, LinkState.CONNECTING, LinkState.AUTHENTICATING, LinkState.NEGOTIATING, LinkState.READY),
            w.gwRec.states,
        )
        val agreed = w.coRec.ready!!
        assertEquals(1u, agreed.major)
        // Both builds advertise minor 1 (the catalogue, MESSAGES.md; WS-C wired both apps).
        assertEquals(1u, agreed.minor)
        assertEquals(ProtocolVersion.MINOR.toUInt(), agreed.minor)
        assertEquals(ProtocolLimits.MAX_RECORD_BYTES.toUInt(), agreed.sendMaxRecordBytes)
        assertEquals(w.gwCaps, w.coRec.peerCapabilities, "the companion received the gateway's capabilities")
        assertEquals(false, w.coRec.authenticated, "DevelopmentNoAuthentication is never an authenticated session")
        assertEquals(false, w.gwRec.authenticated)
        assertTrue(w.coRec.diagnostics.any { "UNAUTHENTICATED" in it })
        assertFalse(w.advertising, "the gateway stops advertising once a central is connected")
        assertFalse(w.scanning)
    }

    @Test
    fun readyCarriesApplicationEnvelopesAndAnswersPing() {
        val w = readyWorld()
        assertTrue(w.companion.send(LinkFraming.Channel.CONTROL) { it.setHeartbeat(Heartbeat.newBuilder().setSentSessionMs(5)) })
        assertTrue(w.companion.send(LinkFraming.Channel.CONTROL) { it.setPing(Ping.newBuilder().setNonce(ByteString.copyFromUtf8("n1"))) })
        w.settle()
        assertEquals(emptyList<Envelope>(), w.gwRec.envelopes, "Heartbeat (liveness) and Ping are the driver's, not the app's")
        val pong = w.coRec.envelopes.single()
        assertEquals(Envelope.BodyCase.PONG, pong.bodyCase)
        assertEquals("n1", pong.pong.nonce.toStringUtf8())
        assertEquals(Direction.DIRECTION_GATEWAY_TO_COMPANION, pong.direction)
        // Hello, Capabilities, Ready, then Pong: the fourth envelope from the gateway in this session.
        assertEquals(4L, pong.sequence)
    }

    @Test
    fun manyPingsAreAnsweredInOrderAndBulkBodiesAreRefusedPerMessage() {
        val w = readyWorld()
        repeat(50) { i ->
            assertTrue(w.companion.send(LinkFraming.Channel.CONTROL) { it.setPing(Ping.newBuilder().setNonce(ByteString.copyFromUtf8("n$i"))) })
        }
        w.settle()
        assertEquals((0 until 50).map { "n$it" }, w.coRec.envelopes.map { it.pong.nonce.toStringUtf8() })
        // EV1 v1 defines no body for the BULK channel: rejected per message (BODY_NOT_ALLOWED), session kept.
        assertTrue(w.companion.send(LinkFraming.Channel.BULK) { it.setPing(Ping.newBuilder().setNonce(ByteString.copyFromUtf8("b"))) })
        w.settle()
        assertEquals(50, w.coRec.envelopes.size)
        assertEquals(LinkState.READY, w.gateway.state)
        assertTrue(w.gwRec.diagnostics.any { "BODY_NOT_ALLOWED" in it })
    }

    // ---- Liveness (LINK.md 5.1, ADR-0009 decision 4): idle silence is never a failure; probes are bounded ----

    private fun synthetic(seq: Int): (Envelope.Builder) -> Unit = {
        it.setProtocolMinor(1).setSyntheticEvent(SyntheticEvent.newBuilder().setSeq(seq).setSentSessionMs(1_000L * seq))
    }

    @Test
    fun anIdleSessionStaysReadyForTenMinutesWithoutRecords() {
        // A suspended iPhone app sends nothing (EV-B04-LIFE-1): the gateway must not end a healthy LE link for that.
        val w = readyWorld()
        val gwBefore = w.gwEnd!!.sentUnits.size
        val coBefore = w.coEnd!!.sentUnits.size
        w.advance(600_000)
        assertEquals(LinkState.READY, w.companion.state)
        assertEquals(LinkState.READY, w.gateway.state)
        assertFalse(LinkState.DEGRADED in w.coRec.states || LinkState.DEGRADED in w.gwRec.states)
        assertEquals(gwBefore, w.gwEnd!!.sentUnits.size, "no heartbeat, no ping: nobody requires one")
        assertEquals(coBefore, w.coEnd!!.sentUnits.size)
        assertEquals(1, w.coRec.readyCount)
        assertFalse(w.gwRec.diagnostics.any { "quality dropped" in it })
    }

    @Test
    fun anUnansweredProbeDegradesThenReconnects() {
        val w = readyWorld()
        w.net.blackHole = true
        w.gateway.probe()
        w.advance(LinkPolicy.PROBE_REPLY_MS - 1L)
        assertEquals(LinkState.READY, w.gateway.state, "the Pong is not late yet")
        w.advance(1L)
        assertEquals(LinkState.DEGRADED, w.gateway.state)
        assertTrue(w.gwRec.diagnostics.contains("no Pong within ${LinkPolicy.PROBE_REPLY_MS} ms: link quality dropped"))
        assertEquals(LinkIndication.DEGRADED, w.gwRec.indications.last())
        assertEquals(LinkState.READY, w.companion.state, "the companion judges nothing it did not ask for")
        w.advance(LinkPolicy.DEGRADED_GRACE_MS.toLong())
        assertTrue(LinkState.RECONNECTING in w.gwRec.states)
        w.net.blackHole = false
        w.radioLoss() // the companion learns of the loss from the LE link (here: the radio drops it)
        w.advance(30_000)
        assertEquals(LinkState.READY, w.companion.state)
        assertEquals(LinkState.READY, w.gateway.state)
        assertEquals(2, w.gwRec.readyCount)
        assertEquals(2, w.coRec.readyCount)
    }

    @Test
    fun anAcknowledgedEventThatIsAnsweredStaysReady() {
        val w = readyWorld()
        for (seq in 1..3) {
            assertTrue(w.gateway.sendAcknowledged(LinkFraming.Channel.CONTROL, synthetic(seq)))
            w.settle()
            w.advance(300_000) // long silences between events
        }
        assertEquals(listOf(1, 2, 3), w.coRec.envelopes.map { it.syntheticEvent.seq }, "each event reached the app once")
        assertTrue(w.gwRec.envelopes.isEmpty(), "the probes' Pongs are consumed by the driver")
        assertEquals(LinkState.READY, w.gateway.state)
        assertEquals(LinkState.READY, w.companion.state)
        assertFalse(LinkState.DEGRADED in w.gwRec.states)
        assertEquals(1, w.gwRec.readyCount)
    }

    @Test
    fun anAcknowledgedEventThatIsNotAnsweredDegrades() {
        val w = readyWorld()
        w.net.blackHole = true
        assertTrue(w.gateway.sendAcknowledged(LinkFraming.Channel.CONTROL, synthetic(1)))
        w.advance(LinkPolicy.PROBE_REPLY_MS.toLong())
        assertEquals(LinkState.DEGRADED, w.gateway.state)
        w.advance(LinkPolicy.DEGRADED_GRACE_MS.toLong())
        assertEquals(LinkState.RECONNECTING, w.gateway.state)
    }

    @Test
    fun anAcknowledgedEventIsNotSentBeforeReady() {
        val w = World()
        val outcomes = mutableListOf<LinkDriver.Acknowledgement>()
        assertFalse(w.gateway.sendAcknowledged(LinkFraming.Channel.CONTROL, synthetic(1)) { outcomes += it })
        w.advance(60_000)
        assertTrue(outcomes.isEmpty(), "a refused send has no outcome to tell")
    }

    // ---- The outcome of an acknowledged send (device run 20261205-125741 B3/B4: the gateway logged a lost event as sent) ----

    @Test
    fun anAcknowledgedEventIsToldOnceWhenItsPongArrives() {
        val w = readyWorld()
        val outcomes = mutableListOf<LinkDriver.Acknowledgement>()
        assertTrue(w.gateway.sendAcknowledged(LinkFraming.Channel.CONTROL, synthetic(1)) { outcomes += it })
        w.settle()
        assertTrue(outcomes.isEmpty(), "told from a timer of its own, not from inside the driver")
        w.advance(0)
        assertEquals(listOf(LinkDriver.Acknowledgement.ACKNOWLEDGED), outcomes)
        w.advance(600_000)
        assertEquals(listOf(LinkDriver.Acknowledgement.ACKNOWLEDGED), outcomes, "once")
        assertEquals(listOf(1), w.coRec.envelopes.map { it.syntheticEvent.seq })
    }

    @Test
    fun aMissedPongIsToldNoPongOnceAndStillDegrades() {
        val w = readyWorld()
        w.net.stalled = true
        val outcomes = mutableListOf<LinkDriver.Acknowledgement>()
        assertTrue(w.gateway.sendAcknowledged(LinkFraming.Channel.CONTROL, synthetic(1)) { outcomes += it })
        w.advance(LinkPolicy.PROBE_REPLY_MS - 1L)
        assertTrue(outcomes.isEmpty())
        w.advance(1L)
        assertEquals(listOf(LinkDriver.Acknowledgement.NO_PONG), outcomes)
        assertEquals(LinkState.DEGRADED, w.gateway.state, "QualityDropped still fires")
        // The late Pong is consumed (the link recovers) but the outcome stays.
        w.net.stalled = false
        w.settle()
        w.advance(60_000)
        assertEquals(LinkState.READY, w.gateway.state)
        assertEquals(listOf(LinkDriver.Acknowledgement.NO_PONG), outcomes)
        assertTrue(w.gwRec.envelopes.isEmpty(), "the late Pong did not reach the app")
    }

    @Test
    fun theOldestProbeDeadlineTellsEveryWaitingProbeNoPong() {
        // The driver's semantics, kept on purpose: when the oldest waiting probe's deadline passes, every probe still
        // waiting is told NO_PONG at once, also one sent later whose own window has not ended. So the gateway's SYNTH line
        // gives the time each event waited (SyntheticEventSenderTest), not "no Pong within probe_reply_ms".
        val w = readyWorld()
        w.net.stalled = true
        val t0 = w.clock.nowMs()
        val told = mutableListOf<String>()
        for (seq in 1..3) {
            if (seq > 1) w.advance(2_000)
            assertTrue(w.gateway.sendAcknowledged(LinkFraming.Channel.CONTROL, synthetic(seq)) { told += "$seq $it at ${w.clock.nowMs() - t0}" })
        }
        w.advance(LinkPolicy.PROBE_REPLY_MS - 4_000L - 1L) // 1 ms before the first probe's deadline
        assertTrue(told.isEmpty())
        w.advance(1L)
        val at = LinkPolicy.PROBE_REPLY_MS.toLong()
        assertEquals(listOf("1 NO_PONG at $at", "2 NO_PONG at $at", "3 NO_PONG at $at"), told)
        w.advance(60_000)
        assertEquals(3, told.size, "each is told once")
    }

    @Test
    fun aMissedPongIsNotToldAgainWhenTheSessionEnds() {
        val w = readyWorld()
        w.net.blackHole = true
        val outcomes = mutableListOf<LinkDriver.Acknowledgement>()
        assertTrue(w.gateway.sendAcknowledged(LinkFraming.Channel.CONTROL, synthetic(1)) { outcomes += it })
        w.advance(LinkPolicy.PROBE_REPLY_MS + LinkPolicy.DEGRADED_GRACE_MS.toLong())
        assertEquals(LinkState.RECONNECTING, w.gateway.state)
        assertEquals(listOf(LinkDriver.Acknowledgement.NO_PONG), outcomes)
    }

    @Test
    fun aLostLinkTellsSessionEndedExactlyOnce() {
        val w = readyWorld()
        w.net.stalled = true
        val outcomes = mutableListOf<LinkDriver.Acknowledgement>()
        assertTrue(w.gateway.sendAcknowledged(LinkFraming.Channel.CONTROL, synthetic(1)) { outcomes += it })
        w.radioLoss()
        assertTrue(outcomes.isEmpty(), "not inside the loss either")
        w.net.stalled = false
        w.advance(60_000) // reconnects: a new session
        assertEquals(LinkState.READY, w.gateway.state)
        assertEquals(2, w.gwRec.readyCount)
        assertEquals(listOf(LinkDriver.Acknowledgement.SESSION_ENDED), outcomes)
    }

    @Test
    fun aTransportFailureInsideTheSendIsToldSessionEndedAfterTheCall() {
        // Device run 20261205-125741 B4: notifyCharacteristicChanged failed inside the send, the session ended before the
        // send returned, and sendAcknowledged still returned true; the probe then had no session to go out on.
        val w = readyWorld()
        val g = w.gwEnd!!
        g.onSend = { g.onSend = null; w.radioLoss() }
        val outcomes = mutableListOf<LinkDriver.Acknowledgement>()
        assertTrue(w.gateway.sendAcknowledged(LinkFraming.Channel.CONTROL, synthetic(1)) { outcomes += it }, "the record was handed to the transport")
        assertEquals(LinkState.RECONNECTING, w.gateway.state)
        assertTrue(outcomes.isEmpty(), "never told inside the call")
        w.advance(0)
        assertEquals(listOf(LinkDriver.Acknowledgement.SESSION_ENDED), outcomes)
        w.advance(60_000)
        assertEquals(listOf(LinkDriver.Acknowledgement.SESSION_ENDED), outcomes)
    }

    @Test
    fun aLateProbeDeadlineKeepsTheOutcomeWaiting() {
        val w = readyWorld()
        w.net.stalled = true
        val outcomes = mutableListOf<LinkDriver.Acknowledgement>()
        assertTrue(w.gateway.sendAcknowledged(LinkFraming.Channel.CONTROL, synthetic(1)) { outcomes += it })
        w.clock.jump(LinkPolicy.PROBE_REPLY_MS + 10_000L)
        w.advance(0) // the overdue deadline gives the Pong a new window
        assertTrue(outcomes.isEmpty())
        w.net.stalled = false
        w.settle()
        w.advance(0)
        assertEquals(listOf(LinkDriver.Acknowledgement.ACKNOWLEDGED), outcomes)
    }

    @Test
    fun aLaterPongAnswersEveryEarlierAcknowledgedEvent() {
        val s = Scripted()
        s.hello(minor = 1)
        s.send { it.setReady(Ready.getDefaultInstance()) }
        assertEquals(LinkState.READY, s.driver.state)
        val outcomes = mutableListOf<String>()
        assertTrue(s.driver.sendAcknowledged(LinkFraming.Channel.CONTROL, synthetic(1)) { outcomes += "1 $it" })
        assertTrue(s.driver.sendAcknowledged(LinkFraming.Channel.CONTROL, synthetic(2)) { outcomes += "2 $it" })
        s.net.pump()
        val pings = s.received.filter { it.bodyCase == Envelope.BodyCase.PING }
        assertEquals(2, pings.size)
        // Only the second probe is answered: records arrive in order, so its Pong also answers the first.
        s.send { it.setCorrelationId(pings[1].messageId).setPong(Pong.newBuilder().setNonce(pings[1].ping.nonce)) }
        s.clock.advance(0)
        assertEquals(listOf("1 ACKNOWLEDGED", "2 ACKNOWLEDGED"), outcomes)
        s.clock.advance(60_000)
        assertEquals(2, outcomes.size)
        assertEquals(LinkState.READY, s.driver.state)
    }

    @Test
    fun aStalledLinkRecoversWithoutReconnecting() {
        val w = readyWorld()
        w.net.stalled = true
        w.gateway.probe()
        w.advance(LinkPolicy.PROBE_REPLY_MS + 1_000L)
        assertEquals(LinkState.DEGRADED, w.gateway.state)
        w.net.stalled = false
        w.settle()
        assertEquals(LinkState.READY, w.gateway.state)
        assertEquals(1, w.gwRec.readyCount, "the same session continues")
        assertTrue(w.gwRec.diagnostics.contains("record received: link quality recovered"))
        assertTrue(w.coRec.envelopes.isEmpty() && w.gwRec.envelopes.isEmpty(), "probe Pongs are consumed by the driver")
        w.advance(60_000)
        assertEquals(LinkState.READY, w.gateway.state)
        assertEquals(1, w.gwRec.readyCount)
    }

    @Test
    fun aLateTimerAfterASuspensionDoesNotDegrade() {
        // TEST_RESULTS #87: a paused process's overdue check ran before the peer's queued records. A probe deadline
        // that runs late gives the Pong a new window instead of counting the pause as a failure.
        val w = readyWorld()
        w.net.stalled = true
        w.gateway.probe()
        w.clock.jump(LinkPolicy.PROBE_REPLY_MS + 10_000L)
        w.advance(0) // the overdue deadline runs first, the Pong still queued
        assertEquals(LinkState.READY, w.gateway.state)
        assertTrue(w.gwRec.diagnostics.any { it.startsWith("probe deadline ran") })
        w.net.stalled = false
        w.settle()
        w.advance(60_000)
        assertEquals(LinkState.READY, w.gateway.state)
        assertEquals(LinkState.READY, w.companion.state)
        assertEquals(1, w.gwRec.readyCount)
        assertFalse(w.gwRec.diagnostics.any { "quality dropped" in it })
    }

    @Test
    fun aLateProbeDeadlineStillCatchesADeadPeer() {
        val w = readyWorld()
        w.net.blackHole = true
        w.gateway.probe()
        w.clock.jump(LinkPolicy.PROBE_REPLY_MS + 10_000L)
        w.advance(0)
        assertEquals(LinkState.READY, w.gateway.state)
        w.advance(LinkPolicy.PROBE_REPLY_MS.toLong())
        assertEquals(LinkState.DEGRADED, w.gateway.state)
        w.advance(LinkPolicy.DEGRADED_GRACE_MS.toLong())
        assertEquals(LinkState.RECONNECTING, w.gateway.state)
    }

    @Test
    fun aLateGraceTimerAfterASuspensionWaitsForThePeer() {
        val w = readyWorld()
        w.net.stalled = true
        w.gateway.probe()
        w.advance(LinkPolicy.PROBE_REPLY_MS.toLong())
        assertEquals(LinkState.DEGRADED, w.gateway.state)
        w.clock.jump(LinkPolicy.DEGRADED_GRACE_MS + 10_000L)
        w.advance(0)
        assertEquals(LinkState.DEGRADED, w.gateway.state, "a grace that ran out while this side was paused is extended")
        assertTrue(w.gwRec.diagnostics.any { it.startsWith("DEGRADED timer ran") })
        w.net.stalled = false
        w.settle()
        assertEquals(LinkState.READY, w.gateway.state)
        assertEquals(1, w.gwRec.readyCount)
    }

    @Test
    fun aLateReconnectAttemptTimerDoesNotUseUpTheAttempts() {
        // ADR-0009 decision 5: suspended time is never counted as failed attempts.
        val w = readyWorld()
        w.reachable = false
        w.radioLoss()
        w.advance(1_000) // attempt 1 is running: scanning, nothing found
        assertEquals(LinkState.RECONNECTING, w.companion.state)
        repeat(10) {
            w.clock.jump(LinkPolicy.CONNECT_TIMEOUT_MS + 60_000L)
            w.advance(0)
        }
        assertEquals(LinkState.RECONNECTING, w.companion.state)
        assertTrue(w.coRec.diagnostics.any { "timer ran" in it && it.endsWith("the attempt continues") })
        assertFalse(w.coRec.diagnostics.any { it.startsWith("reconnect attempt 2/") }, "still the first attempt")
        w.reachable = true
        w.advance(30_000)
        assertEquals(LinkState.READY, w.companion.state)
    }

    @Test
    fun aRecordOfAnOlderConnectionIsDroppedAfterAReconnect() {
        // Epoch guard (LINK.md 3): a reconnected link never accepts what an older connection carries.
        val w = readyWorld()
        val oldGw = w.gwEnd!!
        val oldCo = w.coEnd!!
        val before = oldGw.sentUnits.size
        assertTrue(w.gateway.send(LinkFraming.Channel.CONTROL, synthetic(7)))
        val eventUnits = oldGw.sentUnits.drop(before)
        w.settle()
        assertEquals(1, w.coRec.envelopes.size)
        w.radioLoss()
        w.advance(1_000)
        assertEquals(LinkState.READY, w.companion.state)
        // The old connection delivers its record once more (a late callback of a superseded transport).
        oldGw.closed = false
        oldCo.closed = false
        eventUnits.forEach { oldGw.send(it) }
        w.settle()
        assertEquals(1, w.coRec.envelopes.size, "nothing of the old connection reaches the app")
        assertEquals(LinkState.READY, w.companion.state)
        assertEquals(2, w.coRec.readyCount)
    }

    @Test
    fun aNewConnectionAlwaysRunsANewHandshake() {
        // ADR-0009 decision 3 / 4: a restored or reconnected BLE link is never a valid session.
        val gwAuth = CountingAuth()
        val coAuth = CountingAuth()
        val w = World(gwAuth = gwAuth, coAuth = coAuth)
        w.gateway.start()
        w.companion.start()
        w.settle()
        repeat(3) {
            w.radioLoss()
            w.advance(30_000)
            assertEquals(LinkState.READY, w.companion.state)
            assertEquals(LinkState.READY, w.gateway.state)
        }
        // Every READY came from its own handshake (a refused connection may add one more), and every older session's
        // keys were freed once.
        assertEquals(4, w.coRec.readyCount)
        assertEquals(4, w.gwRec.readyCount)
        assertTrue(coAuth.made >= 4 && gwAuth.made >= 4)
        assertEquals((1 until coAuth.made).toList(), coAuth.closes, "each old session's keys were freed")
        val made = coAuth.made
        // A connection that turns up while a session runs (e.g. a restored peripheral) is closed, not adopted.
        val stray = PipeEnd(w.net)
        w.companion.onConnected(stray)
        w.settle()
        assertTrue(stray.closed)
        assertEquals(made, coAuth.made)
        assertEquals(LinkState.READY, w.companion.state)
    }

    @Test
    fun sendBeforeReadyIsRefused() {
        val w = World()
        assertFalse(w.companion.send(LinkFraming.Channel.CONTROL) { it.setHeartbeat(Heartbeat.getDefaultInstance()) })
    }

    @Test
    fun radioLossReconnectsWithAFreshSession() {
        val w = readyWorld()
        w.radioLoss()
        assertEquals(LinkState.RECONNECTING, w.companion.state)
        assertEquals(LinkState.RECONNECTING, w.gateway.state)
        // First attempt: 500 ms +/- 25 %, then scan, connect, handshake, NV1.
        w.advance(1_000)
        assertEquals(LinkState.READY, w.companion.state)
        assertEquals(LinkState.READY, w.gateway.state)
        assertEquals(2, w.coRec.readyCount)
        assertEquals(2, w.gwRec.readyCount)
        // Sequence numbers restart with the new session, so a fresh EV1 receiver accepts them.
        assertTrue(w.companion.send(LinkFraming.Channel.CONTROL) { it.setPing(Ping.newBuilder().setNonce(ByteString.copyFromUtf8("x"))) })
        w.settle()
        assertEquals(4L, w.coRec.envelopes.last().sequence)
    }

    @Test
    fun gatewayUserDisconnectStopsTheCompanion() {
        val w = readyWorld()
        w.gateway.stop()
        w.settle()
        // stop() sends Close(USER_DISCONNECT) first, so the companion stops too; a local stop is never undone.
        assertEquals(LinkState.DISCONNECTED, w.companion.state)
        assertEquals(LinkState.DISCONNECTED, w.gateway.state)
        assertFalse(w.advertising)
    }

    @Test
    fun closeSessionEndsTheSessionOnBothSidesEvenWhenTheRadioLinkStays() {
        val w = readyWorld()
        w.gatewayDisconnectIgnored = true
        val old = w.gwEnd!!
        w.gateway.closeSession()
        w.settle()
        // The gateway stopped using the old connection at once; its Close told the companion, which dropped the session
        // instead of keeping it alive with Pings that the gateway would no longer answer.
        assertTrue(old.closed)
        assertTrue(w.gwRec.diagnostics.any { it == "session closed by this side" })
        assertTrue(w.coRec.diagnostics.any { "peer closed: CLOSE_REASON_SHUTDOWN" in it })
        assertEquals(LinkState.RECONNECTING, w.companion.state)
        // A fresh session follows (here the world authenticates nobody; with Noise the gateway decides, PAIRING.md 8).
        w.advance(1_000)
        assertEquals(LinkState.READY, w.companion.state)
        assertEquals(LinkState.READY, w.gateway.state)
        assertEquals(2, w.coRec.readyCount)
        assertEquals(2, w.gwRec.readyCount)
    }

    @Test
    fun closeSessionWithoutAConnectionDoesNothing() {
        val w = World()
        w.gateway.start()
        w.settle()
        w.gateway.closeSession()
        w.settle()
        assertEquals(LinkState.DISCOVERING, w.gateway.state)
        assertFalse(w.gwRec.diagnostics.any { it == "session closed by this side" })
    }

    @Test
    fun companionUserDisconnectLeavesTheGatewayAdvertising() {
        val w = readyWorld()
        w.companion.stop()
        w.settle()
        assertEquals(LinkState.DISCONNECTED, w.companion.state)
        assertEquals(LinkState.DISCOVERING, w.gateway.state)
        assertTrue(w.advertising)
        assertTrue(w.gwRec.diagnostics.any { "CLOSE_REASON_USER_DISCONNECT" in it })
    }

    @Test
    fun reconnectGivesUpAfterSixAttemptsAndTheGatewayKeepsWaiting() {
        val w = readyWorld()
        w.reachable = false
        w.radioLoss()
        // Worst case: six attempts of backoff (<= 16 s * 1.25) plus a 10 s attempt window each.
        w.advance(6 * (20_000 + 10_000).toLong())
        assertEquals(LinkState.DISCONNECTED, w.companion.state)
        val tries = w.coRec.diagnostics.count { it.startsWith("reconnect attempt") && it.contains(" in ") }
        assertEquals(LinkPolicy.RECONNECT_MAX_ATTEMPTS, tries)
        assertTrue(w.gwRec.states.contains(LinkState.DISCONNECTED))
        assertEquals(LinkState.DISCOVERING, w.gateway.state, "restartDiscoveryWhenIdle re-advertises after exhaustion")
        // The companion's user starts again once the gateway is back.
        w.reachable = true
        w.companion.start()
        w.settle()
        assertEquals(LinkState.READY, w.companion.state)
        assertEquals(LinkState.READY, w.gateway.state)
    }

    @Test
    fun discoveryTimeoutStopsTheCompanionButNotTheGateway() {
        val w = World()
        w.companion.start()
        w.advance(LinkPolicy.DISCOVERY_TIMEOUT_MS.toLong())
        assertEquals(LinkState.DISCONNECTED, w.companion.state)
        assertFalse(w.scanning)

        w.gateway.start()
        w.advance(LinkPolicy.DISCOVERY_TIMEOUT_MS.toLong() * 3)
        assertEquals(LinkState.DISCOVERING, w.gateway.state)
        assertEquals(4, w.advertiseStarts, "advertising restarts after each discovery timeout")
    }

    @Test
    fun staleLinkLossFromAnOlderConnectionIsIgnored() {
        val w = readyWorld()
        val old = w.coEnd!!
        w.radioLoss()
        w.advance(1_000)
        assertEquals(LinkState.READY, w.companion.state)
        w.companion.onLinkLost(old)
        w.settle()
        assertEquals(LinkState.READY, w.companion.state)
        assertTrue(w.coRec.diagnostics.any { "superseded" in it })
    }

    @Test
    fun revokeErasesTrustAndIsTerminal() {
        val w = readyWorld()
        w.gateway.revoke()
        w.settle()
        assertEquals(LinkState.REVOKED, w.gateway.state)
        assertEquals(1, w.gwErased)
        assertEquals(LinkState.RECONNECTING, w.companion.state, "the companion only sees the link drop")
    }

    // ---- NV1 and EV1 failures against a scripted peer ----

    /** A gateway driver connected to a scripted companion that speaks raw records. */
    private class Scripted {
        val clock = FakeClock()
        val net = Net()
        val rec = Recorder()
        var closes = 0
        val port = object : LinkPort {
            override fun startDiscovery() {}
            override fun stopDiscovery() {}
            override fun openConnection() {}
            override fun closeConnection() { closes++ }
            override fun eraseTrust() {}
        }
        val driver = LinkDriver(
            PeerRole.PEER_ROLE_ANDROID_GATEWAY, port, clock, DevelopmentNoAuthentication, "0.1.0 (1)",
            random = Random(3), listener = rec,
        )
        val g = PipeEnd(net)
        val c = PipeEnd(net)
        val peer: RecordLink
        val received = mutableListOf<Envelope>()
        private var seq = 0L

        init {
            g.peer = c
            c.peer = g
            peer = RecordLink(c)
            peer.onRecord = { _, bytes -> received += Envelope.parseFrom(bytes) }
            driver.start()
            driver.onConnected(g)
            net.pump()
        }

        fun send(fill: (Envelope.Builder) -> Unit) {
            val b = Envelope.newBuilder()
                .setProtocolMajor(1)
                .setMessageId(ByteString.copyFrom(Random(seq.toInt()).nextBytes(16)))
                .setSessionId(ByteString.copyFrom(DevelopmentNoAuthentication.SESSION_ID))
                .setDirection(Direction.DIRECTION_COMPANION_TO_GATEWAY)
                .setChannel(Channel.CHANNEL_CONTROL)
                .setSequence(++seq)
            fill(b)
            peer.send(LinkFraming.Channel.CONTROL, b.build().toByteArray())
            net.pump()
        }

        fun hello(min: Int = 1, max: Int = 1, minor: Int = 0) = send {
            it.setHello(
                Hello.newBuilder().setRole(PeerRole.PEER_ROLE_IOS_COMPANION).setMinProtocolMajor(min)
                    .setMaxProtocolMajor(max).setMaxProtocolMinor(minor).setAppVersion("9.9").setMaxRecordBytes(4096),
            )
        }
    }

    @Test
    fun gatewaySendsHelloFirstWithItsOffer() {
        val s = Scripted()
        assertEquals(LinkState.NEGOTIATING, s.driver.state)
        val hello = s.received.single()
        assertEquals(Envelope.BodyCase.HELLO, hello.bodyCase)
        assertEquals(1L, hello.sequence)
        assertEquals(PeerRole.PEER_ROLE_ANDROID_GATEWAY, hello.hello.role)
        assertEquals(ProtocolLimits.MAX_RECORD_BYTES, hello.hello.maxRecordBytes)
        assertEquals("0.1.0 (1)", hello.hello.appVersion)
        assertEquals(ByteString.copyFrom(DevelopmentNoAuthentication.SESSION_ID), hello.sessionId)
    }

    @Test
    fun agreedLimitIsThePeersReceiveLimit() {
        val s = Scripted()
        s.hello()
        s.send { it.setReady(Ready.getDefaultInstance()) }
        assertEquals(LinkState.READY, s.driver.state)
        assertEquals(4096u, s.rec.ready!!.sendMaxRecordBytes)
        assertEquals(
            listOf(Envelope.BodyCase.HELLO, Envelope.BodyCase.CAPABILITIES, Envelope.BodyCase.READY),
            s.received.map { it.bodyCase },
        )
        // A record above the peer's 4096-byte limit is refused locally and nothing is sent.
        val before = s.received.size
        val big = ByteString.copyFrom(ByteArray(5_000))
        assertFalse(s.driver.send(LinkFraming.Channel.CONTROL) { it.setPing(Ping.newBuilder().setNonce(big)) })
        s.net.pump()
        assertEquals(before, s.received.size)
        assertTrue(s.rec.diagnostics.any { "exceeds the peer's limit of 4096 B" in it })
    }

    @Test
    fun incompatibleMajorIsClosedWithProtocolError() {
        val s = Scripted()
        s.hello(min = 2, max = 2)
        assertEquals(LinkState.DISCONNECTED, s.driver.state)
        val close = s.received.last()
        assertEquals(Envelope.BodyCase.CLOSE, close.bodyCase)
        assertEquals(CloseReason.CLOSE_REASON_PROTOCOL_ERROR, close.close.reason)
        assertTrue(s.rec.diagnostics.any { "NV1 rejected: LOCAL_TOO_OLD" in it })
        assertTrue(s.g.closed)
    }

    @Test
    fun readyBeforeHelloIsAProtocolFailure() {
        val s = Scripted()
        s.send { it.setReady(Ready.getDefaultInstance()) }
        assertEquals(LinkState.DISCONNECTED, s.driver.state)
        assertEquals(CloseReason.CLOSE_REASON_PROTOCOL_ERROR, s.received.last().close.reason)
    }

    @Test
    fun applicationMessageBeforeReadyIsAProtocolFailure() {
        val s = Scripted()
        s.hello()
        s.send { it.setPing(Ping.newBuilder().setNonce(ByteString.copyFromUtf8("p"))) }
        assertEquals(LinkState.DISCONNECTED, s.driver.state)
    }

    @Test
    fun ev1ViolationWhileNegotiatingFailsTheSession() {
        val s = Scripted()
        // Wrong session id: fatal under EV1.
        s.send {
            it.setSessionId(ByteString.copyFrom(ByteArray(16) { 1 }))
                .setHello(Hello.newBuilder().setRole(PeerRole.PEER_ROLE_IOS_COMPANION).setMinProtocolMajor(1)
                    .setMaxProtocolMajor(1).setAppVersion("1").setMaxRecordBytes(4096))
        }
        assertEquals(LinkState.DISCONNECTED, s.driver.state)
        assertTrue(s.rec.diagnostics.any { it.startsWith("protocol failure: EV1") })
    }

    @Test
    fun silentPeerTimesOutIntoReconnect() {
        val s = Scripted()
        s.clock.advance(LinkPolicy.NEGOTIATE_TIMEOUT_MS.toLong() - 1)
        assertEquals(LinkState.NEGOTIATING, s.driver.state)
        s.clock.advance(1)
        assertEquals(LinkState.RECONNECTING, s.driver.state)
        assertTrue(s.g.closed, "the timed-out connection is dropped")
    }

    @Test
    fun ev1MessageRejectionAfterReadyIsIgnored() {
        val s = Scripted()
        s.hello()
        s.send { it.setReady(Ready.getDefaultInstance()) }
        // A Pong without correlation id is a per-message EV1 rejection: dropped, the session stays up.
        s.send { it.setPong(com.example.simcompanion.protocol.v1.Pong.newBuilder().setNonce(ByteString.copyFromUtf8("q"))) }
        assertEquals(LinkState.READY, s.driver.state)
        assertTrue(s.rec.envelopes.isEmpty())
    }

    @Test
    fun malformedRecordAfterReadyReconnects() {
        val s = Scripted()
        s.hello()
        s.send { it.setReady(Ready.getDefaultInstance()) }
        s.peer.send(LinkFraming.Channel.CONTROL, byteArrayOf(0x7f, 0x01))
        s.net.pump()
        assertEquals(LinkState.RECONNECTING, s.driver.state)
    }

    @Test
    fun handshakeFailureIsDefinitive() {
        val failing = object : LinkAuthenticator {
            override fun start(
                localRole: PeerRole,
                send: (LinkFraming.Channel, ByteArray) -> Unit,
                done: (HandshakeResult) -> Unit,
            ): Handshake {
                done(HandshakeResult.Failure("wrong peer"))
                return object : Handshake {
                    override fun onRecord(channel: LinkFraming.Channel, record: ByteArray) {}
                    override fun cancel() {}
                }
            }
        }
        val rec = Recorder()
        val net = Net()
        val d = LinkDriver(
            PeerRole.PEER_ROLE_ANDROID_GATEWAY,
            object : LinkPort {
                override fun startDiscovery() {}
                override fun stopDiscovery() {}
                override fun openConnection() {}
                override fun closeConnection() {}
                override fun eraseTrust() {}
            },
            FakeClock(), failing, "1", listener = rec,
        )
        val g = PipeEnd(net)
        g.peer = PipeEnd(net).also { it.peer = g }
        d.start()
        d.onConnected(g)
        assertEquals(LinkState.DISCONNECTED, d.state)
        assertTrue(rec.diagnostics.any { "handshake failed: wrong peer" in it })
    }

    // ---- Backoff ----

    @Test
    fun backoffDoublesUpToTheCapWithBoundedJitter() {
        val mid = (1..8).map { ReconnectBackoff.delayMs(it, 0.5) }
        assertEquals(listOf(500L, 1_000L, 2_000L, 4_000L, 8_000L, 16_000L, 16_000L, 16_000L), mid)
        assertEquals(375L, ReconnectBackoff.delayMs(1, 0.0))
        assertEquals(625L, ReconnectBackoff.delayMs(1, 1.0))
        assertEquals(20_000L, ReconnectBackoff.delayMs(6, 1.0))
        assertEquals(16_000L, ReconnectBackoff.delayMs(1000, 0.5), "no overflow for large attempt numbers")
    }

    // ---- Noise authenticator (ADR-0005 candidate A) with a stand-in engine ----

    private fun noiseWorld(gwSecret: Int = 7, coSecret: Int = 7): Triple<World, ToyNoiseKeyring, ToyNoiseKeyring> {
        val gw = ToyNoiseKeyring(gwSecret)
        val co = ToyNoiseKeyring(coSecret)
        return Triple(World(gwAuth = NoiseLinkAuthenticator(gw), coAuth = NoiseLinkAuthenticator(co)), gw, co)
    }

    @Test
    fun noiseAuthenticatorReachesReadyWithAnAuthenticatedSession() {
        val (w, gw, co) = noiseWorld()
        w.gateway.start()
        w.companion.start()
        w.settle()
        assertEquals(LinkState.READY, w.gateway.state)
        assertEquals(LinkState.READY, w.companion.state)
        assertEquals(true, w.coRec.authenticated)
        assertEquals(true, w.gwRec.authenticated)
        assertEquals(listOf(NoiseMode.PAIRING), co.modes)
        assertEquals(listOf(NoiseMode.PAIRING), gw.modes)
        assertFalse(w.coRec.diagnostics.any { "UNAUTHENTICATED" in it })
    }

    @Test
    fun aSessionRecordRightBehindTheLastHandshakeMessageIsNotLost() {
        // With synchronous delivery the companion's Hello is queued at the gateway behind the last
        // handshake message, before the gateway has processed it (as on a phone's Bluetooth thread).
        val (w, _, _) = noiseWorld()
        w.net.synchronous = true
        w.gateway.start()
        w.companion.start()
        w.settle()
        assertEquals(LinkState.READY, w.gateway.state, w.gwRec.diagnostics.joinToString("\n"))
        assertEquals(LinkState.READY, w.companion.state)
    }

    @Test
    fun aFailedNoiseHandshakeIsDefinitiveAndNeverReachesReady() {
        val (w, _, _) = noiseWorld(gwSecret = 7, coSecret = 8)
        w.gateway.start()
        w.companion.start()
        w.settle()
        w.advance(60_000)
        assertTrue(w.gwRec.diagnostics.any { it.startsWith("handshake failed: noise") }, w.gwRec.diagnostics.joinToString("\n"))
        assertEquals(0, w.gwRec.readyCount)
        assertEquals(0, w.coRec.readyCount)
    }

    private val pause = Regex("waiting for a new connection in (\\d+) ms \\(failure (\\d+) in a row\\)")

    /** (pause ms, failure number) of every pause the gateway announced. */
    private fun World.gatewayPauses() = gwRec.diagnostics.mapNotNull { pause.find(it) }
        .map { it.groupValues[1].toLong() to it.groupValues[2].toInt() }

    @Test
    fun aFailedHandshakeLeavesTheGatewayWaitingForAFreshConnection() {
        val (w, _, co) = noiseWorld(gwSecret = 7, coSecret = 8)
        w.gateway.start()
        w.companion.start()
        w.settle()
        assertEquals(LinkState.DISCONNECTED, w.gateway.state, "the failed connection is dropped")
        assertEquals(listOf(500L to 1), w.gatewayPauses())
        assertEquals(1, w.advertiseStarts)
        w.advance(499)
        assertEquals(1, w.advertiseStarts, "not before the pause is over")
        w.advance(1)
        assertEquals(2, w.advertiseStarts, "advertising again after 500 ms")

        // The companion keeps reconnecting (a lost link while authenticating is transient for it); every attempt
        // fails at the gateway with fresh state, and the gateway's pause doubles each time up to the backoff cap.
        w.advance(6 * 30_000L)
        assertEquals(LinkState.DISCONNECTED, w.companion.state)
        val pauses = w.gatewayPauses()
        assertTrue(pauses.size >= 3, "$pauses")
        pauses.forEachIndexed { i, (ms, n) ->
            assertEquals(i + 1, n)
            assertEquals(minOf(LinkPolicy.RECONNECT_MAX_BACKOFF_MS.toLong(), LinkPolicy.RECONNECT_BASE_BACKOFF_MS.toLong() shl i), ms)
        }
        assertEquals(0, w.gwRec.readyCount)
        assertEquals(LinkState.DISCOVERING, w.gateway.state, "still waiting for its companion")

        // The right companion is served, and READY resets the count.
        co.secret = 7
        w.companion.start()
        w.settle()
        assertEquals(LinkState.READY, w.gateway.state)
        assertEquals(LinkState.READY, w.companion.state)
        co.secret = 9
        w.radioLoss()
        w.advance(30_000)
        assertEquals(500L to 1, w.gatewayPauses()[pauses.size], "the count starts again after READY")
    }

    @Test
    fun stopDuringThePauseAfterAFailureKeepsTheGatewayStopped() {
        val (w, _, _) = noiseWorld(gwSecret = 7, coSecret = 8)
        w.gateway.start()
        w.companion.start()
        w.settle()
        w.companion.stop()
        w.gateway.stop()
        w.advance(60_000)
        assertEquals(1, w.advertiseStarts)
        assertEquals(LinkState.DISCONNECTED, w.gateway.state)
    }

    @Test
    fun theReportingKeyringNamesEachHandshake() {
        val lines = mutableListOf<String>()
        val w = World(
            gwAuth = NoiseLinkAuthenticator(ReportingNoiseKeyring(ToyNoiseKeyring(7)) { lines += "gw $it" }),
            coAuth = NoiseLinkAuthenticator(ReportingNoiseKeyring(ToyNoiseKeyring(7)) { lines += "co $it" }),
        )
        w.gateway.start()
        w.companion.start()
        w.settle()
        w.radioLoss()
        w.advance(30_000)
        assertEquals(LinkState.READY, w.companion.state)
        val opened = ": first record from the peer opened"
        assertEquals(
            listOf(
                "co Noise PAIRING as initiator", "gw Noise PAIRING as responder",
                "gw Noise PAIRING confirmed as responder$opened", "co Noise PAIRING confirmed as initiator$opened",
                // KK: the gateway writes the last handshake message, so its first record reaches the companion first.
                "co Noise RECONNECT as initiator", "gw Noise RECONNECT as responder",
                "co Noise RECONNECT confirmed as initiator$opened", "gw Noise RECONNECT confirmed as responder$opened",
            ),
            lines,
        )
        val none = ReportingNoiseKeyring(object : NoiseKeyring {
            override fun initiatorMode() = NoiseMode.PAIRING
            override fun newHandshake(mode: NoiseMode, initiator: Boolean, prologue: ByteArray): NoiseHandshakeEngine? = null
            override fun pairingBinding(): ByteArray? = null
        }) { lines += it }
        assertNull(none.newHandshake(NoiseMode.RECONNECT, false, ByteArray(0)))
        assertEquals("Noise RECONNECT as responder: no keys for it", lines.last())
    }

    @Test
    fun aWrongPskIsSeenOnlyByTheGatewaySoTheCompanionNeverPinsAndPairsAgain() {
        // XKpsk3: the PSK enters at message 3, which the companion writes; its own handshake finishes and only the
        // gateway sees the wrong PSK (EV-B02-LK1N-2 N5). The companion must not pin the gateway then, or it would
        // only ever try RECONNECT, which a gateway that never paired with it refuses.
        val (w, gw, co) = noiseWorld()
        co.psk = 5
        w.gateway.start()
        w.companion.start()
        w.settle()
        assertTrue(w.gwRec.diagnostics.any { it.startsWith("handshake failed: noise") }, "${w.gwRec.diagnostics}")
        assertFalse(w.coRec.diagnostics.any { it.contains("handshake failed") }, "the companion's handshake finished")
        assertFalse(co.pinned, "nothing from the gateway opened, so the companion has not pinned it")
        w.advance(3 * 30_000)
        assertEquals(0, w.coRec.readyCount + w.gwRec.readyCount)
        assertTrue(co.modes.size >= 2 && co.modes.all { it == NoiseMode.PAIRING }, "it pairs again, never RECONNECT: ${co.modes}")
        assertFalse(co.pinned)
        assertTrue(co.confirmations.isEmpty() && gw.confirmations.isEmpty())
        // Its finished handshake has a code, but no code is logged or given to the app before key confirmation
        // (device run on d2b9f07, P5: the companion logged codes of handshakes the gateway had refused).
        assertFalse(w.coRec.diagnostics.any { it.startsWith("pairing confirmation code") }, "${w.coRec.diagnostics}")
        assertTrue(w.coRec.readyAndCodes.isEmpty() && w.gwRec.readyAndCodes.isEmpty())

        // With the right PSK it pairs, pins once the gateway's first record opens, and reconnects with RECONNECT.
        co.psk = 0
        w.companion.stop()
        w.companion.start()
        w.advance(60_000)
        assertEquals(LinkState.READY, w.companion.state)
        assertEquals(LinkState.READY, w.gateway.state)
        assertTrue(co.pinned)
        assertEquals(listOf("PAIRING initiator"), co.confirmations)
        val coCodes = w.coRec.diagnostics.filter { it.startsWith("pairing confirmation code ") }
        assertTrue(coCodes.size == 1 && coCodes == w.gwRec.diagnostics.filter { it.startsWith("pairing confirmation code ") }, "$coCodes")
        w.radioLoss()
        w.advance(30_000)
        assertEquals(LinkState.READY, w.companion.state)
        assertEquals(NoiseMode.RECONNECT, co.modes.last())
    }

    @Test
    fun onlyTheFirstRecordThatOpensConfirmsTheSession() {
        val co = ToyNoiseKeyring(7)
        val gw = ToyNoiseKeyring(7)
        val results = mutableMapOf<String, HandshakeResult>()
        val queue = ArrayDeque<() -> Unit>()
        lateinit var coRun: Handshake
        lateinit var gwRun: Handshake
        gwRun = NoiseLinkAuthenticator(gw).start(PeerRole.PEER_ROLE_ANDROID_GATEWAY, { c, r -> queue.addLast { coRun.onRecord(c, r) } }) {
            results["gw"] = it
        }
        coRun = NoiseLinkAuthenticator(co).start(PeerRole.PEER_ROLE_IOS_COMPANION, { c, r -> queue.addLast { gwRun.onRecord(c, r) } }) {
            results["co"] = it
        }
        while (queue.isNotEmpty()) queue.removeFirst().invoke()
        val cs = (results["co"] as HandshakeResult.Success).session
        val gs = (results["gw"] as HandshakeResult.Success).session
        assertTrue(gw.pinned, "the responder pins when message 3 opens")
        assertFalse(co.pinned, "the initiator waits for the gateway's first record")
        assertNull(cs.open(byteArrayOf(9, 1, 2)), "not sealed by the gateway")
        assertTrue(co.confirmations.isEmpty() && !co.pinned, "a record that does not open confirms nothing")
        val msg = byteArrayOf(1, 2, 3)
        assertTrue(msg.contentEquals(cs.open(gs.seal(msg)!!)))
        assertTrue(msg.contentEquals(cs.open(gs.seal(msg)!!)))
        assertEquals(listOf("PAIRING initiator"), co.confirmations, "once per session")
        assertTrue(co.pinned)
        assertTrue(gw.confirmations.isEmpty(), "the gateway has opened nothing yet")
    }

    // ---- PB1 binding in the PAIRING prologue (PAIRING.md section 5) ----

    @Test
    fun aPairingPrologueCarriesThePb1BindingAndAReconnectPrologueDoesNot() {
        val (w, gw, co) = noiseWorld()
        val binding = PairingBootstrap.binding(1, 0, byteArrayOf(1, 2, 3, 4, 5, 6, 7, 8))
        gw.binding = binding
        co.binding = binding
        w.gateway.start()
        w.companion.start()
        w.settle()
        assertEquals(LinkState.READY, w.companion.state)
        val pairing = NoiseLinkAuthenticator.PROLOGUE + byteArrayOf(1) + "PB".toByteArray() + byteArrayOf(1, 0, 1, 2, 3, 4, 5, 6, 7, 8)
        assertTrue(pairing.contentEquals(co.prologues[0]) && pairing.contentEquals(gw.prologues[0]))
        w.radioLoss()
        w.advance(30_000)
        assertEquals(listOf(NoiseMode.PAIRING, NoiseMode.RECONNECT), co.modes)
        val reconnect = NoiseLinkAuthenticator.PROLOGUE + byteArrayOf(2)
        assertTrue(reconnect.contentEquals(co.prologues[1]) && reconnect.contentEquals(gw.prologues[1]))
    }

    @Test
    fun aCompanionHoldingAnotherAttemptsPayloadFailsAtTheGatewayAndNeverPins() {
        val (w, gw, co) = noiseWorld()
        gw.binding = PairingBootstrap.binding(1, 0, byteArrayOf(1, 2, 3, 4, 5, 6, 7, 8))
        co.binding = PairingBootstrap.binding(1, 0, byteArrayOf(1, 2, 3, 4, 5, 6, 7, 9))
        w.gateway.start()
        w.companion.start()
        w.advance(60_000)
        assertTrue(w.gwRec.diagnostics.any { it.startsWith("handshake failed: noise") }, "${w.gwRec.diagnostics}")
        assertEquals(0, w.coRec.readyCount + w.gwRec.readyCount)
        assertFalse(co.pinned || gw.pinned)
        assertTrue(gw.failures.isNotEmpty() && gw.failures.all { it == "PAIRING responder" }, "${gw.failures}")
    }

    @Test
    fun aGatewayWithoutAPairingWindowRefusesPairingAndCountsIt() {
        val (w, gw, co) = noiseWorld()
        gw.binding = null
        w.gateway.start()
        w.companion.start()
        w.advance(60_000)
        assertTrue(w.gwRec.diagnostics.any { it == "handshake failed: cannot run PAIRING: no pairing window" }, "${w.gwRec.diagnostics}")
        assertTrue(gw.modes.isEmpty(), "no handshake was created")
        assertEquals(0, w.coRec.readyCount + w.gwRec.readyCount)
        assertFalse(co.pinned)
        assertTrue(gw.failures.isNotEmpty() && gw.failures.all { it == "PAIRING responder" })
    }

    @Test
    fun aCompanionWithoutAScannedPayloadDoesNotStartAPairing() {
        val (w, _, co) = noiseWorld()
        co.binding = null
        w.gateway.start()
        w.companion.start()
        w.settle()
        assertTrue(w.coRec.diagnostics.any { it == "handshake failed: no pairing bootstrap for PAIRING" }, "${w.coRec.diagnostics}")
        assertTrue(co.modes.isEmpty())
        assertEquals(listOf("PAIRING initiator"), co.failures.distinct())
        assertEquals(0, w.coRec.readyCount)
    }

    @Test
    fun aBindingOfTheWrongSizeIsNotUsed() {
        val (w, gw, co) = noiseWorld()
        co.binding = ByteArray(PairingConstants.BINDING_BYTES - 1)
        gw.binding = ByteArray(PairingConstants.BINDING_BYTES + 1)
        w.gateway.start()
        w.companion.start()
        w.settle()
        assertTrue(w.coRec.diagnostics.any { it == "handshake failed: no pairing bootstrap for PAIRING" }, "${w.coRec.diagnostics}")
        assertTrue(co.modes.isEmpty() && gw.modes.isEmpty())
    }

    @Test
    fun aPairingLogsTheSameConfirmationCodeOnBothSidesAndAReconnectNone() {
        val (w, _, _) = noiseWorld()
        w.gateway.start()
        w.companion.start()
        w.settle()
        val coCodes = w.coRec.diagnostics.filter { it.startsWith("pairing confirmation code ") }
        val gwCodes = w.gwRec.diagnostics.filter { it.startsWith("pairing confirmation code ") }
        assertTrue(coCodes.size == 1 && coCodes == gwCodes, "$coCodes $gwCodes")
        val code = coCodes.single().removePrefix("pairing confirmation code ")
        // The app gets the code once, just before READY, on both sides.
        assertEquals(listOf("code $code", "ready"), w.coRec.readyAndCodes)
        assertEquals(listOf("code $code", "ready"), w.gwRec.readyAndCodes)
        w.radioLoss()
        w.advance(30_000)
        assertEquals(2, w.coRec.readyCount)
        assertEquals(1, w.coRec.diagnostics.count { it.startsWith("pairing confirmation code ") })
        assertEquals(listOf("code $code", "ready", "ready"), w.coRec.readyAndCodes, "a RECONNECT has no code")
        assertEquals(listOf("code $code", "ready", "ready"), w.gwRec.readyAndCodes)
    }

    @Test
    fun aReconnectRunsTheReconnectHandshake() {
        val (w, gw, co) = noiseWorld()
        w.gateway.start()
        w.companion.start()
        w.settle()
        w.radioLoss()
        w.advance(30_000)
        assertEquals(LinkState.READY, w.companion.state)
        assertEquals(2, w.coRec.readyCount)
        assertEquals(listOf(NoiseMode.PAIRING, NoiseMode.RECONNECT), co.modes)
        assertEquals(listOf(NoiseMode.PAIRING, NoiseMode.RECONNECT), gw.modes)
    }

    @Test
    fun eachSessionIsClosedOnceWhenItEnds() {
        // ADR-0005 item 5: the driver frees a session's keys when the session ends, not at garbage collection.
        val closes = mutableListOf<Int>()
        var made = 0
        val counting = object : LinkAuthenticator {
            override fun start(
                localRole: PeerRole,
                send: (LinkFraming.Channel, ByteArray) -> Unit,
                done: (HandshakeResult) -> Unit,
            ): Handshake {
                val n = ++made
                done(HandshakeResult.Success(SecureSession(DevelopmentNoAuthentication.SESSION_ID.copyOf(), true, seal = { it }, open = { it }, close = { closes += n })))
                return object : Handshake {
                    override fun onRecord(channel: LinkFraming.Channel, record: ByteArray) {}
                    override fun cancel() {}
                }
            }
        }
        val w = World(coAuth = counting)
        w.gateway.start()
        w.companion.start()
        w.settle()
        assertEquals(LinkState.READY, w.companion.state)
        assertEquals(emptyList<Int>(), closes, "a live session is not closed")
        w.radioLoss()
        w.advance(30_000)
        assertEquals(LinkState.READY, w.companion.state)
        assertEquals(2, made)
        assertEquals(listOf(1), closes, "the first session was closed once, when its link dropped")
        w.companion.stop()
        w.settle()
        assertEquals(listOf(1, 2), closes, "stop closes the second")
        w.companion.stop()
        w.settle()
        assertEquals(listOf(1, 2), closes, "never twice")
    }

    /** Counts sessions made and closed (each session's number, in close order). */
    private class CountingAuth : LinkAuthenticator {
        val closes = mutableListOf<Int>()
        var made = 0
        override fun start(
            localRole: PeerRole,
            send: (LinkFraming.Channel, ByteArray) -> Unit,
            done: (HandshakeResult) -> Unit,
        ): Handshake {
            val n = ++made
            done(HandshakeResult.Success(SecureSession(DevelopmentNoAuthentication.SESSION_ID.copyOf(), true, seal = { it }, open = { it }, close = { closes += n })))
            return object : Handshake {
                override fun onRecord(channel: LinkFraming.Channel, record: ByteArray) {}
                override fun cancel() {}
            }
        }
    }

    /**
     * Sessions whose records carry a counter that `open` checks, as Noise transport nonces do: a replayed record fails
     * to open. Each session (handshake) starts its counters at 0.
     */
    private class NonceAuth : LinkAuthenticator {
        var made = 0
        override fun start(
            localRole: PeerRole,
            send: (LinkFraming.Channel, ByteArray) -> Unit,
            done: (HandshakeResult) -> Unit,
        ): Handshake {
            made++
            var sent = 0L
            var expected = 0L
            done(
                HandshakeResult.Success(
                    SecureSession(
                        DevelopmentNoAuthentication.SESSION_ID.copyOf(), true,
                        seal = { p -> java.nio.ByteBuffer.allocate(8 + p.size).putLong(sent++).put(p).array() },
                        open = { c ->
                            if (c.size < 8 || java.nio.ByteBuffer.wrap(c).long != expected) null
                            else c.copyOfRange(8, c.size).also { expected++ }
                        },
                    ),
                ),
            )
            return object : Handshake {
                override fun onRecord(channel: LinkFraming.Channel, record: ByteArray) {}
                override fun cancel() {}
            }
        }
    }

    @Test
    fun aReplayedRecordIsRefusedAndNothingIsDeliveredTwice() {
        // GATES.md G1 open item 2: what the debug replay probe shows on the phones.
        val gwAuth = NonceAuth()
        val coAuth = NonceAuth()
        val w = World(gwAuth = gwAuth, coAuth = coAuth)
        w.companion.replayLastRecordForTest() // no session: nothing to replay
        w.settle()
        assertTrue(w.coRec.diagnostics.contains("replay probe: no record sent in this session yet"))
        w.gateway.start()
        w.companion.start()
        w.settle()
        assertEquals(LinkState.READY, w.companion.state)
        assertTrue(w.companion.send(LinkFraming.Channel.CONTROL) { it.setPing(Ping.newBuilder().setNonce(ByteString.copyFromUtf8("r1"))) })
        w.settle()
        w.companion.replayLastRecordForTest()
        w.settle()
        assertTrue(w.coRec.diagnostics.any { it.startsWith("replay probe: the last sealed record (") }, "${w.coRec.diagnostics}")
        assertTrue(w.gwRec.diagnostics.contains("protocol failure: record failed authentication"), "${w.gwRec.diagnostics}")
        w.advance(10_000)
        assertEquals(LinkState.READY, w.companion.state)
        assertEquals(LinkState.READY, w.gateway.state)
        assertEquals(2, gwAuth.made, "a new handshake made the new session")
        assertEquals(listOf("r1"), w.coRec.envelopes.filter { it.hasPong() }.map { it.pong.nonce.toStringUtf8() }, "answered once")
    }

    @Test
    fun anIdleSessionIsRenewedAfterItsMaximumAgeWithANewHandshake() {
        // D19 item 4: a long session gets fresh session keys through a new handshake from the stored pairing; no QR.
        val auth = CountingAuth()
        val w = World(coAuth = auth, coRenewal = SessionRenewalPolicy(60_000) { true })
        w.gateway.start()
        w.companion.start()
        w.settle()
        assertEquals(LinkState.READY, w.companion.state)
        w.advance(55_000)
        assertEquals(1, auth.made, "not renewed before its maximum age")
        assertEquals(emptyList<Int>(), auth.closes)
        w.advance(10_000)
        assertTrue(w.coRec.diagnostics.any { it.startsWith("session renewal: age ") }, "renewal logged")
        assertTrue(w.gwRec.diagnostics.any { "peer closed: CLOSE_REASON_SHUTDOWN" in it }, "the gateway was told")
        w.advance(5_000)
        assertEquals(LinkState.READY, w.companion.state)
        assertEquals(LinkState.READY, w.gateway.state)
        assertEquals(2, auth.made, "a new handshake made the new session")
        assertEquals(listOf(1), auth.closes, "the old session was closed once")
        assertEquals(2, w.coRec.readyCount)
        // The new session's age counts from its own READY: no second renewal right away.
        w.advance(50_000)
        assertEquals(2, auth.made)
    }

    @Test
    fun renewalWaitsWhileTheLinkIsInUse() {
        // D19 item 4: never cut an active call or a connection in use; renew once it is free.
        var inUse = true
        val auth = CountingAuth()
        val w = World(coAuth = auth, coRenewal = SessionRenewalPolicy(60_000) { !inUse })
        w.gateway.start()
        w.companion.start()
        w.settle()
        w.advance(180_000)
        assertEquals(LinkState.READY, w.companion.state)
        assertEquals(1, auth.made, "not renewed while in use")
        assertEquals(1, w.coRec.diagnostics.count { it.startsWith("session renewal due") && it.endsWith("deferred: the link is in use") })
        inUse = false
        w.advance(10_000)
        assertEquals(LinkState.READY, w.companion.state)
        assertEquals(2, auth.made, "renewed once free")
        assertEquals(listOf(1), auth.closes)
    }

    @Test
    fun withoutARenewalPolicyASessionIsNeverRenewed() {
        val auth = CountingAuth()
        val w = World(coAuth = auth)
        w.gateway.start()
        w.companion.start()
        w.settle()
        w.advance(2L * LinkPolicy.SESSION_MAX_AGE_MS)
        assertEquals(LinkState.READY, w.companion.state)
        assertEquals(1, auth.made)
        assertEquals(1, w.coRec.readyCount)
    }

    @Test
    fun anEnvelopeThatCannotBeSealedIsNotSent() {
        var sealCalls = 0
        val refusing = object : LinkAuthenticator {
            override fun start(
                localRole: PeerRole,
                send: (LinkFraming.Channel, ByteArray) -> Unit,
                done: (HandshakeResult) -> Unit,
            ): Handshake {
                done(HandshakeResult.Success(SecureSession(DevelopmentNoAuthentication.SESSION_ID.copyOf(), true, seal = { sealCalls++; null }, open = { it })))
                return object : Handshake {
                    override fun onRecord(channel: LinkFraming.Channel, record: ByteArray) {}
                    override fun cancel() {}
                }
            }
        }
        val w = World(coAuth = refusing)
        w.gateway.start()
        w.companion.start()
        w.settle()
        assertTrue(sealCalls >= 1)
        assertTrue(w.coRec.diagnostics.any { it.contains("could not be sealed: not sent") }, w.coRec.diagnostics.joinToString("\n"))
        assertEquals(LinkState.NEGOTIATING, w.companion.state)
    }
}
