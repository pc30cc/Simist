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
import org.junit.jupiter.api.Assertions.assertNotEquals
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
        /** Called after each state change, inside the driver's input (as the iPhone's session model's status handler is). */
        var onState: ((LinkState) -> Unit)? = null

        override fun onStatus(state: LinkState, indication: LinkIndication?) {
            states += state; indications += indication
            onState?.invoke(state)
        }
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
        separateGatewayClock: Boolean = false,
    ) {
        val clock = FakeClock()
        /** The gateway's clock: [clock] unless the world was made with a separate one (two phones, one asleep). */
        val gwClock = if (separateGatewayClock) FakeClock() else clock
        val net = Net()
        var advertising = false
        var scanning = false
        var reportedThisScan = false
        var reachable = true
        /** The gateway's disconnect request is ignored: the radio link stays up (on the phones, TEST_RESULTS #106). */
        var gatewayDisconnectIgnored = false
        var gwEnd: PipeEnd? = null
        var coEnd: PipeEnd? = null
        /** The gateway driver's end of every connection it was given, in order: what it handed to its transport. */
        val gwEnds = mutableListOf<PipeEnd>()
        /** At each of the gateway's closeConnection calls: how many gateway diagnostics had been logged before it. */
        val gwCloseAt = mutableListOf<Int>()
        var advertiseStarts = 0
        var connects = 0
        var gwErased = 0
        /** The companion's eraseTrust calls (LinkPort.eraseTrust: stored pairing material deleted). */
        var coErased = 0
        /** The gateway does not answer connects yet: openConnection leaves a pending connect ([answerConnect] ends it). */
        var connectsWait = false
        /** The companion asked to connect and the connect neither completed, failed nor was cancelled. */
        var connectPending = false
        /**
         * The companion asked to connect before its scan reported the gateway: as the iPhone's transport does, it connects
         * to the first gateway the scan reports (a refreshed pending connect); until then no connect is pending.
         */
        var connectAsked = false
        /** The start delays of the companion's connects issued with one (LinkPort.openConnection(startDelayMs)). */
        val startDelays = mutableListOf<Long>()
        /** When each connect reached the gateway (the gateway's clock), whether it then failed or not. */
        val connectTimes = mutableListOf<Long>()
        /** The current connect: a delayed start of a connect cancelled or re-issued since does nothing. */
        private var connectToken = 0
        /** The pending connect's link is up; service discovery and subscribing have not finished. */
        var linkUpPending = false
        /** The companion's closeConnection calls. */
        var coCloses = 0
        /** The companion's openConnection calls. */
        var coOpens = 0
        /** The gateway advertises, but every connect to it fails (a GATT server in a bad state, a disconnect at once). */
        var connectsFail = false
        /**
         * The gateway reports link up at the central's connection, before the central subscribes, as GatewayLinkSession
         * does since EV-B04-BG-3 F12 (here: at the companion's link up, else right before the connection), and a central
         * that goes before subscribing after that as a failed connect.
         */
        var gatewayReportsLinkUp = false
        /** The gateway was told of the pending connect's link up (it has not subscribed yet). */
        private var gwLinkUpTold = false
        /**
         * Instead of the gateway's driver, the LT1 echo test answers each connect: every unit comes back as it was sent
         * (EV-B04-BG-2 B12), so a companion's Noise handshake reads its own message 1 and rejects it.
         */
        var echoGateway = false
        /** Instead of the gateway's driver, a connection that never answers: the companion's handshake times out. */
        var silentGateway = false
        /** Connections to the echo or silent gateway, or to the stray responder. */
        var echoes = 0
        /**
         * A second peripheral that advertises the service, next to the gateway or instead of it: any responder that
         * sends every unit back (the LT1 echo test of an unpaired gateway, a hostile peer: anything that advertises the
         * public service UUID, review round 6). A scan reports it before the gateway.
         */
        var strayAdvertising = false
        /** Connections to the stray responder. */
        var strayConnects = 0
        /**
         * The identity (iOS: the CoreBluetooth identifier, derived from the over-the-air address) the stray advertises
         * with now: "stray" unless a test changes it (a new address, or the paired gateway's own address: review round 7).
         */
        var strayIdentity: () -> String = { "stray" }
        /**
         * The peers the companion's port passes over (LinkPort.excludeLastPeer), each with the end of its window, as the
         * iPhone's port keeps them (CentralLinkRules.PassedOver, iOS only): passed over while the end lies ahead.
         */
        private val passedOverUntil = mutableMapOf<String, Long>()
        /** The identities passed over now ("gateway", "stray", or another identity of the stray). */
        val excluded: Set<String> get() = passedOverUntil.filterValues { it > clock.now }.keys
        /** The peer the current scan reported (held, or connected to at once at its report): its identity, and whether that identity is the stray's. */
        private var target = "gateway" to false
        /** The identity of the companion's last connection. */
        var lastLinked: String? = null
            private set
        /** The identities the current scan has reported, passed over or not: iOS reports a peripheral once per scan. */
        private val reportedIds = mutableSetOf<String>()
        /** The Bluetooth stack ignores connect start delays: a connect issued with one starts at once. */
        var startDelaysIgnored = false
        val gwRec = Recorder()
        val coRec = Recorder()

        val gwPort: LinkPort = object : LinkPort {
            override fun startDiscovery() { advertising = true; advertiseStarts++ }
            override fun stopDiscovery() { advertising = false }
            override fun openConnection() {}
            override fun closeConnection() {
                gwCloseAt += gwRec.diagnostics.size
                if (gatewayDisconnectIgnored) return
                if (gwLinkUpTold) { // the gateway drops a central that has not subscribed: the companion's link goes
                    gwLinkUpTold = false
                    connectPending = false
                    linkUpPending = false
                    connectToken++
                    scanning = false // the iPhone's transport ends its scan with a failed connect
                    net.pending.addLast { companion.onConnectFailed() }
                }
                breakLink(fromGateway = true)
            }
            override fun eraseTrust() { gwErased++ }
        }
        val coPort: LinkPort = object : LinkPort {
            // A new scan (the iPhone's transport stops a running scan first): it reports the gateway again.
            override fun startDiscovery() { scanning = true; reportedThisScan = false; connectAsked = false; reportedIds.clear() }
            override fun stopDiscovery() { scanning = false }
            override fun openConnection() = issueConnect(0)
            override fun openConnection(startDelayMs: Long) = issueConnect(startDelayMs)
            override fun closeConnection() {
                coCloses++
                if (gwLinkUpTold) { // the central goes before it subscribed: a failed connect for the gateway
                    gwLinkUpTold = false
                    net.pending.addLast { gateway.onConnectFailed() }
                }
                connectToken++
                connectPending = false // a pending connect is cancelled, a link that is up is dropped
                connectAsked = false
                linkUpPending = false
                scanning = false // and, as the iPhone's transport does, its scan ends with it
                breakLink(fromGateway = false)
            }
            // As the iPhone's port: the peer of the last connection, by identity, for its window; readmitted peers are
            // reported again (a scan that only looks starts again: BLECentralTransport.rescan).
            override val lastPeer: Any? get() = lastLinked
            override fun excludeLastPeer(forMs: Long) { lastLinked?.let { passedOverUntil[it] = clock.now + forMs } }
            override fun readmitExcludedPeers() {
                passedOverUntil.clear()
                if (scanning && !reportedThisScan) reportedIds.clear()
            }
            override fun eraseTrust() { coErased++ }
        }

        /** The peers that advertise now, in the order a scan reports them: the stray first, then the gateway. */
        private val advertisingPeers: List<Pair<String, Boolean>>
            get() = buildList {
                if (strayAdvertising) add(strayIdentity() to true)
                if (advertising && reachable) add("gateway" to false)
            }

        val gwCaps = listOf(
            CapabilityReport.newBuilder().setId(CapabilityId.CAPABILITY_ID_LOCAL_TRANSPORT)
                .setState(CapabilityState.CAPABILITY_STATE_PREREQUISITES_PRESENT).build(),
        )
        val gateway: LinkDriver = LinkDriver(
            PeerRole.PEER_ROLE_ANDROID_GATEWAY, gwPort, gwClock, gwAuth, "0.1.0 (1)",
            capabilities = { gwCaps }, random = Random(seed), restartDiscoveryWhenIdle = true, listener = gwRec,
        )
        val companion: LinkDriver = LinkDriver(
            PeerRole.PEER_ROLE_IOS_COMPANION, coPort, clock, coAuth, "0.1.0 (1)",
            random = Random(seed + 1), sessionRenewal = coRenewal, listener = coRec,
        )

        /** The companion's openConnection: to the gateway its scan reported, or else to the first one it reports. */
        private fun issueConnect(startDelayMs: Long) {
            coOpens++
            if (startDelayMs > 0) startDelays += startDelayMs
            if (!reportedThisScan) {
                connectAsked = true
                return
            }
            pendConnect(startDelayMs)
        }

        /**
         * A pending connect. A start delay is timed by the Bluetooth stack, not by the iPhone's process: here by the
         * gateway's clock, which runs while the iPhone's is frozen. Reported to the driver as the iPhone's port does
         * (onConnectStarted).
         */
        private fun pendConnect(startDelayMs: Long) {
            connectPending = true
            companion.onConnectStarted(startDelayMs)
            val token = ++connectToken
            if (connectsWait) return
            if (startDelayMs > 0 && !startDelaysIgnored) {
                gwClock.schedule(startDelayMs) { if (token == connectToken) net.pending.addLast { connect() } }
            } else {
                net.pending.addLast { connect() }
            }
        }

        private fun connect() {
            if (!connectPending) return // cancelled meanwhile
            connectPending = false
            linkUpPending = false
            connectToken++
            connects++
            connectTimes += gwClock.now
            val stray = target.second
            if (!(if (stray) strayAdvertising else reachable && advertising) || connectsFail) {
                scanning = false // the iPhone's transport ends its scan with a failed connect
                if (gwLinkUpTold) {
                    gwLinkUpTold = false
                    gateway.onConnectFailed()
                }
                companion.onConnectFailed()
                return
            }
            lastLinked = target.first
            val g = PipeEnd(net)
            val c = PipeEnd(net)
            g.peer = c
            c.peer = g
            gwEnd = g
            coEnd = c
            if (stray || echoGateway || silentGateway) {
                echoes++
                if (stray) strayConnects++
                if (stray || echoGateway) g.onReceive { unit -> g.send(unit) }
                companion.onConnected(c)
                return
            }
            // The gateway is told of the central's connection (if not at its link up), then of its subscription, just
            // before the central is told.
            if (gatewayReportsLinkUp && !gwLinkUpTold) gateway.onLinkUp()
            gwLinkUpTold = false
            gwEnds += g
            gateway.onConnected(g)
            companion.onConnected(c)
        }

        /** The port holds a connect the driver did not ask for (on the iPhone: a restored pending connect taken over). */
        fun portConnectsByItself() { connectPending = true }

        /** The pending connect's link comes up (CoreBluetooth didConnect); service discovery has not finished. */
        fun linkUpNow() {
            check(connectPending) { "no pending connect" }
            linkUpPending = true
            companion.onLinkUp()
            if (gatewayReportsLinkUp && !target.second && !echoGateway && !silentGateway && !gwLinkUpTold) {
                gwLinkUpTold = true // the gateway sees the central's connection now (GattServerTransport STATE_CONNECTED)
                gateway.onLinkUp()
            }
        }

        /** The gateway answers the pending connect: link up (unless [linkUpFirst] is false), then the connection. */
        fun answerConnect(linkUpFirst: Boolean = true) {
            if (linkUpFirst && !linkUpPending) linkUpNow()
            connect()
        }

        /**
         * The companion waits on something that can wake it: a scan that can still report a peer (one the port does not
         * pass over), a pending connect (also one with a start delay), or a connection. A scan that has reported the
         * gateway cannot wake it for that gateway again (a background scan reports a peripheral once).
         */
        val centralHasWork: Boolean get() = (scanning && !reportedThisScan) || connectPending || linkUpPending || coEnd != null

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
                val peer = if (scanning && !reportedThisScan && gwEnd == null) advertisingPeers.firstOrNull { it.first !in reportedIds } else null
                if (peer != null) {
                    reportedIds += peer.first
                    // A peer passed over is reported and ignored: this scan does not report it again, also once its
                    // window has ended (CentralLinkRules.scanResult, excluded).
                    if (peer.first in excluded) continue
                    reportedThisScan = true
                    target = peer
                    if (connectAsked) { // the transport connects to it at once and does not report it
                        connectAsked = false
                        pendConnect(0)
                    } else {
                        companion.onPeerFound()
                    }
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

    // ---- Pending work of the central (LINK.md 5.1 "Pending work"; EV-B04-BG-1 B9) ----

    /** The companion's pending-connect refreshes so far. */
    private fun refreshCount(w: World) = w.coRec.diagnostics.count { it.startsWith("pending connect refreshed") }

    @Test
    fun aPendingConnectHasNoDeadlineBeforeTheLinkIsUp() {
        // B9: CONNECTING's timer, armed on entry, fired about 9.7 s late and moved the driver to RECONNECTING; it cancelled
        // nothing, and the connect stayed pending without completing until the owner opened the app (at least
        // about 20 s, most likely about 38 s).
        val w = World()
        w.connectsWait = true
        w.gateway.start()
        w.companion.start()
        w.settle()
        assertEquals(LinkState.CONNECTING, w.companion.state)
        assertTrue(w.connectPending)
        w.advance(10 * 60_000L) // ten minutes in which the gateway does not answer
        w.clock.jump(LinkPolicy.CONNECT_TIMEOUT_MS + 60_000L) // and a suspension
        w.advance(0)
        assertEquals(LinkState.CONNECTING, w.companion.state, "waiting for the peer is not a failure")
        assertTrue(w.connectPending, "a connect is still pending")
        assertEquals(listOf(LinkState.DISCOVERING, LinkState.CONNECTING), w.coRec.states)
        assertFalse(w.coRec.diagnostics.any { "on Timeout" in it })
        // It was only re-issued, once per discovery window (aStuckPendingConnectIsRefreshedNotFailed).
        assertTrue(refreshCount(w) >= 20)
        assertEquals(refreshCount(w), w.coCloses, "each cancel was a refresh, none a failure")
        // The gateway answers: link up, service discovery and subscribing, then a new handshake.
        w.answerConnect()
        w.settle()
        assertEquals(LinkState.READY, w.companion.state)
        assertEquals(LinkState.READY, w.gateway.state)
        assertTrue(w.coRec.diagnostics.any { it.startsWith("link up: service discovery and subscribing within") })
        assertEquals(
            listOf(LinkState.DISCOVERING, LinkState.CONNECTING, LinkState.AUTHENTICATING, LinkState.NEGOTIATING, LinkState.READY),
            w.coRec.states,
        )
    }

    @Test
    fun gattSetupAfterLinkUpStillTimesOut() {
        val w = World()
        w.connectsWait = true
        w.gateway.start()
        w.companion.start()
        w.settle()
        w.linkUpNow() // the link is up; service discovery never finishes
        w.settle()
        w.advance(LinkPolicy.GATT_SETUP_TIMEOUT_MS - 1L)
        assertEquals(LinkState.CONNECTING, w.companion.state)
        w.reachable = false // the back-off's scan finds nothing at first
        w.advance(1)
        assertEquals(LinkState.RECONNECTING, w.companion.state)
        assertTrue("CONNECTING -> RECONNECTING on Timeout" in w.coRec.diagnostics)
        assertTrue(!w.connectPending && !w.linkUpPending && w.coCloses == 1, "the stalled link was dropped")
        assertTrue(w.scanning, "the back-off keeps the scan running")
        // After a failed connection the back-off is a pause: the scan finds the gateway, and the connect is pending at once
        // with a start delay until the back-off ends, timed by the Bluetooth stack (a pending connect can wake the iPhone).
        w.reachable = true
        w.settle()
        assertTrue(w.connectPending)
        assertTrue(
            w.coRec.diagnostics.last().startsWith(
                "reconnect attempt 1: peer found during the back-off after 1 failed connection(s): connecting, the connect starts when the back-off ends, in ",
            ),
        )
        assertTrue(w.startDelays.size == 1 && w.startDelays[0] in 375L..625L, "attempt 1's back-off: ${w.startDelays}")
        val opens = w.coOpens
        w.advance(1_000) // attempt 1's back-off is at most 625 ms
        assertTrue(w.connectPending && w.coOpens == opens, "the same connect: the back-off's timer began nothing")
        // In an attempt the limit is bounded too, and a late limit is not extended: it bounds an exchange in flight.
        w.linkUpNow()
        w.settle()
        w.clock.jump(LinkPolicy.GATT_SETUP_TIMEOUT_MS + 10_000L)
        w.reachable = false
        w.advance(0)
        assertTrue(w.coRec.diagnostics.any { it.endsWith(": service discovery and subscribing timed out") })
        assertTrue("reconnect attempt 1: GATT setup limit fired 10000 ms late" in w.coRec.diagnostics, "said once (option E)")
        assertEquals(LinkState.RECONNECTING, w.companion.state)
        assertTrue(!w.connectPending && !w.linkUpPending && w.coCloses == 2)
        assertTrue(w.scanning)
        // The handshake phases keep their own timeouts (silentPeerTimesOutIntoReconnect, the Noise tests).
    }

    @Test
    fun theCentralNeverWaitsWithNothingPending() {
        val w = World()
        // As LinkSessionModel does for the stored pairing: DISCONNECTED starts discovery again.
        w.coRec.onState = { s -> if (s == LinkState.DISCONNECTED) w.companion.start() }
        val gaps = mutableListOf<String>()
        fun check(step: String) {
            val s = w.companion.state
            if ((s == LinkState.DISCOVERING || s == LinkState.CONNECTING || s == LinkState.RECONNECTING) && !w.centralHasWork) {
                gaps += "$step: ${s.name} at ${w.clock.now} ms"
            }
        }
        fun run(ms: Long, step: String) {
            w.clock.advance(ms) { w.settle(); check(step) }
            check(step)
        }
        // DISCOVERING with no gateway, through discovery timeouts and a suspension.
        w.companion.start()
        w.settle()
        check("start")
        run(LinkPolicy.DISCOVERY_TIMEOUT_MS * 2 + 1_000L, "discovering")
        w.clock.jump(120_000)
        run(0, "discovering after a jump")
        // CONNECTING: the gateway appears and does not answer the connect (it is re-issued meanwhile).
        w.connectsWait = true
        w.gateway.start()
        w.settle()
        assertEquals(LinkState.CONNECTING, w.companion.state)
        run(5 * 60_000L, "connect pending")
        // Link up, then service discovery stalls: the connect limit ends it; the paced back-off's attempt connects.
        w.linkUpNow()
        run(LinkPolicy.GATT_SETUP_TIMEOUT_MS + 1_000L, "gatt stall")
        assertEquals(LinkState.RECONNECTING, w.companion.state)
        // A connect that fails (the gateway went out of range at that moment).
        w.reachable = false
        w.answerConnect(linkUpFirst = false)
        w.settle()
        check("connect failed")
        // Attempts that find nothing, suspensions, exhausted attempts, DISCONNECTED and discovery again.
        for (i in 0 until 12) {
            run(7_000, "attempts $i")
            if (i % 3 == 0) {
                w.clock.jump(45_000)
                run(0, "jump $i")
            }
        }
        assertTrue(LinkState.DISCONNECTED in w.coRec.states, "attempts were exhausted at least once")
        // The gateway is back and answers: READY.
        w.reachable = true
        w.connectsWait = false
        run(60_000, "back")
        assertEquals(LinkState.READY, w.companion.state)
        assertTrue(gaps.isEmpty(), "waited with nothing pending: $gaps")
        // A stop while a connect is pending leaves nothing pending.
        w.coRec.onState = null
        w.connectsWait = true
        w.radioLoss()
        w.gateway.stop() // the gateway advertises again at once (a restart of its session)
        w.gateway.start()
        w.settle()
        assertTrue(w.connectPending, "the back-off's scan found the gateway: a connect is pending")
        w.companion.stop()
        w.settle()
        assertTrue(!w.connectPending && !w.scanning)
    }

    @Test
    fun aDiscoveryDuringBackoffStartsTheNextAttempt() {
        val w = readyWorld()
        w.reachable = false
        w.radioLoss()
        var guardSteps = 0
        while (!w.coRec.diagnostics.any { it.startsWith("reconnect attempt 3/") }) {
            guardSteps++
            check(guardSteps < 1_000) { "attempt 3 was never scheduled" }
            w.advance(100)
        }
        assertEquals(LinkState.RECONNECTING, w.companion.state)
        assertTrue(w.scanning, "the back-off scans")
        val t0 = w.clock.now
        w.gateway.stop() // the gateway advertises again (here: a restart of its session)
        w.gateway.start()
        w.reachable = true
        w.settle()
        assertEquals(LinkState.READY, w.companion.state)
        assertEquals(t0, w.clock.now, "no timer was needed")
        assertTrue("reconnect attempt 3: peer found during the back-off, the attempt starts now" in w.coRec.diagnostics)
        w.advance(60_000)
        assertEquals(LinkState.READY, w.companion.state)
        assertEquals(2, w.coRec.readyCount, "the back-off timer started no second attempt")
    }

    @Test
    fun aGatewayWhoseConnectsFailIsStillPaced() {
        // The gateway advertises, but every connect to it fails: after a failed connection a discovery during the
        // back-off does not skip it, so the attempts stay paced, also across rounds (DISCONNECTED, discovery again).
        val w = World()
        w.connectsFail = true
        var rounds = 0
        w.coRec.onState = { s ->
            // As LinkSessionModel does for the stored pairing; bounded, so that a driver without pacing still settles.
            if (s == LinkState.DISCONNECTED && w.coOpens < 400) {
                rounds++
                w.companion.start()
            }
        }
        w.gateway.start()
        w.companion.start()
        w.settle()
        val minutes = 5L
        w.advance(minutes * 60_000)
        val quickestRoundMs = (1..LinkPolicy.RECONNECT_MAX_ATTEMPTS).sumOf { ReconnectBackoff.delayMs(it, 0.0) }
        val connectsPerRound = 1 + LinkPolicy.RECONNECT_MAX_ATTEMPTS
        val pacedMax = ((minutes * 60_000 / quickestRoundMs).toInt() + 1) * connectsPerRound
        assertTrue(rounds >= 2, "the attempts were used up and discovery ran again")
        assertTrue(w.coOpens >= rounds * connectsPerRound)
        assertTrue(w.coOpens <= pacedMax, "${w.coOpens} connects in $minutes min; paced, at most $pacedMax")
        assertTrue(w.connects <= pacedMax, "${w.connects} connects reached the gateway in $minutes min; at most $pacedMax")
        assertTrue(w.coRec.diagnostics.any { "connecting, the connect starts when the back-off ends, in " in it })
        assertFalse(w.coRec.diagnostics.any { it.endsWith("peer found during the back-off, the attempt starts now") })
        assertTrue(w.startDelays.size >= rounds && w.startDelays.all { it in 1L..20_000L }, "each paced connect waits its back-off")
    }

    @Test
    fun aConnectThatFailsInAnAttemptPacesTheNextOne() {
        // After a lost session the first discovery during the back-off starts the attempt at once; once a connect of
        // an attempt has failed, the next back-off is a pause, although the gateway is in sight: the next connect is
        // pending at once (it can wake a suspended iPhone), and the Bluetooth stack starts it when the back-off ends.
        val w = readyWorld()
        val opens = w.coOpens
        val connects = w.connects
        w.connectsFail = true
        w.radioLoss()
        w.gateway.stop() // the gateway advertises again at once (a restart of its session)
        w.gateway.start()
        w.settle()
        val failedAt = w.clock.now
        assertTrue("reconnect attempt 1: peer found during the back-off, the attempt starts now" in w.coRec.diagnostics)
        assertTrue("reconnect attempt 1: connect failed" in w.coRec.diagnostics)
        val paced = w.coRec.diagnostics.last()
        assertTrue(
            paced.startsWith(
                "reconnect attempt 2: peer found during the back-off after 1 failed connection(s): connecting, the connect starts when the back-off ends, in ",
            ),
            paced,
        )
        val delay = w.startDelays.single()
        assertTrue(delay in 750L..1_250L, "attempt 2's back-off: $delay ms")
        assertTrue(paced.endsWith(", in $delay ms"), paced)
        assertTrue(w.coOpens == opens + 2 && w.connectPending && w.connects == connects + 1, "pending, not started yet")
        w.connectsFail = false
        w.advance(delay - 1)
        assertEquals(connects + 1, w.connects, "the connect does not start before the back-off ends")
        w.advance(1)
        assertEquals(failedAt + delay, w.connectTimes.last(), "it starts when the back-off ends")
        assertEquals(opens + 2, w.coOpens)
        assertTrue(w.companion.state == LinkState.READY && w.gateway.state == LinkState.READY)
    }

    @Test
    fun aFrozenClockAfterAFailedConnectStillReconnects() {
        // After a connect that failed once the gateway was found, the next connect is paced. The iPhone may sleep then:
        // its clock stops, so no timer of its driver fires, and its scan has already reported the gateway once. The
        // paced connect is pending at once, and the Bluetooth stack starts it (here: on the gateway's clock).
        val w = World(separateGatewayClock = true)
        w.gateway.start()
        w.companion.start()
        w.settle()
        assertEquals(LinkState.READY, w.companion.state)
        w.connectsFail = true // the gateway's session restarts, and connects to it fail for a while
        w.radioLoss()
        w.gateway.stop()
        w.gateway.start()
        w.settle() // attempt 1 starts at once on the discovery and its connect fails; attempt 2's scan finds the gateway
        assertTrue("reconnect attempt 1: connect failed" in w.coRec.diagnostics)
        assertTrue(w.connectPending && w.centralHasWork, "attempt 2's paced connect is pending")
        w.connectsFail = false
        val frozen = w.clock.now
        w.gwClock.advance(10 * 60_000L) { w.settle() }
        assertEquals(LinkState.READY, w.companion.state, "the paced connect completed while the iPhone's clock stood still")
        assertEquals(LinkState.READY, w.gateway.state)
        assertEquals(frozen, w.clock.now)
        assertEquals(2, w.coRec.readyCount)

        // Five failed connects with the iPhone awake, then attempt 6's long pause (12-20 s): the iPhone runs ~10 s after
        // its last Bluetooth event and is suspended before the back-off ends; the gateway is fine by then.
        val v = World(separateGatewayClock = true)
        v.gateway.start()
        v.companion.start()
        v.settle()
        v.connectsFail = true
        v.radioLoss()
        v.gateway.stop()
        v.gateway.start()
        v.settle()
        fun bothAwake(ms: Long) {
            var left = ms
            while (left > 0) {
                v.clock.advance(50) { v.settle() }
                v.gwClock.advance(50) { v.settle() }
                left -= 50
            }
        }
        var steps = 0
        while (!v.coRec.diagnostics.any { it.startsWith("reconnect attempt 6: peer found during the back-off after 5 failed connection(s)") }) {
            check(++steps < 10_000) { "attempt 6 was never paced" }
            bothAwake(50)
        }
        assertTrue(v.connectPending && v.startDelays.last() >= 12_000L, "attempt 6's paced connect: ${v.startDelays.last()} ms")
        v.connectsFail = false
        val opens = v.coOpens
        bothAwake(10_000) // the ~10 s the iPhone runs after a Bluetooth event: the back-off has not ended yet
        assertEquals(LinkState.RECONNECTING, v.companion.state)
        val suspendedAt = v.clock.now
        v.gwClock.advance(60 * 60_000L) { v.settle() } // suspended; the gateway goes on
        assertEquals(LinkState.READY, v.companion.state, "the paced connect completed while the iPhone was suspended")
        assertEquals(suspendedAt, v.clock.now)
        assertEquals(opens, v.coOpens, "no new connect was needed: the pending one completed")
    }

    @Test
    fun aPacedConnectIsReissuedAtOnceWhenTheAppComesToTheFront() {
        // The owner opens the app during the pause after a failed connect: the paced connect is re-issued at once, without
        // the rest of its delay (refreshPendingConnect, as on willEnterForeground).
        val w = readyWorld()
        w.connectsFail = true
        w.radioLoss()
        w.gateway.stop()
        w.gateway.start()
        w.settle()
        assertTrue(w.connectPending && w.startDelays.size == 1)
        val connects = w.connects
        w.connectsFail = false
        w.companion.refreshPendingConnect()
        w.settle()
        assertTrue("pending connect refreshed (asked by the app): scanning and connecting again, not a failure" in w.coRec.diagnostics)
        assertEquals(LinkState.READY, w.companion.state, "re-issued without the delay")
        assertEquals(connects + 1, w.connects)
        w.advance(60_000)
        assertEquals(connects + 1, w.connects, "the cancelled delayed start started nothing")
        assertEquals(LinkState.READY, w.companion.state)
    }

    @Test
    fun anAttemptStartedByItsTimerHasNoDeadlineOnceThePeerIsFound() {
        val w = readyWorld()
        w.reachable = false
        w.radioLoss()
        w.advance(1_000) // attempt 1's back-off (at most 625 ms) ends: the attempt scans and finds nothing yet
        assertEquals(LinkState.RECONNECTING, w.companion.state)
        w.connectsWait = true
        w.reachable = true
        w.settle() // the attempt's scan finds the gateway: a pending connect
        assertTrue(w.connectPending)
        assertFalse(w.coRec.diagnostics.any { "during the back-off" in it }, "the timer began this attempt")
        val closes = w.coCloses
        w.advance(LinkPolicy.CONNECT_TIMEOUT_MS + 5_000L) // past the attempt's scan window
        w.clock.jump(5_000) // and a suspension, all within one discovery window
        w.advance(0)
        assertEquals(LinkState.RECONNECTING, w.companion.state)
        assertTrue(w.connectPending && w.coCloses == closes, "the connect is still pending")
        assertFalse(w.coRec.diagnostics.any { it.endsWith(": attempt timed out") })
        // After a discovery window it is re-issued: not a failure, the same attempt.
        w.advance(LinkPolicy.DISCOVERY_TIMEOUT_MS.toLong())
        assertTrue(refreshCount(w) == 1 && w.coCloses == closes + 1 && w.connectPending)
        assertFalse(w.coRec.diagnostics.any { it.startsWith("reconnect attempt 2/") })
        // The gateway answers (it advertises again for that).
        w.gateway.stop()
        w.gateway.start()
        w.answerConnect()
        w.settle()
        assertTrue(w.companion.state == LinkState.READY && w.gateway.state == LinkState.READY)
    }

    @Test
    fun aStuckPendingConnectIsRefreshedNotFailed() {
        // B9: a connect stayed pending at least about 20 s (most likely about 38 s) while the gateway
        // advertised; a new one completed 0.26 s after the app was opened. A pending connect is re-issued when the app
        // comes to the front, and after a discovery window.
        val w = World()
        w.connectsWait = true
        w.gateway.start()
        w.companion.start()
        w.settle()
        assertEquals(LinkState.CONNECTING, w.companion.state)
        w.companion.refreshPendingConnect() // the app came to the front
        w.settle()
        assertTrue(
            "pending connect refreshed (asked by the app): scanning and connecting again, not a failure" in w.coRec.diagnostics,
        )
        assertTrue(w.coCloses == 1 && w.connectPending && w.scanning && w.companion.state == LinkState.CONNECTING)
        w.advance(LinkPolicy.DISCOVERY_TIMEOUT_MS - 1L)
        assertEquals(1, w.coCloses)
        w.advance(1)
        assertTrue(w.coCloses == 2 && w.connectPending, "re-issued after a discovery window without link up")
        assertTrue(w.coRec.diagnostics.any { it.startsWith("pending connect refreshed (no link up within") })
        assertEquals(listOf(LinkState.DISCOVERING, LinkState.CONNECTING), w.coRec.states, "neither a failure nor an attempt")
        // Once the link is up there is nothing to re-issue: the GATT setup limit runs instead.
        w.linkUpNow()
        w.settle()
        w.companion.refreshPendingConnect()
        w.advance(LinkPolicy.GATT_SETUP_TIMEOUT_MS - 1L)
        assertEquals(2, w.coCloses)
        w.answerConnect()
        w.settle()
        assertEquals(LinkState.READY, w.companion.state)
        w.companion.refreshPendingConnect() // READY: nothing to re-issue
        w.advance(LinkPolicy.DISCOVERY_TIMEOUT_MS.toLong())
        assertTrue(w.coCloses == 2 && w.companion.state == LinkState.READY)
    }

    @Test
    fun anOverdueRefreshLetsAQueuedLinkUpGoFirst() {
        // The app is suspended past the refresh's due time while the gateway accepts the pending connect: the didConnect
        // that wakes the app can be queued behind the overdue refresh timer. The refresh waits one turn, so the link up
        // goes first and the completed connection is kept; with nothing queued behind it, it refreshes in that turn.
        val pause = (LinkPolicy.DISCOVERY_TIMEOUT_MS + LinkPolicy.CHECK_INTERVAL_MS).toLong() + 1_000L
        val w = World(separateGatewayClock = true)
        w.connectsWait = true
        w.gateway.start()
        w.companion.start()
        w.settle()
        assertTrue(w.companion.state == LinkState.CONNECTING && w.connectPending)
        w.clock.jump(pause)
        var answered = false
        w.clock.advance(0) { // the overdue timer runs, then what CoreBluetooth queued behind it
            if (!answered && w.connectPending && w.coRec.diagnostics.any { it.startsWith("refresh timer ran") }) {
                answered = true
                w.answerConnect()
            }
            w.settle()
        }
        assertTrue("refresh timer ran 6000 ms late: this side was paused, a link up queued behind it goes first" in w.coRec.diagnostics)
        assertTrue(answered && refreshCount(w) == 0 && w.coCloses == 0, "the completed connection was not cancelled")
        assertTrue(w.companion.state == LinkState.READY && w.connects == 1)

        val v = World(separateGatewayClock = true)
        v.connectsWait = true
        v.gateway.start()
        v.companion.start()
        v.settle()
        v.clock.jump(pause)
        v.clock.advance(0) { v.settle() }
        assertTrue(refreshCount(v) == 1 && v.coCloses == 1 && v.connectPending, "refreshed in the same wake, not a new wait")
        assertTrue(v.clock.now == pause && v.companion.state == LinkState.CONNECTING)
    }

    @Test
    fun aScanReportThatWakesTheAppStartsAConnectTheRefreshKeeps() {
        // Round 4 of the review: after a refresh the iPhone's new transport only scans, and issues the connect at its
        // scan's first report. That report can come late and wake the app with the refresh timer overdue, queued after the
        // timer or before it. The refresh window counts from the connect the port issued (onConnectStarted), so the
        // refresh neither cancels that connect one turn later nor at once, in either order.
        for (reportFirst in listOf(false, true)) {
            val w = World(separateGatewayClock = true)
            w.connectsWait = true
            w.gateway.start()
            w.companion.start()
            w.settle()
            assertTrue(w.companion.state == LinkState.CONNECTING && w.connectPending)
            w.reachable = false // the new scan does not report the gateway yet
            w.advance(LinkPolicy.DISCOVERY_TIMEOUT_MS.toLong())
            assertTrue(refreshCount(w) == 1 && w.connectAsked && !w.connectPending, "refreshed: the new transport only scans")
            w.clock.jump(LinkPolicy.DISCOVERY_TIMEOUT_MS + 10_000L) // suspended: the refresh timer is 10 s overdue
            var reported = false
            fun report() { // the scan's first report: the transport connects at once (connectsWait: no answer yet)
                if (!reported) {
                    reported = true
                    w.reachable = true
                    w.settle()
                }
            }
            if (reportFirst) report()
            w.clock.advance(0) { report() } // the overdue timer first: the report was queued behind it
            assertTrue(reported && w.connectPending, "report first $reportFirst: the connect issued at the report")
            assertTrue(refreshCount(w) == 1 && w.coCloses == 1, "report first $reportFirst: not cancelled by the refresh")
            assertEquals(!reportFirst, w.coRec.diagnostics.any { it.startsWith("refresh timer ran") },
                "the overdue timer ran only when it was queued first")
            w.answerConnect()
            w.settle()
            assertTrue(w.companion.state == LinkState.READY && w.gateway.state == LinkState.READY && w.connects == 1)
        }
    }

    @Test
    fun aConnectIssuedLateInTheWindowGetsAWholeWindow() {
        // Round 4: the scan reports 29.5 s after a refresh while the app runs; the connect it starts is not refreshed
        // 0.5 s later, but one discovery window after it started (after its start delay, for a connect that keeps the
        // rest of one when it replaces a paced connect).
        val w = World(separateGatewayClock = true)
        w.connectsWait = true
        w.gateway.start()
        w.companion.start()
        w.settle()
        w.reachable = false
        w.advance(LinkPolicy.DISCOVERY_TIMEOUT_MS.toLong()) // refreshed; the new scan has not reported yet
        assertTrue(refreshCount(w) == 1 && w.connectAsked)
        w.advance(LinkPolicy.DISCOVERY_TIMEOUT_MS - 500L)
        w.reachable = true
        w.settle() // the scan reports: the connect starts
        assertTrue(w.connectPending && refreshCount(w) == 1)
        w.advance(1_000) // the window armed at the refresh would have ended 0.5 s after the connect started
        assertTrue(refreshCount(w) == 1 && w.coCloses == 1 && w.connectPending, "a connect 0.5 s old is not refreshed")
        w.advance(LinkPolicy.DISCOVERY_TIMEOUT_MS - 1_001L)
        assertEquals(1, refreshCount(w))
        w.advance(1)
        assertTrue(refreshCount(w) == 2 && w.connectPending, "refreshed one discovery window after the connect started")
        // A connect that replaces the pending one and keeps 10 s of a start delay: its window starts after the delay.
        w.companion.onConnectStarted(10_000)
        w.advance(LinkPolicy.DISCOVERY_TIMEOUT_MS + 10_000L - 1)
        assertEquals(2, refreshCount(w), "not before its start delay and one window")
        w.advance(1)
        assertEquals(3, refreshCount(w))
        // Without a pending connect a report changes nothing.
        w.answerConnect()
        w.settle()
        assertEquals(LinkState.READY, w.companion.state)
        w.companion.onConnectStarted(0)
        w.advance(LinkPolicy.DISCOVERY_TIMEOUT_MS * 2L)
        assertTrue(refreshCount(w) == 3 && w.companion.state == LinkState.READY)
    }

    @Test
    fun aRefreshTimerAtMostFiveSecondsLateLetsAQueuedLinkUpGoFirst() {
        // Round 4: the driver's clock (iOS: uptime) stops while the phone sleeps, so a timer that ran on time or at most
        // CHECK_INTERVAL_MS late says nothing about a suspension: the didConnect that woke the app can still be queued
        // behind it. Every timer-driven refresh waits one turn, so the link up goes first and the connection is kept.
        for (late in listOf(0L, 1L, 3_000L, LinkPolicy.CHECK_INTERVAL_MS.toLong())) {
            val w = World(separateGatewayClock = true)
            w.connectsWait = true
            w.gateway.start()
            w.companion.start()
            w.settle()
            w.clock.jump(LinkPolicy.DISCOVERY_TIMEOUT_MS + late)
            var answered = false
            w.clock.advance(0) { // the refresh timer runs, then what CoreBluetooth queued behind it
                if (!answered && w.connectPending) {
                    answered = true
                    w.answerConnect()
                }
                w.settle()
            }
            assertTrue(answered && refreshCount(w) == 0 && w.coCloses == 0, "$late ms late: the completed connection was kept")
            assertTrue(w.companion.state == LinkState.READY && w.connects == 1)
            assertFalse(w.coRec.diagnostics.any { it.startsWith("refresh timer ran") }, "$late ms late is not logged as a pause")
        }
    }

    @Test
    fun aLinkUpOutsideAPendingConnectStartsTheGattLimit() {
        // A link the port brought up by itself (on the iPhone: a restored pending connect taken over) during the
        // back-off starts the attempt; while an attempt still scans it ends the scan window. The GATT limit applies.
        val w = readyWorld()
        w.reachable = false
        w.radioLoss()
        assertEquals(LinkState.RECONNECTING, w.companion.state)
        w.portConnectsByItself()
        w.linkUpNow()
        assertTrue("reconnect attempt 1: link up during the back-off, the attempt starts now" in w.coRec.diagnostics)
        assertEquals("link up: service discovery and subscribing within ${LinkPolicy.GATT_SETUP_TIMEOUT_MS} ms", w.coRec.diagnostics.last())
        w.advance(LinkPolicy.GATT_SETUP_TIMEOUT_MS - 1L)
        assertFalse(w.coRec.diagnostics.any { it.endsWith("timed out") }, "the back-off timer began nothing")
        w.advance(1)
        assertTrue("reconnect attempt 1: service discovery and subscribing timed out" in w.coRec.diagnostics)
        assertTrue(w.scanning && !w.connectPending && !w.linkUpPending, "dropped; the next back-off scans")
        // Attempt 2 begins with its timer and scans; a link up now ends its scan window.
        w.advance(2_000) // attempt 2's back-off is at most 1 250 ms
        w.portConnectsByItself()
        w.linkUpNow()
        w.advance(LinkPolicy.GATT_SETUP_TIMEOUT_MS - 1L)
        assertFalse(w.coRec.diagnostics.any { it.startsWith("reconnect attempt 2: ") })
        w.advance(1)
        assertTrue("reconnect attempt 2: service discovery and subscribing timed out" in w.coRec.diagnostics)
        assertFalse("reconnect attempt 2: attempt timed out" in w.coRec.diagnostics)
        assertTrue(w.companion.state == LinkState.RECONNECTING && w.scanning)
    }

    @Test
    fun aConnectFailureOutsideAnAttemptLooksAgain() {
        // The port's connect failed and took its scan with it (on the iPhone: a held gateway or a pending connect lost
        // with a Bluetooth reset): the central scans again, in DISCOVERING and in the back-off alike.
        val w = World()
        w.companion.start()
        w.settle()
        assertTrue(w.companion.state == LinkState.DISCOVERING && w.scanning)
        w.scanning = false
        w.companion.onConnectFailed()
        assertTrue("connect failure in DISCOVERING: looking again" in w.coRec.diagnostics)
        assertTrue(w.companion.state == LinkState.DISCOVERING && w.scanning)
        w.gateway.start()
        w.settle()
        assertEquals(LinkState.READY, w.companion.state)
        w.reachable = false
        w.radioLoss()
        w.scanning = false
        w.companion.onConnectFailed()
        assertTrue("connect failure in RECONNECTING: looking again" in w.coRec.diagnostics)
        assertTrue(w.companion.state == LinkState.RECONNECTING && w.scanning)
        assertFalse(w.coRec.diagnostics.any { "the attempt starts now" in it }, "the back-off goes on")
        w.reachable = true
        w.advance(30_000)
        assertEquals(LinkState.READY, w.companion.state)
    }

    @Test
    fun aConnectThePortStartedItselfRunsANewHandshake() {
        // On the iPhone a restored pending connect is taken over by the session's first transport and reported as
        // found: CONNECTING with no deadline, and once it completes a new handshake runs (never a restored session).
        val w = World()
        w.connectsWait = true
        w.companion.start()
        w.settle()
        w.portConnectsByItself()
        w.companion.onPeerFound()
        w.settle()
        assertTrue(w.companion.state == LinkState.CONNECTING && w.connectPending)
        w.advance(LinkPolicy.CONNECT_TIMEOUT_MS * 2L)
        assertEquals(LinkState.CONNECTING, w.companion.state, "no deadline before the link is up")
        w.gateway.start()
        w.answerConnect()
        w.settle()
        assertEquals(
            listOf(LinkState.DISCOVERING, LinkState.CONNECTING, LinkState.AUTHENTICATING, LinkState.NEGOTIATING, LinkState.READY),
            w.coRec.states,
        )
        assertTrue("CONNECTING -> AUTHENTICATING on Connected" in w.coRec.diagnostics, "a new handshake ran")
        // Reported by its link up alone: link up stands for PeerFound, and the GATT setup limit runs.
        val v = World()
        v.connectsWait = true
        v.companion.start()
        v.settle()
        v.portConnectsByItself()
        v.linkUpNow()
        assertEquals(LinkState.CONNECTING, v.companion.state)
        v.advance(LinkPolicy.GATT_SETUP_TIMEOUT_MS - 1L)
        assertEquals(LinkState.CONNECTING, v.companion.state)
        v.advance(1)
        assertTrue("CONNECTING -> RECONNECTING on Timeout" in v.coRec.diagnostics)
    }

    @Test
    fun aFrozenClockStillReconnectsOnAScanResult() {
        // The iPhone sleeps: its clock stops, so no timer of its driver fires. The gateway's clock goes on.
        val w = World(separateGatewayClock = true)
        w.gateway.start()
        w.companion.start()
        w.settle()
        assertEquals(LinkState.READY, w.companion.state)
        w.reachable = false
        w.radioLoss()
        w.settle()
        val frozen = w.clock.now
        w.gwClock.advance(5_000) { w.settle() }
        assertEquals(LinkState.RECONNECTING, w.companion.state)
        w.reachable = true
        w.gwClock.advance(60_000) { w.settle() }
        assertEquals(LinkState.READY, w.companion.state, "a scan result alone brought the link back")
        assertEquals(LinkState.READY, w.gateway.state)
        assertEquals(frozen, w.clock.now)
        assertEquals(2, w.coRec.readyCount)
    }

    @Test
    fun aPeripheralReportsLinkUpAtTheCentralsConnection() {
        // The gateway reports link up at the central's connection, before it subscribes (GatewayLinkSession, EV-B04-BG-3
        // F12). While DISCOVERING it changes nothing: PeerFound comes with the subscription, as before, with nothing of
        // the central's wording.
        val w = World()
        w.gatewayReportsLinkUp = true
        w.gateway.start()
        val before = w.gwRec.diagnostics.size
        w.gateway.onLinkUp() // a central connected and went before subscribing, while DISCOVERING
        w.gateway.onConnectFailed()
        assertEquals(listOf(LinkState.DISCOVERING), w.gwRec.states)
        assertEquals(before, w.gwRec.diagnostics.size, "nothing logged while DISCOVERING")
        w.companion.start()
        w.settle()
        assertEquals(
            listOf(LinkState.DISCOVERING, LinkState.CONNECTING, LinkState.AUTHENTICATING, LinkState.NEGOTIATING, LinkState.READY),
            w.gwRec.states,
        )
        assertTrue("DISCOVERING -> CONNECTING on PeerFound" in w.gwRec.diagnostics)
        w.radioLoss()
        w.advance(1_000)
        assertTrue(w.gateway.state == LinkState.READY && w.companion.state == LinkState.READY)
        // During the gateway's back-off a central's connection starts the attempt at once; the attempt then waits at
        // most gatt_setup for the subscription.
        w.radioLoss()
        assertEquals(LinkState.RECONNECTING, w.gateway.state)
        w.gateway.onLinkUp()
        assertTrue("reconnect attempt 1: central connected during the back-off, the attempt starts now" in w.gwRec.diagnostics)
        assertTrue("central connected: it must subscribe within 20000 ms" in w.gwRec.diagnostics)
        w.gateway.onLinkUp()
        assertEquals("central connected again in RECONNECTING: ignored", w.gwRec.diagnostics.last())
        w.reachable = false // this central never subscribes, and the companion cannot reach the gateway meanwhile
        w.advance(LinkPolicy.GATT_SETUP_TIMEOUT_MS - 1L)
        assertFalse(w.gwRec.diagnostics.any { it.endsWith("the central did not subscribe in time") })
        w.advance(1)
        assertTrue("reconnect attempt 1: the central did not subscribe in time" in w.gwRec.diagnostics)
        // A subscription that comes after its attempt ended is closed (B(4): only an attempt takes a connection). The
        // gateway session gives it without a new link up: the driver closed that connection itself (CentralLinkUp).
        val late = PipeEnd(w.net)
        w.gateway.onConnected(late)
        assertEquals("connection in RECONNECTING: closed", w.gwRec.diagnostics.last())
        w.reachable = true
        w.advance(30_000)
        assertTrue(w.gateway.state == LinkState.READY && w.companion.state == LinkState.READY)
        assertFalse(w.gwRec.diagnostics.any { "link up" in it }, "no central wording on the peripheral")
    }

    @Test
    fun aCentralThatConnectsDuringThePeripheralsBackOffIsUsed() {
        // EV-B04-BG-3 B9 #1 connection 8: the iPhone's connection reached the gateway during its back-off and was closed
        // at the subscription ("connection in RECONNECTING: closed"). Now its link up starts the attempt at once.
        val w = World()
        w.gatewayReportsLinkUp = true
        w.gateway.start()
        w.companion.start()
        w.settle()
        assertEquals(LinkState.READY, w.gateway.state)
        w.radioLoss()
        assertEquals(LinkState.RECONNECTING, w.gateway.state)
        w.advertising = true // a connect that reaches the gateway in its back-off (no time passes)
        w.settle()
        assertTrue(w.gateway.state == LinkState.READY && w.companion.state == LinkState.READY)
        assertTrue("reconnect attempt 1: central connected during the back-off, the attempt starts now" in w.gwRec.diagnostics)
        assertTrue("RECONNECTING -> AUTHENTICATING on ReconnectSucceeded" in w.gwRec.diagnostics)
        assertFalse(w.gwRec.diagnostics.any { it.startsWith("connection in RECONNECTING") })
    }

    @Test
    fun thePeripheralsAttemptCountsFromTheCentralsConnection() {
        // EV-B04-BG-3 B9 #1 connections 5 and 6: the gateway's attempt window ran from the attempt's start, so a slow
        // central had 3.5 s and 2.0 s left after it connected. Now the central's connection bounds it by gatt_setup.
        val w = World()
        w.gatewayReportsLinkUp = true
        w.gateway.start()
        w.companion.start()
        w.settle()
        w.connectsWait = true
        w.radioLoss()
        w.advance(2_000) // the gateway's back-off (at most 625 ms) is over: it advertises; the companion's connect waits
        assertTrue(w.connectPending)
        w.advance(7_000) // 9 s: just inside the gateway's 10 s scan window
        w.linkUpNow()
        assertTrue("central connected: it must subscribe within 20000 ms" in w.gwRec.diagnostics)
        w.advance(15_000) // slow service discovery and subscribing, inside gatt_setup
        w.answerConnect()
        w.settle()
        assertTrue(w.gateway.state == LinkState.READY && w.companion.state == LinkState.READY)
        assertFalse(w.gwRec.diagnostics.any { it.endsWith("attempt timed out") || it.endsWith("did not subscribe in time") })
    }

    @Test
    fun aCentralThatGoesBeforeSubscribingEndsThePeripheralsAttempt() {
        val w = World()
        w.gatewayReportsLinkUp = true
        w.gateway.start()
        w.companion.start()
        w.settle()
        w.connectsWait = true
        w.radioLoss()
        w.advance(2_000)
        w.linkUpNow()
        val attempt = w.gwRec.diagnostics.last { it.startsWith("reconnect attempt ") && it.endsWith(" ms") }
        w.companion.stop() // the companion drops its connect after the link came up: the central goes
        w.settle()
        assertTrue(w.gwRec.diagnostics.any { it.endsWith(": the central disconnected before subscribing") })
        assertEquals(LinkState.RECONNECTING, w.gateway.state)
        assertTrue(w.gwRec.diagnostics.last { it.startsWith("reconnect attempt ") } != attempt, "the gateway backs off for its next attempt")
    }

    // ---- NV1 and EV1 failures against a scripted peer ----

    /**
     * A gateway driver connected to a scripted companion that speaks raw records. [restartDiscoveryWhenIdle] as the app
     * runs its gateway (GatewayLinkSession) when true.
     */
    private class Scripted(restartDiscoveryWhenIdle: Boolean = false) {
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
            random = Random(3), restartDiscoveryWhenIdle = restartDiscoveryWhenIdle, listener = rec,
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

    /**
     * A peer that sends nothing in NEGOTIATING: the gateway's negotiate timeout is transient (RECONNECTING, the jittered
     * reconnect back-off), not a definitive failure. This is also where a replay of a recorded KK message 1 alone
     * leaves the gateway (ADR-0005 item 7, R23, pre-existing and not changed): it completes the KK responder (the
     * authenticator part: NoiseLinkAuthenticatorTest.aReplayedReconnectMessage1CompletesTheResponderButNothingOpens,
     * :securesession), and if the replayer then sends nothing, the gateway, run as the app runs it, leaves
     * NEGOTIATING at exactly the negotiate timeout (15 000 ms since EV-B04-BG-3 F12, 5 000 ms before) for RECONNECTING,
     * drops the connection once and does not announce its idle pause (LINK.md 6). Not covered here: any further replayed
     * or forged record fails to open, a definitive NEGOTIATE failure (the sealed Close(PROTOCOL_ERROR), then the idle
     * pause).
     */
    @Test
    fun silentPeerTimesOutIntoReconnect() {
        val s = Scripted(restartDiscoveryWhenIdle = true)
        s.clock.advance(LinkPolicy.NEGOTIATE_TIMEOUT_MS.toLong() - 1)
        assertEquals(LinkState.NEGOTIATING, s.driver.state)
        assertEquals(0, s.closes)
        s.clock.advance(1)
        assertEquals(LinkState.RECONNECTING, s.driver.state)
        assertTrue(s.g.closed, "the timed-out connection is dropped")
        assertEquals(1, s.closes, "closeConnection once")
        assertTrue(s.rec.diagnostics.contains("NEGOTIATING -> RECONNECTING on Timeout"), s.rec.diagnostics.joinToString("\n"))
        assertTrue(s.rec.diagnostics.last().startsWith("reconnect attempt 1/${LinkPolicy.RECONNECT_MAX_ATTEMPTS} in "), s.rec.diagnostics.last())
        s.clock.advance(10 * 60_000L) // the reconnect back-off, its exhaustion and the discovery that follows
        assertFalse(s.rec.diagnostics.any { it.startsWith("waiting for a new connection in ") }, "no idle pause: ${s.rec.diagnostics}")
    }

    @Test
    fun boundedTimersThatFireLateSayHowLateOncePerFiring() {
        // EV-B04-BG-3 F12 option E: a bounded exchange timer (here NEGOTIATING and an attempt's GATT setup limit) and the
        // back-off timer say how late they fired, once per firing, from 1 s late on. What they do is unchanged (a late
        // limit still ends its exchange), and the pause rule's words are not used.
        val s = Scripted()
        s.clock.jump(LinkPolicy.NEGOTIATE_TIMEOUT_MS + 3_000L)
        s.clock.advance(0)
        assertEquals(LinkState.RECONNECTING, s.driver.state, "a late limit still ends the exchange")
        assertEquals(1, s.rec.diagnostics.count { it == "NEGOTIATING limit fired 3000 ms late" }, s.rec.diagnostics.toString())
        s.clock.jump(10_000L) // attempt 1's back-off is at most 625 ms
        s.clock.advance(0)
        val backoff = s.rec.diagnostics.filter { it.startsWith("reconnect attempt 1: back-off timer fired ") }
        assertEquals(1, backoff.size, s.rec.diagnostics.toString())
        val backoffLate = backoff[0].removePrefix("reconnect attempt 1: back-off timer fired ").removeSuffix(" ms late").toLong()
        assertTrue(backoffLate in 9_375L..10_000L, backoff[0])
        s.driver.onLinkUp() // a central connected: the attempt's GATT setup limit runs
        s.clock.jump(LinkPolicy.GATT_SETUP_TIMEOUT_MS + 2_000L)
        s.clock.advance(0)
        assertEquals(1, s.rec.diagnostics.count { it == "reconnect attempt 1: GATT setup limit fired 2000 ms late" })
        assertTrue("reconnect attempt 1: the central did not subscribe in time" in s.rec.diagnostics)
        assertEquals(3, s.rec.diagnostics.count { " fired " in it && it.endsWith(" ms late") }, s.rec.diagnostics.toString())
        assertFalse(s.rec.diagnostics.any { "this side was paused" in it })
        // On time, or less than 1 s late: no line.
        val t = Scripted()
        t.clock.jump(LinkPolicy.NEGOTIATE_TIMEOUT_MS + 999L)
        t.clock.advance(0)
        assertEquals(LinkState.RECONNECTING, t.driver.state)
        t.clock.advance(1_000L)
        t.driver.onLinkUp()
        t.clock.advance(LinkPolicy.GATT_SETUP_TIMEOUT_MS.toLong())
        assertTrue("reconnect attempt 1: the central did not subscribe in time" in t.rec.diagnostics)
        assertFalse(t.rec.diagnostics.any { " fired " in it }, t.rec.diagnostics.toString())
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

    // ---- The idle pause ends early only from the gateway's own UI (ADR-0005 amendment 2026-12-06, item 5) ----

    /**
     * The companion (other keys) connects to the advertising gateway once and is refused there: the gateway's next
     * failure in a row. Its own reconnects are stopped right after, so every failure comes from a call of this.
     */
    private fun World.connectAndBeRefused() {
        assertTrue(advertising, "the gateway advertises")
        companion.start()
        settle()
        assertEquals(LinkState.DISCONNECTED, gateway.state, "refused")
        companion.stop()
        settle()
    }

    /** A gateway refused three times in a row, now in its 2000 ms pause. */
    private fun gatewayInItsThirdPause(): World {
        val (w, _, _) = noiseWorld(gwSecret = 7, coSecret = 8)
        w.gateway.start()
        w.settle()
        w.connectAndBeRefused()
        w.advance(500)
        w.connectAndBeRefused()
        w.advance(1_000)
        w.connectAndBeRefused()
        assertEquals(listOf(500L to 1, 1_000L to 2, 2_000L to 3), w.gatewayPauses())
        return w
    }

    /**
     * The gateway's Pair opened a pairing window (MainActivity -> LinkTestController -> GatewayLinkSession, the only
     * caller): the pause ends at once, the gateway advertises again, and the failure count starts again.
     */
    @Test
    fun theGatewayEndsItsIdlePauseWhenAPairingWindowOpens() {
        val w = gatewayInItsThirdPause()
        val starts = w.advertiseStarts
        w.advance(1_000) // halfway through the 2000 ms pause
        assertEquals(starts, w.advertiseStarts)
        assertEquals(LinkState.DISCONNECTED, w.gateway.state)
        val lines = w.gwRec.diagnostics.size

        w.gateway.resumeDiscoveryNow("pairing window opened")
        w.settle()
        assertEquals(LinkState.DISCOVERING, w.gateway.state, "advertising again at once")
        assertEquals(starts + 1, w.advertiseStarts)
        assertEquals(
            listOf("idle pause ended (pairing window opened) after 3 failure(s) in a row", "DISCONNECTED -> DISCOVERING on StartDiscovery"),
            w.gwRec.diagnostics.drop(lines),
        )
        w.advance(1_000) // the end of the cancelled pause: nothing more happens
        assertEquals(starts + 1, w.advertiseStarts)
        assertEquals(LinkState.DISCOVERING, w.gateway.state)

        // The count started again: the next refusal pauses 500 ms (failure 1 in a row), not 4000 ms.
        w.connectAndBeRefused()
        assertEquals(listOf(500L to 1, 1_000L to 2, 2_000L to 3, 500L to 1), w.gatewayPauses())
    }

    /**
     * Outside a pending pause nothing happens, the failure count included: a gateway not started, advertising, after a
     * pause ended at its own timer, stopped during a pause, or READY; the companion, which has no idle pause.
     */
    @Test
    fun resumeDiscoveryNowOutsideAPauseDoesNothing() {
        val (w, _, co) = noiseWorld(gwSecret = 7, coSecret = 8)
        fun nothingHappens(what: String, driver: LinkDriver, rec: Recorder) {
            val state = driver.state
            val lines = rec.diagnostics.size
            val starts = w.advertiseStarts
            val scanning = w.scanning
            driver.resumeDiscoveryNow("pairing window opened")
            w.settle()
            assertEquals(state, driver.state, what)
            assertEquals(emptyList<String>(), rec.diagnostics.drop(lines), what)
            assertEquals(starts, w.advertiseStarts, what)
            assertEquals(scanning, w.scanning, what)
        }
        nothingHappens("a gateway not started", w.gateway, w.gwRec)
        w.gateway.start()
        w.settle()
        nothingHappens("an advertising gateway", w.gateway, w.gwRec)
        w.connectAndBeRefused()
        w.advance(500)
        assertEquals(LinkState.DISCOVERING, w.gateway.state)
        nothingHappens("after the pause ended at its own timer", w.gateway, w.gwRec)
        w.connectAndBeRefused()
        assertEquals(listOf(500L to 1, 1_000L to 2), w.gatewayPauses(), "the count was kept")
        w.gateway.stop()
        w.settle()
        nothingHappens("a gateway stopped during its pause", w.gateway, w.gwRec)
        w.advance(60_000)
        assertEquals(LinkState.DISCONNECTED, w.gateway.state, "still stopped")
        nothingHappens("the companion, stopped", w.companion, w.coRec)

        co.secret = 7
        w.gateway.start()
        w.companion.start()
        w.settle()
        assertEquals(LinkState.READY, w.gateway.state)
        assertEquals(LinkState.READY, w.companion.state)
        nothingHappens("a READY gateway", w.gateway, w.gwRec)
        nothingHappens("a READY companion", w.companion, w.coRec)
    }

    /**
     * No peer event, timer or transport callback ends the pause early, and none resets the count: during the gateway's
     * 2000 ms pause the refused connection's late loss, a central connecting again (link up, then the connection, which
     * is closed, and a record on it that reaches nobody), a failed connect, a scan report, and the companion's own
     * reconnects and timers running meanwhile. The pause runs its full time, and the failure that follows it is the
     * fourth in a row (4000 ms).
     */
    @Test
    fun aPeerCannotEndTheIdlePause() {
        val w = gatewayInItsThirdPause()
        val starts = w.advertiseStarts
        w.gateway.onLinkLost(w.gwEnds.last())
        w.gateway.onLinkUp()
        val g = PipeEnd(w.net)
        val c = PipeEnd(w.net)
        g.peer = c
        c.peer = g
        w.gateway.onConnected(g)
        w.settle()
        assertTrue(g.closed, "a connection during the pause is closed")
        c.send(byteArrayOf(0x10, 0, 0, 0, 1, 0x55))
        w.gateway.onConnectFailed()
        w.gateway.onPeerFound()
        w.companion.start() // its scan finds nothing while the gateway does not advertise; its timers run
        w.settle()
        w.advance(1_999)
        assertEquals(starts, w.advertiseStarts, "the pause runs its full 2000 ms")
        assertEquals(LinkState.DISCONNECTED, w.gateway.state)
        w.advance(1)
        assertEquals(starts + 1, w.advertiseStarts, "advertising again at the pause's end")
        // The companion, still searching, connects at once and is refused: the fourth failure in a row.
        assertEquals(listOf(500L to 1, 1_000L to 2, 2_000L to 3, 4_000L to 4), w.gatewayPauses())
        assertFalse(w.gwRec.diagnostics.any { it.startsWith("idle pause ended") }, w.gwRec.diagnostics.joinToString("\n"))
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
    fun theReportingKeyringTimesEachHandshakesStepsOnALineOfItsOwn() {
        // EV-B04-BG-3 F12 option E: with a clock, each handshake's steps get one line of their own when the handshake
        // finishes or ends (never appended to the `$`-anchored "Noise X as Y" line): how long the keyring took to give
        // the engine (keys read per handshake), and when each message was sent or read, from the handshake's start.
        val clock = FakeClock()
        val lines = mutableListOf<String>()
        val toy = ToyNoiseKeyring(7)
        val slow = object : NoiseKeyring by toy {
            override fun newHandshake(mode: NoiseMode, initiator: Boolean, prologue: ByteArray): NoiseHandshakeEngine? {
                clock.jump(40) // reading the keys takes 40 ms
                return toy.newHandshake(mode, initiator, prologue)
            }
        }
        val co = ReportingNoiseKeyring(slow, clock) { lines += "co $it" }
        val gw = ReportingNoiseKeyring(ToyNoiseKeyring(7), clock) { lines += "gw $it" }
        val toGw = ArrayDeque<ByteArray>()
        val toCo = ArrayDeque<ByteArray>()
        val results = mutableListOf<String>()
        val coRun = NoiseLinkAuthenticator(co).start(PeerRole.PEER_ROLE_IOS_COMPANION, { _, b -> toGw += b }) { results += "co $it" }
        val gwRun = NoiseLinkAuthenticator(gw).start(PeerRole.PEER_ROLE_ANDROID_GATEWAY, { _, b -> toCo += b }) { results += "gw $it" }
        clock.jump(100)
        gwRun.onRecord(LinkFraming.Channel.CONTROL, toGw.removeFirst())
        clock.jump(200)
        coRun.onRecord(LinkFraming.Channel.CONTROL, toCo.removeFirst())
        clock.jump(300)
        gwRun.onRecord(LinkFraming.Channel.CONTROL, toGw.removeFirst())
        assertEquals(2, results.size, results.toString())
        assertEquals(
            listOf(
                "co Noise PAIRING as initiator",
                "gw Noise PAIRING as responder",
                "co Noise PAIRING handshake steps as initiator: keys 40 ms, message 1 sent at 40 ms, message 2 read at 340 ms, " +
                    "message 3 sent at 340 ms, finished at 340 ms",
                "gw Noise PAIRING handshake steps as responder: keys 0 ms, message 1 read at 0 ms, message 2 sent at 0 ms, " +
                    "message 3 read at 500 ms, finished at 500 ms",
            ),
            lines,
        )
        // A handshake that ends before it finished (the link was lost): one line when it is dropped.
        lines.clear()
        val lost = NoiseLinkAuthenticator(co).start(PeerRole.PEER_ROLE_IOS_COMPANION, { _, _ -> }) { }
        clock.jump(5_000)
        lost.cancel()
        lost.cancel()
        assertEquals(
            listOf(
                "co Noise PAIRING as initiator",
                "co Noise PAIRING handshake steps as initiator: keys 40 ms, message 1 sent at 40 ms, ended at 5040 ms before it finished",
            ),
            lines,
        )
        val mode = Regex("^Noise (PAIRING|RECONNECT) as (initiator|responder)$")
        assertEquals(1, lines.count { mode.matches(it.drop(3)) }, "only the mode line matches its pattern")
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
        // The gateway's drop in the driver turn of its failure (LINK.md 5.2 "Failure") ends the companion's NEGOTIATING
        // as a lost link, before its negotiate timeout: transient, never a rejection.
        assertEquals(
            listOf("NEGOTIATING -> RECONNECTING on LinkLost"),
            w.coRec.diagnostics.filter { it.startsWith("NEGOTIATING -> ") },
            "${w.coRec.diagnostics}",
        )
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

    // ---- The central's rejection back-off (LINK.md 5.1 "Pending work"; EV-B04-BG-2 F7). Mirrors LinkDriverTests.swift ----

    /**
     * As the iPhone's LinkSessionModel.status does for the stored pairing's session: discovery restarts at once on
     * DISCONNECTED. At most [cap] restarts at one clock time, so that a driver without a pace ends the test instead of
     * spinning in one settle (the discovery timeout's restarts, 30 s apart, go on).
     */
    private fun restartOnDisconnect(w: World, cap: Int = 100) {
        var restarts = 0
        var at = -1L
        w.coRec.onState = { s ->
            if (s == LinkState.DISCONNECTED) {
                if (w.clock.now != at) {
                    at = w.clock.now
                    restarts = 0
                }
                if (restarts < cap) {
                    restarts++
                    w.companion.start()
                }
            }
        }
    }

    /** The companion (Noise) against the LT1 echo test: every handshake is rejected on the companion's side. */
    private fun echoWorld(): World {
        val w = World(gwAuth = NoiseLinkAuthenticator(ToyNoiseKeyring(7)), coAuth = NoiseLinkAuthenticator(ToyNoiseKeyring(7)))
        w.echoGateway = true
        w.advertising = true
        restartOnDisconnect(w)
        return w
    }

    private fun rejectionLines(w: World) = w.coRec.diagnostics.filter { it.startsWith("handshake rejected ") }

    /** The line of a rejection that passes its peer over: the [n]-th in a row, the [ofPeer]-th by that peer (n >= 9). */
    private fun excludeLine(n: Int, ofPeer: Int) =
        "handshake rejected $n times in a row, $ofPeer by that peer: it is passed over for 300000 ms; the scan goes on, next attempt in 300000 ms"

    /** The line of a failure of this side before the peer sent anything (no keys): paced, held against no peer. */
    private fun localFailureLine(n: Int, delay: Long) =
        "handshake rejected $n times in a row: next attempt in $delay ms (this side failed before the peer sent anything: no peer is held responsible)"

    /** The shortest and the longest time between two connects from the [from]-th (0-based) on; null with fewer than two. */
    private fun gaps(times: List<Long>, from: Int): Pair<Long, Long>? {
        if (times.size <= from + 1) return null
        val d = times.drop(from).zipWithNext { a, b -> b - a }
        return d.min() to d.max()
    }

    /** The most connects within any hour from [start] on. */
    private fun perHourMax(times: List<Long>, start: Long): Int {
        val late = times.filter { it >= start }
        return late.maxOfOrNull { t -> late.count { it >= t && it < t + 3_600_000 } } ?: 0
    }

    /**
     * A companion keyring whose key read fails for the next [failNext] handshakes (`no keys for …`: a failure of this side
     * before the peer sent anything, review round 7), else the toy keyring's.
     */
    private class FlakyKeyring(val inner: ToyNoiseKeyring) : NoiseKeyring {
        var failNext = 0
        var faults = 0
            private set
        override fun initiatorMode() = inner.initiatorMode()
        override fun newHandshake(mode: NoiseMode, initiator: Boolean, prologue: ByteArray): NoiseHandshakeEngine? {
            if (failNext > 0) {
                failNext--
                faults++
                return null
            }
            return inner.newHandshake(mode, initiator, prologue)
        }
        override fun pairingBinding() = inner.pairingBinding()
        override fun handshakeFailed(mode: NoiseMode?, initiator: Boolean) = inner.handshakeFailed(mode, initiator)
        override fun sessionConfirmed(mode: NoiseMode, initiator: Boolean) = inner.sessionConfirmed(mode, initiator)
    }

    /**
     * Noise on both phones, the companion's keyring [co]; the paired gateway out of range while a stray echo responder (an
     * unpaired gateway's LT1 echo test) is rejected twelve times in a row and so passed over.
     */
    private fun strayTwelveWorld(co: NoiseKeyring, startDelaysIgnored: Boolean): World {
        val w = World(gwAuth = NoiseLinkAuthenticator(ToyNoiseKeyring(7)), coAuth = NoiseLinkAuthenticator(co))
        restartOnDisconnect(w)
        w.advertising = false
        w.strayAdvertising = true
        w.startDelaysIgnored = startDelaysIgnored
        w.companion.start()
        w.settle()
        repeat(1_800) { if (w.strayConnects < 12) w.advance(1_000) }
        return w
    }

    @Test
    fun aGatewayThatRejectsEveryHandshakeIsRetriedAtABoundedPace() {
        val w = echoWorld()
        w.companion.start()
        w.settle()
        repeat(3_600) { w.advance(1_000) } // one hour
        val delays = listOf(2_000L, 4_000L, 8_000L, 16_000L, 32_000L, 64_000L, 128_000L, 256_000L, 300_000L, 300_000L, 300_000L)
        val times = delays.runningFold(0L) { t, d -> t + d }
        assertEquals(times, w.connectTimes.take(12), "each connect after the back-off, no sooner")
        assertEquals(delays, w.startDelays, "a connect at a window's end starts at once (the back-off ended with it)")
        assertEquals((1..11).map { "handshake rejected $it times in a row: next attempt in ${delays[it - 1]} ms" } + excludeLine(12, 12), rejectionLines(w).take(12))
        val perMinute = (0L until 3_600_000L step 1_000L).maxOf { s -> w.connectTimes.count { it >= s && it < s + 60_000 } }
        assertTrue(perMinute <= 5, "attempts in any minute: $perMinute")
        // From the twelfth on the port passes that peer over for one back-off cap after each of its rejections: the scan
        // goes on (never a wait with nothing pending), the peer gets at most one connect per window, and the window ends
        // by itself (review round 7: the identifier is not authenticated): here at the next discovery restart.
        assertEquals(setOf("gateway"), w.excluded)
        assertTrue(w.centralHasWork, "${w.companion.state}")
        assertEquals(w.echoes, w.companion.rejectedHandshakesInARow, "what the app shows")
        assertEquals(1, w.companion.peersExcludedAfterRejections)
        assertEquals(w.connects, w.echoes)
        assertTrue(w.connects > 12, "${w.connects}")
        val afterTwelfth = checkNotNull(gaps(w.connectTimes, 11)) { "no connect after the twelfth: ${w.connectTimes}" }
        assertTrue(afterTwelfth.first >= 300_000L && afterTwelfth.second <= 300_000L + LinkPolicy.DISCOVERY_TIMEOUT_MS, "${w.connectTimes}")
        assertEquals(excludeLine(w.echoes, w.echoes), rejectionLines(w).last())
        assertFalse(w.coRec.diagnostics.any { it.startsWith("start refused") })
        val dayStart = w.clock.now
        repeat(24 * 60) {
            w.advance(60_000)
            assertTrue(w.centralHasWork, "nothing pending at ${w.clock.now} ms")
        }
        assertTrue(perHourMax(w.connectTimes, dayStart) <= 12, "at most one connect per window, 12 an hour")
        assertTrue(checkNotNull(gaps(w.connectTimes, 11)) { "no connect after the twelfth: ${w.connectTimes}" }.first >= 300_000L)

        // A Bluetooth stack that ignores the start delay: the twelve rejections come at once, then the same pace, now
        // bounded by the window alone (the peer keeps its identifier).
        val v = echoWorld()
        v.startDelaysIgnored = true
        v.companion.start()
        v.settle()
        assertEquals(12, v.echoes)
        assertEquals(List(12) { 0L }, v.connectTimes)
        assertEquals(excludeLine(12, 12), rejectionLines(v).last())
        assertTrue(v.centralHasWork)
        v.advance(24 * 3_600_000L)
        val vGaps = gaps(v.connectTimes, 11)!!
        assertTrue(vGaps.first >= 300_000L && perHourMax(v.connectTimes, 3_600_000L) <= 12, "${v.connectTimes.take(20)}")
        assertTrue(v.centralHasWork)
    }

    @Test
    fun oneRejectionThenSuccessRecoversWithinTheFirstBackoff() {
        val w = echoWorld()
        w.companion.start()
        w.settle()
        assertEquals(listOf("handshake rejected 1 times in a row: next attempt in 2000 ms"), rejectionLines(w))
        assertEquals(LinkState.CONNECTING, w.companion.state)
        assertTrue(w.connectPending)
        assertEquals(listOf(2_000L), w.startDelays)
        assertEquals(1, w.companion.rejectedHandshakesInARow, "what the app shows")
        assertEquals(0, w.companion.peersExcludedAfterRejections)
        // The owner stops the echo test and starts the LK1 session (EV-B04-BG-2 B12).
        w.echoGateway = false
        w.gateway.start()
        w.settle()
        w.advance(1_999)
        assertEquals(LinkState.CONNECTING, w.companion.state, "the paced connect has not started yet")
        w.advance(1)
        assertEquals(LinkState.READY, w.companion.state)
        assertEquals(LinkState.READY, w.gateway.state)
        assertEquals(true, w.coRec.authenticated)
        assertEquals(2_000L, w.clock.now)
        assertTrue(w.coRec.diagnostics.contains("rejection back-off reset (authenticated READY) after 1 rejected handshake(s) in a row"))
        assertEquals(0, w.companion.rejectedHandshakesInARow)
        // The authenticated READY reset the count: a rejection after it starts again at the base.
        w.echoGateway = true
        w.radioLoss()
        w.advertising = true
        w.settle()
        assertEquals(List(2) { "handshake rejected 1 times in a row: next attempt in 2000 ms" }, rejectionLines(w))
    }

    @Test
    fun theAppComingToTheFrontResetsTheRejectionBackoff() {
        val w = echoWorld()
        w.companion.start()
        w.settle()
        w.advance(2_000)
        w.advance(4_000) // rejections at 0, 2 and 6 s; the fourth connect starts at 14 s
        assertEquals(3, rejectionLines(w).size)
        assertEquals(LinkState.CONNECTING, w.companion.state)
        assertEquals(8_000L, w.startDelays.last())
        // The owner starts the LK1 session, then opens the iPhone app (LinkSessionModel.setAppInFront).
        w.echoGateway = false
        w.gateway.start()
        w.settle()
        w.companion.resetRejectionBackoff("app in front")
        w.companion.refreshPendingConnect()
        w.settle()
        assertEquals(LinkState.READY, w.companion.state, "the re-issued connect starts at once, not 8 s later")
        assertEquals(6_000L, w.clock.now)
        assertTrue(w.coRec.diagnostics.contains("rejection back-off reset (app in front) after 3 rejected handshake(s) in a row"))

        // A peer passed over too: the same gateway, now running its LK1 session, is passed over for its window; the app
        // coming to the front readmits it at once.
        val h = echoWorld()
        h.startDelaysIgnored = true
        h.companion.start()
        h.settle()
        assertEquals(12, h.echoes)
        assertTrue(h.centralHasWork)
        assertEquals(1, h.companion.peersExcludedAfterRejections)
        h.echoGateway = false
        h.gateway.start()
        h.settle()
        repeat(200) { h.advance(1_000) } // within the window
        assertEquals(12, h.connects)
        assertNotEquals(LinkState.READY, h.companion.state)
        assertTrue(h.centralHasWork)
        assertEquals(setOf("gateway"), h.excluded)
        h.companion.resetRejectionBackoff("app in front")
        h.companion.refreshPendingConnect() // nothing pending: nothing to re-issue
        h.settle()
        assertEquals(LinkState.READY, h.companion.state)
        assertEquals(true, h.coRec.authenticated)
        assertTrue(h.excluded.isEmpty())
        assertEquals(200_000L, h.clock.now)
        assertTrue(h.coRec.diagnostics.contains("rejection back-off reset (app in front) after 12 rejected handshake(s) in a row"))
        assertEquals(0, h.companion.rejectedHandshakesInARow)
        assertEquals(0, h.companion.peersExcludedAfterRejections)
    }

    @Test
    fun stopStartAndANewPairingResetItAndBleFailuresAndTimeoutsNeitherCountNorReset() {
        val w = echoWorld()
        w.companion.start()
        w.settle()
        w.advance(2_000) // two rejections; the third connect starts at 6 s
        // A connect that fails (BLE) is no rejection and resets nothing: the next rejection is the third.
        w.connectsFail = true
        w.advance(4_000)
        w.connectsFail = false
        w.advance(2_000)
        assertEquals(
            listOf(
                "handshake rejected 1 times in a row: next attempt in 2000 ms",
                "handshake rejected 2 times in a row: next attempt in 4000 ms",
                "handshake rejected 3 times in a row: next attempt in 8000 ms",
            ),
            rejectionLines(w),
        )
        // Stop/Start: the first connect starts at once.
        w.coRec.onState = null // LinkSessionModel.stop: no restart
        w.companion.stop()
        w.settle()
        assertTrue(w.coRec.diagnostics.contains("rejection back-off reset (stop) after 3 rejected handshake(s) in a row"))
        restartOnDisconnect(w)
        val delays = w.startDelays.toList()
        w.companion.start()
        w.settle()
        assertEquals(delays + 2_000L, w.startDelays, "at once, then paced again")
        assertEquals("handshake rejected 1 times in a row: next attempt in 2000 ms", rejectionLines(w).last())
        // A new pairing (LinkSessionModel.pair with the running session's keyring).
        w.companion.resetRejectionBackoff("new pairing")
        w.companion.refreshPendingConnect()
        w.settle()
        assertTrue(w.coRec.diagnostics.contains("rejection back-off reset (new pairing) after 1 rejected handshake(s) in a row"))
        assertEquals(delays + listOf(2_000L, 2_000L), w.startDelays, "the re-issued connect started at once")

        // Handshakes that time out (a gateway that never answers) are never rejections.
        val t = echoWorld()
        t.echoGateway = false
        t.silentGateway = true
        t.companion.start()
        t.settle()
        repeat(600) { t.advance(1_000) }
        assertTrue(t.echoes >= 2, "${t.echoes}")
        assertEquals(emptyList<String>(), rejectionLines(t))
    }

    /**
     * A gateway that holds other keys (re-paired, reinstalled, paired with another iPhone; LINK.md 5.1 "Unanswered
     * handshakes", review round 5) fails the companion's first handshake message itself and ends the connection, so the
     * companion sees a lost link in AUTHENTICATING, never a rejection: the reconnect back-off and the gateway's idle
     * pause pace it, the rejection count stays at zero and there is no hold. Each such handshake is counted as
     * unanswered, and after ten minutes the hint is due, with nothing else changed: every handshake is still a
     * RECONNECT, the pin stays and no trust is erased (ADR-0005 amendment 2026-12-06, decisions 2 and 3).
     */
    @Test
    fun aGatewayWithOtherKeysIsNoRejection() {
        val co = ToyNoiseKeyring(7).apply { pinned = true } // RECONNECT, as for a stored pairing
        val gw = ToyNoiseKeyring(9)
        val w = World(gwAuth = NoiseLinkAuthenticator(gw), coAuth = NoiseLinkAuthenticator(co))
        restartOnDisconnect(w)
        w.gateway.start()
        w.companion.start()
        w.settle()
        repeat(600) { w.advance(1_000) } // ten minutes
        assertTrue(gw.failures.size >= 2 && gw.failures.all { it.endsWith(" responder") }, "${gw.failures}")
        assertEquals(emptyList<String>(), co.failures, "the companion's own handshake never fails")
        assertTrue(w.coRec.diagnostics.contains("AUTHENTICATING -> RECONNECTING on LinkLost"), w.coRec.diagnostics.takeLast(5).joinToString("\n"))
        assertEquals(emptyList<String>(), rejectionLines(w))
        assertEquals(0, w.companion.rejectedHandshakesInARow)
        assertEquals(0, w.companion.peersExcludedAfterRejections)
        assertTrue(w.companion.unansweredHandshakesSinceReady >= LinkPolicy.UNANSWERED_HINT_AFTER_IN_A_ROW, "${w.companion.unansweredHandshakesSinceReady}")
        assertEquals(gw.failures.size, w.companion.unansweredHandshakesSinceReady, "one per refused message 1")
        assertTrue(w.companion.notRecognisedHintDue)
        assertEquals(1, w.coRec.diagnostics.count { hintDueLine.matches(it) }, "${unansweredLines(w.coRec).takeLast(2)}")
        assertTrue(co.modes.size >= LinkPolicy.UNANSWERED_HINT_AFTER_IN_A_ROW && co.modes.all { it == NoiseMode.RECONNECT }, "${co.modes}")
        assertTrue(co.pinned, "the pin stays")
        assertEquals(0, w.coErased, "no trust erased")
        assertEquals(0, w.gateway.unansweredHandshakesSinceReady)
    }

    /** A gateway keyring that holds no pin (its app reinstalled, or unpaired while the iPhone was away): no RECONNECT. */
    private class NoPinKeyring(val inner: ToyNoiseKeyring) : NoiseKeyring {
        override fun initiatorMode() = inner.initiatorMode()
        override fun newHandshake(mode: NoiseMode, initiator: Boolean, prologue: ByteArray): NoiseHandshakeEngine? =
            if (mode == NoiseMode.RECONNECT) null else inner.newHandshake(mode, initiator, prologue)
        override fun pairingBinding() = inner.pairingBinding()
        override fun handshakeFailed(mode: NoiseMode?, initiator: Boolean) = inner.handshakeFailed(mode, initiator)
        override fun sessionConfirmed(mode: NoiseMode, initiator: Boolean) = inner.sessionConfirmed(mode, initiator)
    }

    /** The app's gateway keyring refuses a finished PAIRING whose window closed before message 3 (NoiseKeys.kt). */
    private class PairingRefused : IllegalStateException("the pairing window closed before this PAIRING's message 3")

    /**
     * A gateway keyring whose pairing window closes before message 3: the finished PAIRING responder is refused where
     * the app's GatewayNoiseKeyring refuses it, when the handshake turns into its transport (`noise PairingRefused`).
     */
    private class WindowClosesBeforeMessage3(private val inner: ToyNoiseKeyring) : NoiseKeyring by inner {
        override fun newHandshake(mode: NoiseMode, initiator: Boolean, prologue: ByteArray): NoiseHandshakeEngine? {
            val e = inner.newHandshake(mode, initiator, prologue)
            if (mode != NoiseMode.PAIRING || initiator) return e
            return object : NoiseHandshakeEngine by e {
                override fun intoTransport(): NoiseTransport = throw PairingRefused()
            }
        }
    }

    /** [inner], with its first handshake record changed on its way out by [rewrite] (a peer that sends another one). */
    private class FirstRecordRewritten(
        private val inner: LinkAuthenticator,
        private val rewrite: (LinkFraming.Channel, ByteArray) -> Pair<LinkFraming.Channel, ByteArray>,
    ) : LinkAuthenticator {
        override fun start(
            localRole: PeerRole,
            send: (LinkFraming.Channel, ByteArray) -> Unit,
            done: (HandshakeResult) -> Unit,
        ): Handshake {
            var first = true
            return inner.start(localRole, { channel, record ->
                if (first) {
                    first = false
                    val (c, r) = rewrite(channel, record)
                    send(c, r)
                } else {
                    send(channel, record)
                }
            }, done)
        }
    }

    /**
     * The refusal contract before a session exists (LINK.md 5.2 "Failure" and section 6; ADR-0005 amendment 2026-12-06,
     * decision 1; today's behaviour, locked): whatever the reason the gateway refuses the companion's message 1 (no pin,
     * other keys, no pairing window, an unknown mode, a handshake record on another channel, a message 1 with a
     * payload), it hands its transport nothing (counted where the gateway hands units to it, so a unit lost in the drop
     * would still count), asks for the central's drop once in the same driver turn, before it announces its pause, and
     * pauses alike; the companion sees only a lost link in AUTHENTICATING. A PAIRING refused at message 3 (a wrong PSK,
     * or the window closed before message 3) hands its transport message 2 and nothing after it, then the same drop and
     * pause; the companion, whose XK handshake finished, sees the lost link in NEGOTIATING. No reason reaches the air.
     * An empty first record (`unexpected first record`) cannot arrive: LF1 refuses an empty record (EMPTY_RECORD)
     * before the authenticator sees it. This runs toy keyrings on a fake clock, so it shows the same units, the same
     * drop and the same pause for every cause, not the same timing: with a pin or an open window the app's gateway
     * reads its sealed stored key before it fails (LINK.md 6, an open residual, device check D13).
     */
    @Test
    fun everyPreReadyRefusalLooksTheSameOnTheWire() {
        class Case(val name: String, val reason: (String) -> Boolean, val gw: NoiseKeyring, val co: LinkAuthenticator)
        fun pinned() = ToyNoiseKeyring(7).apply { pinned = true } // RECONNECT, as for a stored pairing
        val cases = listOf(
            Case("no pin", { it == "cannot run RECONNECT" }, NoPinKeyring(ToyNoiseKeyring(7)), NoiseLinkAuthenticator(pinned())),
            Case("other keys", { it.startsWith("noise ") }, ToyNoiseKeyring(9), NoiseLinkAuthenticator(pinned())),
            Case(
                "no pairing window", { it == "cannot run PAIRING: no pairing window" },
                ToyNoiseKeyring(7, binding = null), NoiseLinkAuthenticator(ToyNoiseKeyring(7)),
            ),
            Case(
                "unknown mode", { it == "unknown mode" }, ToyNoiseKeyring(7),
                FirstRecordRewritten(NoiseLinkAuthenticator(pinned())) { c, r -> c to r.copyOf().also { it[0] = 9 } },
            ),
            Case(
                "handshake record on BULK", { it == "handshake record on BULK" }, ToyNoiseKeyring(7),
                FirstRecordRewritten(NoiseLinkAuthenticator(pinned())) { _, r -> LinkFraming.Channel.BULK to r },
            ),
            Case(
                "a message 1 with a payload", { it == "unexpected handshake payload" }, ToyNoiseKeyring(7),
                FirstRecordRewritten(NoiseLinkAuthenticator(pinned())) { c, r -> c to r + byteArrayOf(1) },
            ),
        )
        // Refused at PAIRING message 3: the gateway already sent message 2 (one unit here).
        val atMessage3 = listOf(
            Case(
                "wrong PSK", { it.startsWith("noise ") }, ToyNoiseKeyring(7),
                NoiseLinkAuthenticator(ToyNoiseKeyring(7, psk = 5)),
            ),
            Case(
                "window closed before message 3", { it == "noise PairingRefused" },
                WindowClosesBeforeMessage3(ToyNoiseKeyring(7)), NoiseLinkAuthenticator(ToyNoiseKeyring(7)),
            ),
        )
        fun observe(case: Case): List<String> {
            val w = World(gwAuth = NoiseLinkAuthenticator(case.gw), coAuth = case.co)
            w.gateway.start()
            w.companion.start()
            w.settle()
            val gw = w.gwRec.diagnostics
            val failed = gw.filter { it.startsWith("handshake failed: ") }
            assertEquals(1, failed.size, "${case.name}: $gw")
            assertTrue(case.reason(failed.single().removePrefix("handshake failed: ")), "${case.name}: ${failed.single()}")
            assertEquals(1, w.gwEnds.size, case.name)
            assertEquals(0, w.gwRec.readyCount + w.coRec.readyCount, case.name)
            val pause = gw.indexOfFirst { it.startsWith("waiting for a new connection in ") }
            assertTrue(pause >= 0, "${case.name}: $gw")
            return listOf(
                "units handed to the gateway's transport: ${w.gwEnds.single().sentUnits.size}",
                "closeConnection: ${w.gwCloseAt.size}, before the pause: ${w.gwCloseAt.all { it <= pause }}",
                "gateway: ${gw[pause]}",
                "companion: ${w.coRec.diagnostics.filter { it.startsWith("AUTHENTICATING -> ") || it.startsWith("NEGOTIATING -> ") }}",
            )
        }
        val expected = listOf(
            "units handed to the gateway's transport: 0",
            "closeConnection: 1, before the pause: true",
            "gateway: waiting for a new connection in 500 ms (failure 1 in a row)",
            "companion: [AUTHENTICATING -> RECONNECTING on LinkLost]",
        )
        cases.forEach { case -> assertEquals(expected, observe(case), case.name) }
        val expectedAtMessage3 = listOf(
            "units handed to the gateway's transport: 1",
            "closeConnection: 1, before the pause: true",
            "gateway: waiting for a new connection in 500 ms (failure 1 in a row)",
            "companion: [AUTHENTICATING -> NEGOTIATING on Authenticated, NEGOTIATING -> RECONNECTING on LinkLost]",
        )
        atMessage3.forEach { case -> assertEquals(expectedAtMessage3, observe(case), case.name) }
    }

    /**
     * Review round 6: anything that advertises the public service UUID and answers message 1 is counted, a stray
     * responder too (the LT1 echo test of an unpaired gateway, a hostile peer). From its own `exclude_after_in_a_row`-th
     * rejection in a row the port passes that peer over for a window and the scan goes on: never a wait with nothing
     * pending, at most one connect to the stray per window, and the paired gateway, back in range next to the stray,
     * reaches an authenticated READY by itself within one back-off (before round 6, the hold outlasted the stray until
     * the owner opened the app).
     */
    @Test
    fun aStrayResponderNeverKeepsTheCentralFromItsGateway() {
        for (ignored in listOf(false, true)) {
            val w = echoWorld()
            w.echoGateway = false
            w.advertising = false // the paired gateway is out of range
            w.strayAdvertising = true
            w.startDelaysIgnored = ignored
            w.companion.start()
            w.settle()
            repeat(1_800) { if (w.strayConnects < 12) w.advance(1_000) } // at the back-off's pace (at once if ignored)
            assertEquals(12, w.strayConnects, "start delays ignored $ignored")
            assertTrue(w.centralHasWork, "the scan goes on ($ignored): ${w.companion.state}")
            assertEquals(setOf("stray"), w.excluded)
            assertEquals(1, w.companion.peersExcludedAfterRejections)
            repeat(3_600) {
                w.advance(1_000)
                assertTrue(w.centralHasWork, "nothing pending at ${w.clock.now} ms ($ignored)")
            }
            val strayGaps = checkNotNull(gaps(w.connectTimes, 11)) { "no connect to the stray after its twelfth ($ignored): ${w.connectTimes}" }
            assertTrue(strayGaps.first >= 300_000L, "at most one connect to the stray per window ($ignored): ${w.connectTimes}")
            assertEquals(w.connects, w.strayConnects)
            assertEquals(1, w.companion.peersExcludedAfterRejections, "one peer, passed over again and again")
            // The paired gateway is back in range; the stray stays.
            val strayBefore = w.strayConnects
            w.gateway.start()
            w.settle()
            val back = w.clock.now
            repeat(300) { if (w.companion.state != LinkState.READY) w.advance(1_000) }
            assertEquals(LinkState.READY, w.companion.state, "$ignored")
            assertEquals(true, w.coRec.authenticated)
            assertTrue(w.clock.now - back <= 300_000L, "$ignored: ${w.clock.now - back} ms")
            assertEquals(strayBefore, w.strayConnects)
            assertEquals(0, w.companion.rejectedHandshakesInARow)
            assertTrue(w.excluded.isEmpty())

            // The gateway back right after the twelfth rejection: READY at most one back-off (300 s) later.
            val q = echoWorld()
            q.echoGateway = false
            q.advertising = false
            q.strayAdvertising = true
            q.startDelaysIgnored = ignored
            q.companion.start()
            q.settle()
            repeat(1_800) { if (q.strayConnects < 12) q.advance(1_000) }
            val twelfth = q.clock.now
            q.gateway.start()
            q.settle()
            repeat(300) { if (q.companion.state != LinkState.READY) q.advance(1_000) }
            assertEquals(LinkState.READY, q.companion.state, "$ignored")
            assertEquals(true, q.coRec.authenticated)
            assertTrue(q.clock.now - twelfth <= 300_000L, "$ignored: ${q.clock.now - twelfth} ms")
            assertEquals(12, q.strayConnects)
        }
    }

    /**
     * Review round 7: the count paces every connect, but a peer is passed over only for its own failures. After a stray's
     * twelve (it is passed over), the paired gateway's own first rejection (an echo test on it, or an NV1 skew: it
     * answered) does not pass the gateway over, and neither does a failure of this side before the peer sent anything
     * (the iPhone's key read failed), not even fourteen in a row: the gateway, healthy again, reaches an authenticated
     * READY by itself at the back-off's pace. Before, one shared count passed the gateway over at its first counted
     * failure after the stray's twelve, until the owner acted.
     */
    @Test
    fun aStraysRejectionsNeverPassThePairedGatewayOver() {
        for (ignored in listOf(false, true)) {
            // The gateway answers and rejects once (an echo test on it), then runs its LK1 session.
            val a = strayTwelveWorld(ToyNoiseKeyring(7), ignored)
            assertEquals(12, a.strayConnects, "$ignored")
            assertEquals(setOf("stray"), a.excluded)
            assertEquals(1, a.companion.peersExcludedAfterRejections)
            a.strayAdvertising = false
            a.echoGateway = true
            a.advertising = true
            var passedOverAtItsRejection: Pair<Set<String>, Int>? = null
            val restart = a.coRec.onState
            a.coRec.onState = { s ->
                if (s == LinkState.DISCONNECTED && a.echoGateway && a.echoes == 13) {
                    passedOverAtItsRejection = a.excluded to a.companion.peersExcludedAfterRejections
                    a.echoGateway = false // the owner stops the echo test and starts the LK1 session
                    a.gateway.start()
                }
                restart?.invoke(s)
            }
            val echoAt = a.clock.now
            repeat(600) { if (a.companion.state != LinkState.READY) a.advance(1_000) }
            assertEquals(13, a.echoes, "$ignored")
            assertEquals(false, passedOverAtItsRejection?.first?.contains("gateway"), "$ignored: $passedOverAtItsRejection")
            assertEquals(1, passedOverAtItsRejection?.second, "$ignored: $passedOverAtItsRejection")
            assertEquals("handshake rejected 13 times in a row: next attempt in 300000 ms", rejectionLines(a).getOrNull(12), "$ignored: ${rejectionLines(a).takeLast(2)}")
            assertEquals(LinkState.READY, a.companion.state, "$ignored")
            assertEquals(true, a.coRec.authenticated)
            assertTrue(a.clock.now - echoAt <= 600_000L, "$ignored: ${a.clock.now - echoAt} ms")

            // One failure of this side (the key read) on the gateway's first connection after the stray's twelve.
            val co = FlakyKeyring(ToyNoiseKeyring(7))
            val b = strayTwelveWorld(co, ignored)
            b.strayAdvertising = false
            co.failNext = 1
            b.gateway.start()
            b.settle()
            val back = b.clock.now
            repeat(600) { if (b.companion.state != LinkState.READY) b.advance(1_000) }
            assertEquals(1, co.faults)
            assertEquals(localFailureLine(13, 300_000L), rejectionLines(b).getOrNull(12), "$ignored: ${rejectionLines(b).takeLast(2)}")
            assertEquals(LinkState.READY, b.companion.state, "$ignored")
            assertEquals(true, b.coRec.authenticated)
            assertTrue(b.clock.now - back <= 600_000L, "$ignored: ${b.clock.now - back} ms")

            // Fourteen in a row on the paired gateway, no stray: paced, never passed over.
            val co2 = FlakyKeyring(ToyNoiseKeyring(7))
            co2.failNext = 14
            val c = World(gwAuth = NoiseLinkAuthenticator(ToyNoiseKeyring(7)), coAuth = NoiseLinkAuthenticator(co2))
            restartOnDisconnect(c)
            c.startDelaysIgnored = ignored
            c.gateway.start()
            c.companion.start()
            c.settle()
            repeat(3_600) { if (c.companion.state != LinkState.READY) c.advance(1_000) }
            assertEquals(14, co2.faults)
            assertEquals(14, rejectionLines(c).size, "$ignored")
            assertTrue(rejectionLines(c).all { it.endsWith("no peer is held responsible)") }, "$ignored: ${rejectionLines(c).takeLast(2)}")
            assertEquals(LinkState.READY, c.companion.state, "$ignored")
            assertEquals(true, c.coRec.authenticated)
            assertFalse(c.coRec.diagnostics.any { "by that peer" in it })
        }
    }

    /**
     * Review round 7: the exclusion is keyed on an identifier nobody authenticates (iOS derives it from the over-the-air
     * address), so a peer advertising from the paired gateway's address, with the gateway out of range, gets the
     * gateway's identifier passed over. The window ends by itself: once the peer has gone the gateway, back and healthy,
     * reaches an authenticated READY at the first scan after the window, with the scan pending all along (before, it
     * stayed passed over until the owner acted).
     */
    @Test
    fun aPeerPassedOverIsLookedForAgainAfterItsWindow() {
        for (ignored in listOf(false, true)) {
            val w = echoWorld()
            w.echoGateway = false
            w.advertising = false // the paired gateway is out of range
            w.strayAdvertising = true
            w.strayIdentity = { "gateway" } // it advertises from the paired gateway's address
            w.startDelaysIgnored = ignored
            w.companion.start()
            w.settle()
            repeat(1_800) { if (w.strayConnects < 12) w.advance(1_000) }
            assertEquals(12, w.strayConnects, "$ignored")
            assertEquals(setOf("gateway"), w.excluded, "$ignored")
            val twelfth = w.clock.now
            w.strayAdvertising = false
            w.gateway.start()
            w.settle()
            var nothingPending = false
            repeat(400) {
                if (w.companion.state != LinkState.READY) {
                    w.advance(1_000)
                    if (!w.centralHasWork) nothingPending = true
                }
            }
            assertEquals(LinkState.READY, w.companion.state, "$ignored")
            assertEquals(true, w.coRec.authenticated)
            val after = w.clock.now - twelfth
            assertTrue(after >= 300_000L && after <= 300_000L + LinkPolicy.DISCOVERY_TIMEOUT_MS, "$ignored: READY $after ms after the twelfth")
            assertFalse(nothingPending)
            assertEquals(12, w.strayConnects)
        }
    }

    /**
     * Review round 3 / 7: every later rejection of a peer passed over passes it over again (its window starts again), and
     * another peer, or the same responder under a new address, is counted apart: passed over at its own twelfth, while
     * the first stays passed over. The app counts each peer once.
     */
    @Test
    fun everyLaterRejectionPassesItsPeerOverAgainAndAnotherPeerIsCountedApart() {
        val w = echoWorld()
        w.echoGateway = false
        w.advertising = false
        w.strayAdvertising = true
        w.startDelaysIgnored = true // its rejections come back to back
        var identity = "stray-a"
        w.strayIdentity = { identity }
        w.companion.start()
        w.settle()
        assertEquals(12, w.strayConnects)
        assertEquals(setOf("stray-a"), w.excluded)
        assertEquals(1, w.companion.peersExcludedAfterRejections)
        assertEquals(excludeLine(12, 12), rejectionLines(w).last())
        identity = "stray-b" // a new address
        w.advance(LinkPolicy.DISCOVERY_TIMEOUT_MS.toLong()) // the next scan reports it
        assertEquals(24, w.strayConnects)
        assertEquals(setOf("stray-a", "stray-b"), w.excluded)
        assertEquals(2, w.companion.peersExcludedAfterRejections)
        assertEquals((13..23).map { "handshake rejected $it times in a row: next attempt in 300000 ms" }, rejectionLines(w).subList(12, 23))
        assertEquals(excludeLine(24, 12), rejectionLines(w).last())
        // Its window ends: its next rejection, its thirteenth, passes it over again; still two peers.
        w.advance(300_000)
        assertEquals(25, w.strayConnects)
        assertEquals(excludeLine(25, 13), rejectionLines(w).last())
        assertEquals(setOf("stray-b"), w.excluded)
        assertEquals(2, w.companion.peersExcludedAfterRejections)
    }

    // ---- Unanswered handshakes (LINK.md 5.1 "Unanswered handshakes"; ADR-0005 amendment 2026-12-06, decision 3). Mirrors LinkDriverTests.swift ----

    /** The line logged once the not-answered hint is due (once since the last reset). */
    private val hintDueLine = Regex("handshake unanswered \\d+ times over \\d+ s since the last authenticated READY: the gateway may no longer know this iPhone, or the link is disturbed; nothing changed, the search goes on")

    private fun unansweredLines(r: Recorder) = r.diagnostics.filter { it.startsWith("handshake unanswered") }

    /** The line of the [n]-th unanswered handshake, the link ended by [cause] [afterMs] after this side's first record. */
    private fun unansweredLine(cause: String, afterMs: Long, n: Int) =
        "handshake unanswered: the link ended ($cause) $afterMs ms after this side's first handshake record, before any record from the peer: $n since the last authenticated READY (transient; nothing changed)"

    /** A handshake that sends one record on CONTROL when it starts, then waits: it never completes by itself. */
    private class OneRecordThenWait : LinkAuthenticator {
        var received = 0
        override fun start(
            localRole: PeerRole,
            send: (LinkFraming.Channel, ByteArray) -> Unit,
            done: (HandshakeResult) -> Unit,
        ): Handshake {
            send(LinkFraming.Channel.CONTROL, byteArrayOf(1, 2, 3))
            return object : Handshake {
                override fun onRecord(channel: LinkFraming.Channel, record: ByteArray) { received++ }
                override fun cancel() {}
            }
        }
    }

    /** A handshake that waits for the peer to speak first and sends nothing: it never completes by itself. */
    private object WaitsForThePeer : LinkAuthenticator {
        override fun start(
            localRole: PeerRole,
            send: (LinkFraming.Channel, ByteArray) -> Unit,
            done: (HandshakeResult) -> Unit,
        ): Handshake = object : Handshake {
            override fun onRecord(channel: LinkFraming.Channel, record: ByteArray) {}
            override fun cancel() {}
        }
    }

    /** An authenticator that can be replaced between handshakes: [inner] at each start. */
    private class Swappable(var inner: LinkAuthenticator) : LinkAuthenticator {
        override fun start(
            localRole: PeerRole,
            send: (LinkFraming.Channel, ByteArray) -> Unit,
            done: (HandshakeResult) -> Unit,
        ): Handshake = inner.start(localRole, send, done)
    }

    /**
     * The companion (Noise, a stored pairing) against a gateway that never answers, whose connects wait until the test
     * answers them ([unansweredAt]); discovery restarts at once on DISCONNECTED, as for the stored pairing's session.
     */
    private fun silentWorld(): World {
        val w = World(coAuth = NoiseLinkAuthenticator(ToyNoiseKeyring(7).apply { pinned = true }))
        w.silentGateway = true
        w.advertising = true
        w.connectsWait = true
        restartOnDisconnect(w)
        w.companion.start()
        w.settle()
        return w
    }

    /** At [atMs] (clock time) the silent gateway answers the pending connect; the radio drops it in AUTHENTICATING. */
    private fun unansweredAt(w: World, atMs: Long) {
        w.advance(atMs - w.clock.now)
        assertTrue(w.connectPending, "no pending connect at ${w.clock.now} ms in ${w.companion.state}")
        w.answerConnect()
        w.settle()
        assertEquals(LinkState.AUTHENTICATING, w.companion.state)
        w.radioLoss()
        w.settle()
    }

    /**
     * The refusal before a session as the companion sees it (LINK.md 5.2 "Failure"): a gateway with other keys fails
     * message 1 and drops the central in the same turn, so the companion's AUTHENTICATING ends at that drop, by a lost
     * link, not by its authenticate timeout. Counted as unanswered, never as a rejection.
     */
    @Test
    fun aRefusedReconnectEndsAuthenticatingAtTheGatewaysDrop() {
        val co = ToyNoiseKeyring(7).apply { pinned = true }
        val gw = ToyNoiseKeyring(9)
        val w = World(gwAuth = NoiseLinkAuthenticator(gw), coAuth = NoiseLinkAuthenticator(co))
        w.gateway.start()
        w.companion.start()
        w.settle()
        assertEquals(listOf("RECONNECT responder"), gw.failures)
        assertEquals(1, w.gwCloseAt.size)
        val c = w.coRec.diagnostics
        assertTrue(c.contains("AUTHENTICATING -> RECONNECTING on LinkLost"), c.takeLast(5).joinToString("\n"))
        assertFalse(c.any { it.endsWith(" on Timeout") }, c.joinToString("\n"))
        assertEquals(listOf(unansweredLine("lost link", 0, 1)), unansweredLines(w.coRec))
        assertTrue(c.indexOf(unansweredLine("lost link", 0, 1)) < c.indexOf("AUTHENTICATING -> RECONNECTING on LinkLost"))
        assertEquals(1, w.companion.unansweredHandshakesSinceReady)
        assertFalse(w.companion.notRecognisedHintDue)
        assertEquals(emptyList<String>(), co.failures)
        assertEquals(emptyList<String>(), rejectionLines(w))
        assertEquals(0, w.companion.rejectedHandshakesInARow)
        assertEquals(LinkState.RECONNECTING, w.companion.state)
    }

    /** A gateway whose drop does not reach the companion (TEST_RESULTS #106): the authenticate timeout still ends it. */
    @Test
    fun withoutTheGatewaysDropTheAuthenticateTimeoutStillBounds() {
        val co = ToyNoiseKeyring(7).apply { pinned = true }
        val w = World(gwAuth = NoiseLinkAuthenticator(ToyNoiseKeyring(9)), coAuth = NoiseLinkAuthenticator(co))
        w.gatewayDisconnectIgnored = true
        w.gateway.start()
        w.companion.start()
        w.settle()
        assertEquals(1, w.gwCloseAt.size)
        assertEquals(LinkState.AUTHENTICATING, w.companion.state)
        w.advance(LinkPolicy.AUTHENTICATE_TIMEOUT_MS.toLong() - 1)
        assertEquals(LinkState.AUTHENTICATING, w.companion.state)
        assertEquals(0, w.companion.unansweredHandshakesSinceReady)
        w.advance(1)
        assertTrue(w.coRec.diagnostics.contains("AUTHENTICATING -> RECONNECTING on Timeout"), w.coRec.diagnostics.takeLast(5).joinToString("\n"))
        assertEquals(listOf(unansweredLine("authenticate timeout", 15_000, 1)), unansweredLines(w.coRec))
        assertEquals(1, w.companion.unansweredHandshakesSinceReady)
        assertEquals(emptyList<String>(), rejectionLines(w))
        assertEquals(emptyList<String>(), co.failures)
    }

    /**
     * Where the refusal work and EV-B04-BG-3 F12 meet on the central (the merge of both): the AUTHENTICATING timer's
     * firing. A refused RECONNECT whose drop does not reach the companion, with the companion's process suspended past
     * the limit: the limit still ends the handshake (bounded, not extended), it says how late it fired (F12 option E),
     * and the handshake is still an unanswered one, with the time since this side's first record (refusal step 3); the
     * late line comes first. Never a rejection, never the waits' pause rule.
     */
    @Test
    fun aLateAuthenticateTimeoutSaysHowLateAndIsStillAnUnansweredHandshake() {
        val co = ToyNoiseKeyring(7).apply { pinned = true }
        val w = World(gwAuth = NoiseLinkAuthenticator(ToyNoiseKeyring(9)), coAuth = NoiseLinkAuthenticator(co))
        w.gatewayDisconnectIgnored = true
        w.gateway.start()
        w.companion.start()
        w.settle()
        assertEquals(1, w.gwCloseAt.size)
        assertEquals(LinkState.AUTHENTICATING, w.companion.state)
        w.clock.jump(LinkPolicy.AUTHENTICATE_TIMEOUT_MS + 3_000L) // the companion's process was suspended meanwhile
        w.advance(0)
        val c = w.coRec.diagnostics
        val late = "AUTHENTICATING limit fired 3000 ms late"
        val unanswered = unansweredLine("authenticate timeout", 18_000, 1)
        assertTrue(c.contains("AUTHENTICATING -> RECONNECTING on Timeout"), c.takeLast(5).joinToString("\n"))
        assertEquals(1, c.count { it == late }, c.joinToString("\n"))
        assertEquals(listOf(unanswered), unansweredLines(w.coRec))
        assertTrue(c.indexOf(late) < c.indexOf(unanswered))
        assertTrue(c.indexOf(unanswered) < c.indexOf("AUTHENTICATING -> RECONNECTING on Timeout"))
        assertEquals(1, w.companion.unansweredHandshakesSinceReady)
        assertFalse(c.any { "this side was paused" in it }, c.joinToString("\n"))
        assertEquals(emptyList<String>(), rejectionLines(w))
        assertEquals(0, w.companion.rejectedHandshakesInARow)
        assertEquals(emptyList<String>(), co.failures)
    }

    /**
     * Where the refusal work and EV-B04-BG-3 F12 meet on the gateway (the merge of both): a central that connects
     * during the gateway's back-off starts its attempt at once (F12 option B), and a gateway that lost the companion's
     * keys meanwhile refuses that central's RECONNECT. The refusal is unchanged by the attempt: the drop in the failure's
     * driver turn, before the idle pause is logged, one drop only; then the idle pause (not the reconnect back-off, and
     * the subscribed central's going is no failed connect for the attempt). The companion sees a lost link in
     * AUTHENTICATING: an unanswered handshake, never a rejection. With the keys back, both reach READY again.
     */
    @Test
    fun aRefusedCentralThatStartsThePeripheralsAttemptIsDroppedAndTheGatewayPausesIdle() {
        val gw = ToyNoiseKeyring(7)
        val co = ToyNoiseKeyring(7).apply { pinned = true }
        val w = World(gwAuth = NoiseLinkAuthenticator(gw), coAuth = NoiseLinkAuthenticator(co))
        w.gatewayReportsLinkUp = true
        w.gateway.start()
        w.companion.start()
        w.settle()
        assertTrue(w.gateway.state == LinkState.READY && w.companion.state == LinkState.READY)
        gw.secret = 9 // the gateway no longer holds the companion's keys
        w.radioLoss()
        assertEquals(LinkState.RECONNECTING, w.gateway.state)
        val gwFrom = w.gwRec.diagnostics.size
        w.advertising = true // a connect that reaches the gateway in its back-off (no time passes)
        w.settle()
        val g = w.gwRec.diagnostics.drop(gwFrom)
        assertTrue("reconnect attempt 1: central connected during the back-off, the attempt starts now" in g, g.joinToString("\n"))
        assertTrue("RECONNECTING -> AUTHENTICATING on ReconnectSucceeded" in g, g.joinToString("\n"))
        assertEquals(listOf("RECONNECT responder"), gw.failures)
        val drops = w.gwCloseAt.filter { it >= gwFrom } // the link loss's cleanup closed the old connection before
        assertEquals(1, drops.size, "one drop: ${w.gwCloseAt}")
        val pause = w.gwRec.diagnostics.indexOfFirst { it.startsWith("waiting for a new connection in ") }
        assertTrue(pause >= gwFrom, w.gwRec.diagnostics.joinToString("\n"))
        assertTrue(drops[0] <= pause, "the drop comes before the pause is logged")
        assertEquals("waiting for a new connection in 500 ms (failure 1 in a row)", w.gwRec.diagnostics[pause])
        assertEquals(LinkState.DISCONNECTED, w.gateway.state)
        assertFalse(g.any { it.endsWith("the central disconnected before subscribing") }, g.joinToString("\n"))
        assertFalse(g.any { it.startsWith("reconnect attempt 2/") }, "no reconnect back-off after the refusal")
        val c = w.coRec.diagnostics
        assertTrue(c.contains("AUTHENTICATING -> RECONNECTING on LinkLost"), c.takeLast(5).joinToString("\n"))
        assertEquals(1, w.companion.unansweredHandshakesSinceReady)
        assertEquals(emptyList<String>(), rejectionLines(w))
        assertEquals(0, w.companion.rejectedHandshakesInARow)
        gw.secret = 7 // the keys are back: the next handshake after the pause succeeds
        w.advance(30_000)
        assertTrue(w.gateway.state == LinkState.READY && w.companion.state == LinkState.READY)
        assertEquals(0, w.companion.unansweredHandshakesSinceReady, "an authenticated READY resets the count")
    }

    /**
     * The threshold (constants.json link.unanswered_hint): at least six unanswered handshakes since the last
     * authenticated READY, the first at least two minutes ago, on the driver's clock when read. The line saying so is
     * logged once, at the first unanswered handshake at which it holds: no timer is armed for it.
     */
    @Test
    fun theHintNeedsSixUnansweredHandshakesOverTwoMinutes() {
        // Five over ten minutes: not due.
        val five = silentWorld()
        for (t in listOf(0L, 150_000L, 300_000L, 450_000L, 600_000L)) unansweredAt(five, t)
        assertEquals(5, five.companion.unansweredHandshakesSinceReady)
        assertFalse(five.companion.notRecognisedHintDue)
        five.advance(3_600_000)
        assertFalse(five.companion.notRecognisedHintDue, "time alone does not make it due")
        assertEquals(0, five.coRec.diagnostics.count { hintDueLine.matches(it) })

        // Six within 119 999 ms: due 1 ms later, when read; the line waits for the next unanswered handshake.
        val quick = silentWorld()
        for (t in listOf(0L, 20_000L, 40_000L, 60_000L, 80_000L, 119_999L)) unansweredAt(quick, t)
        assertEquals(6, quick.companion.unansweredHandshakesSinceReady)
        assertFalse(quick.companion.notRecognisedHintDue)
        quick.advance(1)
        assertTrue(quick.companion.notRecognisedHintDue)
        assertEquals(0, quick.coRec.diagnostics.count { hintDueLine.matches(it) })
        unansweredAt(quick, 150_000L)
        assertEquals(
            listOf("handshake unanswered 7 times over 150 s since the last authenticated READY: the gateway may no longer know this iPhone, or the link is disturbed; nothing changed, the search goes on"),
            quick.coRec.diagnostics.filter { hintDueLine.matches(it) },
        )
        unansweredAt(quick, 200_000L)
        assertEquals(1, quick.coRec.diagnostics.count { hintDueLine.matches(it) }, "logged once")
        assertEquals(unansweredLine("lost link", 0, 8), unansweredLines(quick.coRec).last())

        // The sixth exactly two minutes after the first: due at once, and said once.
        val six = silentWorld()
        for (t in listOf(0L, 24_000L, 48_000L, 72_000L, 96_000L, 120_000L)) unansweredAt(six, t)
        assertEquals(6, six.companion.unansweredHandshakesSinceReady)
        assertTrue(six.companion.notRecognisedHintDue)
        assertEquals(
            listOf("handshake unanswered 6 times over 120 s since the last authenticated READY: the gateway may no longer know this iPhone, or the link is disturbed; nothing changed, the search goes on"),
            six.coRec.diagnostics.filter { hintDueLine.matches(it) },
        )
        assertEquals((1..6).map { unansweredLine("lost link", 0, it) }, unansweredLines(six.coRec).filter { it.startsWith("handshake unanswered:") })
        assertEquals(emptyList<String>(), rejectionLines(six))
        assertEquals(0, six.companion.rejectedHandshakesInARow)
    }

    /**
     * Nothing but an authenticated READY resets the count (or a new driver): not a reset of the rejection back-off,
     * not a refreshed connect, a discovery timeout, exhausted reconnect attempts, a rejection, a stop or a development
     * READY (never authenticated). After that reset a new run of unanswered handshakes counts from one, and its "hint is
     * due" line is logged again: once per run since the last reset.
     */
    @Test
    fun onlyAnAuthenticatedReadyClearsTheHint() {
        val co = ToyNoiseKeyring(7).apply { pinned = true }
        val gwKeys = ToyNoiseKeyring(9)
        val gwAuth = Swappable(NoiseLinkAuthenticator(gwKeys))
        val coAuth = Swappable(NoiseLinkAuthenticator(co))
        val w = World(gwAuth = gwAuth, coAuth = coAuth)
        restartOnDisconnect(w)
        w.gateway.start()
        w.companion.start()
        w.settle()
        repeat(600) { w.advance(1_000) }
        val n = w.companion.unansweredHandshakesSinceReady
        assertTrue(n >= LinkPolicy.UNANSWERED_HINT_AFTER_IN_A_ROW && w.companion.notRecognisedHintDue, "$n")
        fun unchanged(what: String) {
            assertEquals(n, w.companion.unansweredHandshakesSinceReady, what)
            assertTrue(w.companion.notRecognisedHintDue, what)
            assertFalse(w.coRec.diagnostics.any { it.startsWith("unanswered handshakes reset") }, what)
        }

        w.reachable = false // out of range: nothing more is counted
        w.companion.resetRejectionBackoff("app in front")
        w.companion.refreshPendingConnect()
        w.settle()
        unchanged("resetRejectionBackoff, refreshPendingConnect")
        val mark = w.coRec.diagnostics.size
        repeat(600) { w.advance(1_000) }
        val later = w.coRec.diagnostics.drop(mark)
        assertTrue(later.contains("DISCOVERING -> DISCONNECTED on Timeout"), later.takeLast(10).joinToString("\n"))
        unchanged("discovery timeouts")

        w.reachable = true
        w.connectsFail = true // every connect fails: the reconnect attempts run out
        val mark2 = w.coRec.diagnostics.size
        repeat(600) { w.advance(1_000) }
        val failing = w.coRec.diagnostics.drop(mark2)
        assertTrue(failing.any { it.endsWith(" on ReconnectExhausted") }, failing.takeLast(10).joinToString("\n"))
        unchanged("failed connects, exhausted reconnect attempts")
        w.connectsFail = false

        w.reachable = false
        w.strayAdvertising = true // a stray echo responder: rejections, then a reset of the back-off
        repeat(120) { if (w.companion.rejectedHandshakesInARow == 0) w.advance(1_000) }
        assertTrue(w.companion.rejectedHandshakesInARow > 0)
        w.strayAdvertising = false
        w.companion.resetRejectionBackoff("new pairing")
        w.settle()
        assertTrue(w.coRec.diagnostics.any { it.startsWith("rejection back-off reset (new pairing) after ") })
        unchanged("a rejection and its reset")
        w.companion.stop()
        w.settle()
        w.companion.start()
        w.settle()
        unchanged("stop")

        // A development READY (never authenticated).
        gwAuth.inner = DevelopmentNoAuthentication
        coAuth.inner = DevelopmentNoAuthentication
        w.reachable = true
        repeat(600) { if (w.companion.state != LinkState.READY) w.advance(1_000) }
        assertEquals(LinkState.READY, w.companion.state)
        assertEquals(false, w.coRec.authenticated)
        unchanged("development READY")

        // An authenticated READY.
        gwAuth.inner = NoiseLinkAuthenticator(ToyNoiseKeyring(7))
        coAuth.inner = NoiseLinkAuthenticator(co)
        val ready = w.coRec.readyCount
        w.radioLoss()
        repeat(600) { if (w.coRec.readyCount == ready) w.advance(1_000) }
        assertEquals(LinkState.READY, w.companion.state)
        assertEquals(true, w.coRec.authenticated)
        assertEquals(0, w.companion.unansweredHandshakesSinceReady)
        assertFalse(w.companion.notRecognisedHintDue)
        assertEquals(listOf("unanswered handshakes reset (authenticated READY) after $n"), w.coRec.diagnostics.filter { it.startsWith("unanswered handshakes reset") })
        assertEquals(1, w.coRec.diagnostics.count { hintDueLine.matches(it) }, "the first run's due line")

        // The gateway on other keys again: a second run counts from one and logs its own due line.
        gwAuth.inner = NoiseLinkAuthenticator(ToyNoiseKeyring(9))
        val second = w.coRec.diagnostics.size
        w.radioLoss()
        repeat(600) { w.advance(1_000) }
        val m = w.companion.unansweredHandshakesSinceReady
        assertTrue(m >= LinkPolicy.UNANSWERED_HINT_AFTER_IN_A_ROW && w.companion.notRecognisedHintDue, "$m")
        assertTrue(
            w.coRec.diagnostics.drop(second).any { it.startsWith("handshake unanswered: ") && it.endsWith(": 1 since the last authenticated READY (transient; nothing changed)") },
            "${unansweredLines(w.coRec).drop(n).take(2)}",
        )
        assertEquals(2, w.coRec.diagnostics.count { hintDueLine.matches(it) }, "once per run: ${w.coRec.diagnostics.filter { hintDueLine.matches(it) }}")
        assertEquals(1, w.coRec.diagnostics.drop(second).count { hintDueLine.matches(it) })
    }

    /**
     * Any whole record from the peer means answered: a peer that answers message 1 and is then rejected (the LT1 echo
     * test: a rejection, never unanswered), and a handshake that got an answer and then timed out or lost its link.
     */
    @Test
    fun aRecordFromThePeerMeansAnswered() {
        val echo = echoWorld()
        echo.companion.start()
        echo.settle()
        repeat(300) { echo.advance(1_000) }
        assertTrue(echo.companion.rejectedHandshakesInARow >= 2)
        assertEquals(0, echo.companion.unansweredHandshakesSinceReady)
        assertEquals(emptyList<String>(), unansweredLines(echo.coRec))

        for (lost in listOf(false, true)) {
            val auth = OneRecordThenWait()
            val w = World(coAuth = auth)
            w.echoGateway = true
            w.advertising = true
            w.companion.start()
            w.settle()
            assertEquals(LinkState.AUTHENTICATING, w.companion.state)
            assertEquals(1, auth.received, "the peer answered")
            if (lost) w.radioLoss() else w.advance(LinkPolicy.AUTHENTICATE_TIMEOUT_MS.toLong())
            w.settle()
            val event = if (lost) "LinkLost" else "Timeout"
            assertTrue(w.coRec.diagnostics.contains("AUTHENTICATING -> RECONNECTING on $event"), w.coRec.diagnostics.takeLast(5).joinToString("\n"))
            assertEquals(0, w.companion.unansweredHandshakesSinceReady, event)
            assertEquals(emptyList<String>(), unansweredLines(w.coRec))
        }

        // The same handshake against a gateway that never answers: unanswered.
        for (lost in listOf(false, true)) {
            val w = World(coAuth = OneRecordThenWait())
            w.silentGateway = true
            w.advertising = true
            w.companion.start()
            w.settle()
            if (lost) w.radioLoss() else w.advance(LinkPolicy.AUTHENTICATE_TIMEOUT_MS.toLong())
            w.settle()
            assertEquals(1, w.companion.unansweredHandshakesSinceReady)
        }
    }

    /** Bytes from the peer that are no LF1 record end the link (LF1 error): the peer sent something, so not unanswered. */
    @Test
    fun anLf1ErrorFromThePeerIsNotUnanswered() {
        val w = silentWorld()
        w.answerConnect()
        w.settle()
        assertEquals(LinkState.AUTHENTICATING, w.companion.state)
        w.gwEnd!!.send(byteArrayOf(0x10)) // a truncated header
        w.settle()
        assertTrue(w.coRec.diagnostics.any { it.startsWith("LF1 error ") && it.endsWith(": link dropped") }, w.coRec.diagnostics.takeLast(5).joinToString("\n"))
        assertTrue(w.coRec.diagnostics.contains("AUTHENTICATING -> RECONNECTING on LinkLost"))
        assertEquals(0, w.companion.unansweredHandshakesSinceReady)
        assertEquals(emptyList<String>(), unansweredLines(w.coRec))
    }

    /** This side ending the session (closeSession) in AUTHENTICATING is not an unanswered handshake. */
    @Test
    fun aLocalCloseIsNotUnanswered() {
        val w = silentWorld()
        w.answerConnect()
        w.settle()
        assertEquals(LinkState.AUTHENTICATING, w.companion.state)
        w.companion.closeSession()
        w.settle()
        assertTrue(w.coRec.diagnostics.contains("session closed by this side"))
        assertTrue(w.coRec.diagnostics.contains("AUTHENTICATING -> RECONNECTING on LinkLost"))
        assertEquals(0, w.companion.unansweredHandshakesSinceReady)
        assertEquals(emptyList<String>(), unansweredLines(w.coRec))
    }

    /**
     * Before this side's first handshake record was handed to the transport nothing is counted: a failed connect, a
     * GATT setup that timed out, a handshake that sends nothing first, a first record whose send throws, and a
     * failure of this side (no keys).
     */
    @Test
    fun aLossBeforeTheFirstHandshakeRecordIsNotCounted() {
        fun pinned() = ToyNoiseKeyring(7).apply { pinned = true }
        // A failed connect.
        val failed = World(coAuth = NoiseLinkAuthenticator(pinned()))
        failed.silentGateway = true
        failed.advertising = true
        failed.connectsFail = true
        restartOnDisconnect(failed)
        failed.companion.start()
        repeat(120) { failed.advance(1_000) }
        assertTrue(failed.connects >= 2)
        assertEquals(0, failed.companion.unansweredHandshakesSinceReady)

        // Link up, then service discovery and subscribing time out.
        val gatt = silentWorld()
        gatt.linkUpNow()
        gatt.advance(LinkPolicy.GATT_SETUP_TIMEOUT_MS.toLong()) // the GATT setup limit from link up (EV-B04-BG-3 F12)
        assertTrue(gatt.coRec.diagnostics.any { it.startsWith("CONNECTING -> ") && it.endsWith(" on Timeout") }, gatt.coRec.diagnostics.takeLast(5).joinToString("\n"))
        assertEquals(0, gatt.companion.unansweredHandshakesSinceReady)

        // A handshake that waits for the peer: the authenticate timeout, then a lost link, in AUTHENTICATING.
        for (lost in listOf(false, true)) {
            val w = World(coAuth = WaitsForThePeer)
            w.silentGateway = true
            w.advertising = true
            w.companion.start()
            w.settle()
            assertEquals(LinkState.AUTHENTICATING, w.companion.state)
            if (lost) w.radioLoss() else w.advance(LinkPolicy.AUTHENTICATE_TIMEOUT_MS.toLong())
            w.settle()
            assertEquals(LinkState.RECONNECTING, w.companion.state)
            assertEquals(0, w.companion.unansweredHandshakesSinceReady, "lost: $lost")
        }

        // A first record whose send throws (an empty record), the exception kept from the handshake: it waits, times out.
        val swallowed = World(
            coAuth = FirstRecordRewritten(NoiseLinkAuthenticator(pinned())) { c, _ -> c to ByteArray(0) }.let { inner ->
                object : LinkAuthenticator {
                    override fun start(localRole: PeerRole, send: (LinkFraming.Channel, ByteArray) -> Unit, done: (HandshakeResult) -> Unit) =
                        inner.start(localRole, { c, r -> runCatching { send(c, r) } }, done)
                }
            },
        )
        swallowed.silentGateway = true
        swallowed.advertising = true
        swallowed.companion.start()
        swallowed.settle()
        assertEquals(LinkState.AUTHENTICATING, swallowed.companion.state)
        assertEquals(0, swallowed.coEnd!!.sentUnits.size, "nothing reached the transport")
        swallowed.advance(LinkPolicy.AUTHENTICATE_TIMEOUT_MS.toLong())
        assertTrue(swallowed.coRec.diagnostics.contains("AUTHENTICATING -> RECONNECTING on Timeout"))
        assertEquals(0, swallowed.companion.unansweredHandshakesSinceReady)

        // The same send failure reaching the handshake: a failure of this side, before the peer sent anything.
        val thrown = World(coAuth = FirstRecordRewritten(NoiseLinkAuthenticator(pinned())) { c, _ -> c to ByteArray(0) })
        thrown.silentGateway = true
        thrown.advertising = true
        thrown.companion.start()
        thrown.settle()
        assertEquals(listOf(localFailureLine(1, 2_000)), rejectionLines(thrown))
        assertEquals(0, thrown.companion.unansweredHandshakesSinceReady)

        // No keys: this side fails before it sends anything.
        val keys = FlakyKeyring(pinned()).apply { failNext = 1 }
        val noKeys = World(coAuth = NoiseLinkAuthenticator(keys))
        noKeys.silentGateway = true
        noKeys.advertising = true
        noKeys.companion.start()
        noKeys.settle()
        assertEquals(1, keys.faults)
        assertEquals(listOf(localFailureLine(1, 2_000)), rejectionLines(noKeys))
        assertEquals(0, noKeys.companion.unansweredHandshakesSinceReady)
        assertEquals(emptyList<String>(), unansweredLines(noKeys.coRec))
    }

    /**
     * A pairing (PAIRING, no pin) whose message 1 the gateway refuses (another attempt's payload) is counted alike, and
     * changes nothing: every handshake stays a PAIRING, nothing is pinned, nothing erased, no rejection.
     */
    @Test
    fun anUnansweredPairingIsCountedButChangesNothing() {
        val (w, gw, co) = noiseWorld()
        gw.binding = PairingBootstrap.binding(1, 0, byteArrayOf(1, 2, 3, 4, 5, 6, 7, 8))
        co.binding = PairingBootstrap.binding(1, 0, byteArrayOf(1, 2, 3, 4, 5, 6, 7, 9))
        restartOnDisconnect(w)
        w.gateway.start()
        w.companion.start()
        repeat(600) { w.advance(1_000) }
        assertTrue(gw.failures.isNotEmpty() && gw.failures.all { it == "PAIRING responder" }, "${gw.failures}")
        assertEquals(gw.failures.size, w.companion.unansweredHandshakesSinceReady)
        assertTrue(w.companion.unansweredHandshakesSinceReady >= 1)
        assertTrue(co.modes.isNotEmpty() && co.modes.all { it == NoiseMode.PAIRING }, "${co.modes}")
        assertFalse(co.pinned || gw.pinned)
        assertEquals(0, w.coErased)
        assertEquals(emptyList<String>(), rejectionLines(w))
        assertEquals(0, w.companion.rejectedHandshakesInARow)
        assertEquals(0, w.coRec.readyCount + w.gwRec.readyCount)
    }

    /** The gateway (peripheral) never counts: not as the refusing side, and not when its own record goes unanswered. */
    @Test
    fun theGatewayNeverCountsUnanswered() {
        val w = World(gwAuth = NoiseLinkAuthenticator(ToyNoiseKeyring(9)), coAuth = NoiseLinkAuthenticator(ToyNoiseKeyring(7).apply { pinned = true }))
        restartOnDisconnect(w)
        w.gateway.start()
        w.companion.start()
        repeat(300) { w.advance(1_000) }
        assertTrue(w.companion.unansweredHandshakesSinceReady >= 2)
        assertEquals(0, w.gateway.unansweredHandshakesSinceReady)
        assertFalse(w.gateway.notRecognisedHintDue)
        assertEquals(emptyList<String>(), unansweredLines(w.gwRec))

        for (lost in listOf(false, true)) {
            val v = World(gwAuth = OneRecordThenWait(), coAuth = WaitsForThePeer)
            v.gateway.start()
            v.companion.start()
            v.settle()
            assertEquals(LinkState.AUTHENTICATING, v.gateway.state)
            assertEquals(1, v.gwEnds.single().sentUnits.size, "the gateway sent its record")
            if (lost) v.radioLoss() else v.advance(LinkPolicy.AUTHENTICATE_TIMEOUT_MS.toLong())
            v.settle()
            val event = if (lost) "LinkLost" else "Timeout"
            assertTrue(v.gwRec.diagnostics.contains("AUTHENTICATING -> RECONNECTING on $event"), v.gwRec.diagnostics.takeLast(5).joinToString("\n"))
            assertEquals(0, v.gateway.unansweredHandshakesSinceReady, event)
            assertEquals(emptyList<String>(), unansweredLines(v.gwRec))
            assertEquals(0, v.companion.unansweredHandshakesSinceReady, "the companion sent nothing")
        }
    }
}
