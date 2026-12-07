package com.example.simcompanion.protocol

import com.example.simcompanion.protocol.v1.Channel
import com.example.simcompanion.protocol.v1.Direction
import com.example.simcompanion.protocol.v1.Envelope
import com.example.simcompanion.protocol.v1.L2capBind
import com.example.simcompanion.protocol.v1.L2capPurpose
import com.example.simcompanion.protocol.v1.Ping
import com.example.simcompanion.protocol.v1.SyncDataset
import com.example.simcompanion.protocol.v1.SyncRequest
import com.google.protobuf.ByteString
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

/**
 * The channel managers of both sides against each other over in-memory fakes: a manual clock, one serialized context,
 * LS1 byte pipes with real StreamFraming / StreamDeframer, a listener port that accepts once, and a control link that
 * carries the l2cap_* bodies. The toy engine is not cryptography (the real KK runs in :securesession). Every failure
 * path of ADR-0008 sections 2-6 has a case here; L2capChannelsTests.swift mirrors the same cases by name.
 */
class L2capChannelsTest {
    // ---- fakes ----------------------------------------------------------------------------------------------------

    /** One serialized context (the link thread) and a manual monotonic clock. */
    class World : LinkClock {
        var now = 1_000L
        private val queue = ArrayDeque<() -> Unit>()
        private val timers = mutableListOf<Triple<Long, Int, () -> Unit>>()
        private var seq = 0

        override fun nowMs() = now

        override fun schedule(delayMs: Long, task: () -> Unit): LinkTimer {
            val t = Triple(now + delayMs, seq++, task)
            timers += t
            return LinkTimer { timers.remove(t) }
        }

        fun post(task: () -> Unit) {
            queue += task
        }

        fun drain() {
            var n = 0
            while (queue.isNotEmpty()) {
                queue.removeFirst()()
                check(++n < 100_000) { "runaway" }
            }
        }

        fun advance(ms: Long) {
            val end = now + ms
            while (true) {
                drain()
                val next = timers.filter { it.first <= end }.minWithOrNull(compareBy({ it.first }, { it.second })) ?: break
                timers.remove(next)
                now = next.first
                next.third()
            }
            now = end
            drain()
        }
    }

    /** One end of an LS1 byte pipe: frames are encoded here and decoded by the peer end's deframer. */
    class PipeEnd(private val world: World, val name: String) : ChannelStream {
        lateinit var peer: PipeEnd
        private val deframer = StreamDeframer()
        private var onRecord: ((ByteArray) -> Unit)? = null
        private var onClosed: ((String?) -> Unit)? = null
        private val early = ArrayDeque<ByteArray>()
        var closed = false
            private set
        var held = false // a paused link: bytes wait until released
        private val heldBytes = ArrayDeque<ByteArray>()
        var framesSent = 0
            private set
        /** What the stream reports as frames not yet written (FRAMING.md 7.7), set by a test. */
        var pending = 0
        override val pendingSends: Int get() = pending

        override fun start(onRecord: (ByteArray) -> Unit, onClosed: (String?) -> Unit) {
            this.onRecord = onRecord
            this.onClosed = onClosed
            while (early.isNotEmpty()) receiveBytes(early.removeFirst())
        }

        override fun handshakeFinished() = deframer.handshakeFinished()

        override fun send(record: ByteArray): Boolean {
            if (closed) return false
            val frame = try {
                StreamFraming.encode(record, deframer.limit)
            } catch (e: StreamFramingException) {
                return false
            }
            framesSent++
            sendBytes(frame)
            return true
        }

        /** Raw bytes onto the wire (tests of the peer's LS1 decoder). */
        fun sendBytes(bytes: ByteArray) {
            if (closed) return
            if (held) heldBytes += bytes else world.post { peer.receiveBytes(bytes) }
        }

        fun release() {
            held = false
            while (heldBytes.isNotEmpty()) sendBytes(heldBytes.removeFirst())
        }

        /** The stream ends from this side (the peer sees the end of its input). */
        fun endStream() {
            if (closed) return
            closed = true
            world.post { peer.remoteEnded() }
        }

        override fun close() {
            if (closed) return
            closed = true
            world.post { peer.remoteEnded() }
        }

        fun receiveBytes(bytes: ByteArray) {
            if (closed) return
            if (onRecord == null) {
                early += bytes
                return
            }
            val e = deframer.feed(bytes) { r -> if (!closed) onRecord?.invoke(r) }
            if (e != null && !closed) {
                closed = true
                world.post { peer.remoteEnded() }
                onClosed?.invoke("LS1 $e")
            }
        }

        fun remoteEnded() {
            if (closed) return
            closed = true
            val e = deframer.end()
            onClosed?.invoke(e?.let { "LS1 $it" })
        }
    }

    class FakeServer(private val world: World, private val port: FakePorts, override val psm: Int) : L2capServer {
        var open = true
        var accepting: Pair<(ChannelStream) -> Unit, (String) -> Unit>? = null
        private var timer: LinkTimer? = null

        override fun acceptOne(timeoutMs: Long, onAccepted: (ChannelStream) -> Unit, onFailed: (String) -> Unit) {
            accepting = onAccepted to onFailed
            timer = world.schedule(timeoutMs) {
                if (open) {
                    close()
                    world.post { onFailed("accept timed out") }
                }
            }
        }

        override fun close() {
            open = false
            accepting = null
            timer?.cancel()
            port.servers.remove(psm)
        }

        /** One connection arrives: the server socket closes after it (one accept only). */
        fun connectFrom(companionEnd: PipeEnd, gatewayEnd: PipeEnd) {
            val (ok, _) = accepting ?: return
            close()
            world.post { ok(gatewayEnd) }
        }
    }

    /** The gateway's listener port and the companion's connect port, sharing the radio. */
    class FakePorts(private val world: World) : L2capServerPort, L2capConnectPort {
        val servers = LinkedHashMap<Int, FakeServer>()
        var nextPsm = 0x80
        var listenFails = false
        var holdConnects = false
        var holdNewPipes = false
        val pipes = mutableListOf<Pair<PipeEnd, PipeEnd>>() // companion end, gateway end
        val pending = mutableListOf<() -> Unit>()
        var listens = 0

        override fun listen(): L2capServerPort.Listen {
            if (listenFails) return L2capServerPort.Listen.Failed("no adapter")
            listens++
            val s = FakeServer(world, this, nextPsm++)
            servers[s.psm] = s
            return L2capServerPort.Listen.Listening(s)
        }

        override fun connect(psm: Int, done: (ChannelStream?, String?) -> Unit): ConnectAttempt {
            var cancelled = false
            val go = {
                val s = servers[psm]
                if (s == null || s.accepting == null) {
                    if (!cancelled) world.post { done(null, "no listener on psm $psm") }
                } else {
                    val c = PipeEnd(world, "companion")
                    val g = PipeEnd(world, "gateway")
                    c.peer = g
                    g.peer = c
                    c.held = holdNewPipes
                    g.held = holdNewPipes
                    pipes += c to g
                    s.connectFrom(c, g)
                    world.post { if (cancelled) c.close() else done(c, null) }
                }
            }
            if (holdConnects) pending += go else world.post(go)
            return ConnectAttempt { cancelled = true }
        }

        val openServers: Int get() = servers.values.count { it.open }
    }

    /** The GATT control link: l2cap_* bodies posted to the other side; every body sent is kept. */
    class Control(private val world: World, val name: String) : ControlSender {
        lateinit var deliver: (Envelope) -> Unit
        var ready = true
        val sent = mutableListOf<Envelope>()

        override fun send(fill: (Envelope.Builder) -> Unit): Boolean {
            if (!ready) return false
            val e = Envelope.newBuilder().also(fill).build()
            sent += e
            world.post { deliver(e) }
            return true
        }

        fun releases(): List<String> = sent.filter { it.bodyCase == Envelope.BodyCase.L2CAP_RELEASE }
            .map { it.l2CapRelease.reason.name.removePrefix("L2CAP_RELEASE_REASON_") }
    }

    /** Counts private-key reads: one per channel handshake (D19 item 4). */
    class CountingKeyring(var secret: Int = 7, var unreadable: Boolean = false) : ChannelKeyring {
        var reads = 0
        override fun newChannelHandshake(initiator: Boolean, prologue: ByteArray): NoiseHandshakeEngine? {
            reads++
            if (unreadable) return null
            return ToyEngine(2, initiator, secret, null, prologue) {}
        }
    }

    class Recorder(val name: String) : ChannelHandler {
        val records = mutableListOf<ByteArray>()
        val ends = mutableListOf<ChannelEnd>()
        var bound = 0
        var channel: L2capChannel? = null
        var echo = false

        override fun onBound(channel: L2capChannel) {
            bound++
            this.channel = channel
        }

        override fun onRecord(channel: L2capChannel, record: ByteArray) {
            records += record
            if (echo) channel.send(record)
        }

        override fun onClosed(channel: L2capChannel, end: ChannelEnd) {
            ends += end
        }

        val end: ChannelEnd? get() = ends.singleOrNull()
    }

    class Pair2(
        val world: World,
        val ports: FakePorts,
        val gControl: Control,
        val cControl: Control,
        val gKeys: CountingKeyring,
        val cKeys: CountingKeyring,
        val gateway: L2capGatewayChannels,
        val companion: L2capCompanionChannels,
        val log: MutableList<String>,
    )

    private val sid = ByteArray(16) { (0x20 + it).toByte() }
    private var rnd = 0

    private fun random(n: Int) = ByteArray(n) { (rnd++ and 0xff).toByte() }

    private fun pair(
        minor: Int = 1,
        companionSid: ByteArray = sid,
        gatewayKeyring: ChannelKeyring? = null,
        companionKeyring: ChannelKeyring? = null,
    ): Pair2 {
        val w = World()
        val ports = FakePorts(w)
        val gc = Control(w, "gateway")
        val cc = Control(w, "companion")
        val gk = CountingKeyring()
        val ck = CountingKeyring()
        val log = mutableListOf<String>()
        val g = L2capGatewayChannels(w, ::random, gatewayKeyring ?: gk, ports, gc) { log += "G $it" }
        val c = L2capCompanionChannels(w, ::random, companionKeyring ?: ck, ports, cc) { log += "C $it" }
        gc.deliver = { c.onEnvelope(it) }
        cc.deliver = { g.onEnvelope(it) }
        g.startSession(sid, minor)
        c.startSession(companionSid, minor)
        return Pair2(w, ports, gc, cc, gk, ck, g, c, log)
    }

    private fun Pair2.openBulk(gh: Recorder, ch: Recorder?, validMs: Int = 10_000): L2capChannel {
        if (ch != null) companion.setAcceptor(ChannelPurpose.BULK) { ch }
        val r = gateway.open(ChannelPurpose.BULK, validMs, gh)
        assertTrue(r is L2capGatewayChannels.OpenResult.Offered, "$r")
        world.drain()
        return (r as L2capGatewayChannels.OpenResult.Offered).channel
    }

    private fun Pair2.openMedia(gh: Recorder, ch: Recorder?, validMs: Int = 10_000): L2capChannel {
        if (ch != null) companion.setAcceptor(ChannelPurpose.MEDIA) { ch }
        val r = gateway.open(ChannelPurpose.MEDIA, validMs, gh)
        assertTrue(r is L2capGatewayChannels.OpenResult.Offered, "$r")
        world.drain()
        return (r as L2capGatewayChannels.OpenResult.Offered).channel
    }

    private fun reason(e: ChannelEnd?) = e?.reasonName

    // ---- happy path -----------------------------------------------------------------------------------------------

    @Test
    fun offerBindTransferAndReleaseByTheGateway() {
        val p = pair()
        val gh = Recorder("g")
        val ch = Recorder("c")
        val gch = p.openBulk(gh, ch)
        assertTrue(gch.bound)
        assertEquals(1, gh.bound)
        assertEquals(1, ch.bound)
        assertEquals(0, p.ports.openServers, "the listener closed after its one accept")
        assertTrue(p.gateway.inUse())
        assertTrue(p.companion.inUse())
        // Records both ways, up to the full record limit after the handshake.
        val small = byteArrayOf(1, 2, 3)
        val big = ByteArray(60_000) { (it % 251).toByte() }
        assertTrue(ch.channel!!.send(small))
        assertTrue(gch.send(big))
        p.world.drain()
        assertTrue(gh.records.single().contentEquals(small))
        assertTrue(ch.records.single().contentEquals(big))
        // Release from the gateway: l2cap_release{NOT_NEEDED} on control, both sides closed, nothing in use.
        gch.release()
        p.world.drain()
        assertEquals("NOT_NEEDED", reason(gh.end))
        assertFalse(gh.end!!.byPeer)
        assertEquals("NOT_NEEDED", reason(ch.end))
        assertTrue(ch.end!!.byPeer)
        assertEquals(listOf("NOT_NEEDED"), p.gControl.releases())
        assertFalse(p.gateway.inUse())
        assertFalse(p.companion.inUse())
        assertEquals(0, p.gateway.liveChannels)
        assertEquals(0, p.companion.liveChannels)
        assertEquals(1, p.gKeys.reads, "the gateway's private key is read once for the channel handshake")
        assertEquals(1, p.cKeys.reads)
        assertFalse(gch.send(small), "a released channel sends nothing")
    }

    @Test
    fun releaseByTheCompanionClosesTheGatewaySide() {
        val p = pair()
        val gh = Recorder("g")
        val ch = Recorder("c")
        p.openBulk(gh, ch)
        ch.channel!!.release()
        p.world.drain()
        assertEquals("NOT_NEEDED", reason(gh.end))
        assertTrue(gh.end!!.byPeer)
        assertEquals("NOT_NEEDED", reason(ch.end))
        assertEquals(listOf("NOT_NEEDED"), p.cControl.releases())
        assertTrue(p.gControl.releases().isEmpty(), "the gateway does not answer a release with another")
        assertFalse(p.gateway.inUse())
    }

    @Test
    fun theCompanionEchoesRecordsInOrder() {
        val p = pair()
        val gh = Recorder("g")
        val ch = Recorder("c").also { it.echo = true }
        val gch = p.openBulk(gh, ch)
        val sizes = listOf(1, 255, 256, 257, 4096, 65_000)
        for (s in sizes) assertTrue(gch.send(ByteArray(s) { (s + it).toByte() }))
        p.world.drain()
        assertEquals(sizes, gh.records.map { it.size })
    }

    @Test
    fun eachChannelHandshakeReadsThePrivateKeyOnce() {
        val p = pair()
        for (i in 1..3) {
            val gh = Recorder("g$i")
            val ch = Recorder("c$i")
            val gch = p.openBulk(gh, ch)
            assertTrue(gch.bound)
            gch.release()
            p.world.drain()
        }
        assertEquals(3, p.gKeys.reads)
        assertEquals(3, p.cKeys.reads)
    }

    @Test
    fun theControlKeyringsRunTheChannelAsKkAndAFailureCountsNothing() {
        val gk = ToyNoiseKeyring(7).also { it.pinned = true }
        val ck = ToyNoiseKeyring(7).also { it.pinned = true }
        val p = pair(gatewayKeyring = ControlChannelKeyring(gk), companionKeyring = ControlChannelKeyring(ck))
        val first = p.openBulk(Recorder("g"), Recorder("c"))
        assertTrue(first.bound)
        val stale = first.offerId
        first.release()
        p.world.drain()
        p.companion.useOfferIdOnceForTest(stale)
        val gh = Recorder("g2")
        p.openBulk(gh, Recorder("c2"))
        assertEquals("OPEN_FAILED", reason(gh.end))
        assertEquals(listOf(NoiseMode.RECONNECT, NoiseMode.RECONNECT), gk.modes, "a channel handshake is the keyring's KK")
        assertEquals(listOf(NoiseMode.RECONNECT, NoiseMode.RECONNECT), ck.modes)
        assertTrue(gk.failures.isEmpty() && ck.failures.isEmpty(), "a failed channel is not reported to the pairing keyring")
        assertTrue(gk.confirmations.isEmpty() && gk.pinned && ck.pinned)
        val expected = (ChannelPrologue.build(sid, stale, 1) as ChannelPrologueResult.Built).prologue
        assertTrue(ck.prologues.last().contentEquals(expected))
    }

    // ---- refusals and failures (ADR-0008 sections 2-6) -------------------------------------------------------------

    @Test
    fun aStaleOfferIsRefusedAtMessageOneAndControlIsUnaffected() {
        val p = pair()
        val first = p.openBulk(Recorder("g1"), Recorder("c1"))
        val staleId = first.offerId
        first.release()
        p.world.drain()
        p.companion.useOfferIdOnceForTest(staleId)
        val gh = Recorder("g2")
        val ch = Recorder("c2")
        p.openBulk(gh, ch)
        assertEquals(0, gh.bound)
        assertEquals(0, ch.bound)
        assertEquals("OPEN_FAILED", reason(gh.end))
        assertTrue(gh.end!!.detail.contains("channel handshake failed"), gh.end!!.detail)
        assertNotNull(ch.end, "the companion's channel ends too")
        assertFalse(p.gateway.inUse())
        assertFalse(p.companion.inUse())
        assertEquals(0, p.ports.openServers)
        // Control is untouched: only l2cap_* bodies were ever sent, and the managers stay usable.
        assertTrue((p.gControl.sent + p.cControl.sent).all { it.bodyCase.name.startsWith("L2CAP_") })
        val gh3 = Recorder("g3")
        assertTrue(p.openBulk(gh3, Recorder("c3")).bound)
    }

    @Test
    fun aChannelOfAnotherControlSessionFailsAtMessageOne() {
        val p = pair(companionSid = ByteArray(16) { 0x55 })
        val gh = Recorder("g")
        val ch = Recorder("c")
        p.openBulk(gh, ch)
        assertEquals(0, gh.bound)
        assertEquals("OPEN_FAILED", reason(gh.end))
        assertTrue(gh.end!!.detail.contains("channel handshake failed"))
        assertNotNull(ch.end)
    }

    @Test
    fun anotherKeyFailsTheHandshake() {
        val p = pair()
        p.cKeys.secret = 9
        val gh = Recorder("g")
        p.openBulk(gh, Recorder("c"))
        assertEquals("OPEN_FAILED", reason(gh.end))
        assertEquals(0, gh.bound)
    }

    @Test
    fun anUnreadablePrivateKeyRefusesTheChannelOnly() {
        val p = pair()
        p.gKeys.unreadable = true
        val gh = Recorder("g")
        val ch = Recorder("c")
        p.openBulk(gh, ch)
        assertEquals("OPEN_FAILED", reason(gh.end))
        assertTrue(gh.end!!.detail.contains("no keys for CHANNEL"), gh.end!!.detail)
        assertNotNull(ch.end)
        assertTrue(p.gateway.active)
    }

    @Test
    fun anOfferThatExpiresBeforeTheChannelOpensClosesItsListener() {
        val p = pair()
        p.ports.holdConnects = true
        val gh = Recorder("g")
        val ch = Recorder("c")
        p.openBulk(gh, ch, validMs = 3_000)
        assertEquals(1, p.ports.openServers)
        p.world.advance(2_999)
        assertNull(gh.end)
        assertEquals(1, p.ports.openServers, "the listener lives while the offer lives")
        p.world.advance(1)
        assertEquals("EXPIRED", reason(gh.end))
        assertEquals(0, p.ports.openServers, "no PSM stays open without an offer")
        assertTrue(p.gControl.releases().contains("EXPIRED"))
        assertEquals("EXPIRED", reason(ch.end), "the companion expires the offer by its own clock")
        // A connect that comes later finds no listener.
        p.ports.pending.forEach { it() }
        p.world.drain()
        assertEquals(1, ch.ends.size)
    }

    @Test
    fun anOfferThatExpiresDuringTheHandshakeEndsTheChannel() {
        val p = pair()
        p.ports.holdNewPipes = true
        val gh = Recorder("g")
        val ch = Recorder("c")
        p.openBulk(gh, ch, validMs = 2_000)
        assertEquals(0, p.ports.openServers)
        p.world.advance(2_000)
        assertEquals("EXPIRED", reason(gh.end))
        assertFalse(gh.end!!.byPeer, "the gateway expires the offer by its own clock, not only on the companion's release")
        assertTrue(p.gControl.releases().contains("EXPIRED"))
        assertEquals("EXPIRED", reason(ch.end))
        assertEquals(0, gh.bound)
        // Bytes that arrive afterwards bind nothing.
        p.ports.pipes.forEach { (c, g) -> c.release(); g.release() }
        p.world.drain()
        assertEquals(0, gh.bound)
        assertFalse(p.gateway.inUse())
    }

    @Test
    fun aUsedOfferCannotBeUsedAgain() {
        val p = pair()
        val gh = Recorder("g")
        val ch = Recorder("c")
        val gch = p.openBulk(gh, ch)
        assertTrue(gch.bound)
        val offer = p.gControl.sent.first { it.bodyCase == Envelope.BodyCase.L2CAP_OFFER }
        // The same offer delivered again: the companion's check refuses the duplicate, nothing connects.
        val listensBefore = p.ports.pipes.size
        p.companion.onEnvelope(offer)
        p.world.drain()
        assertEquals(listensBefore, p.ports.pipes.size)
        assertTrue(p.log.any { it.contains("offer rejected: DUPLICATE_OFFER") })
        // A second connection to the offer's PSM finds no listener (one accept per offer).
        var result: String? = null
        p.ports.connect(offer.l2CapOffer.psm) { s, why -> result = if (s == null) why else "stream" }
        p.world.drain()
        assertTrue(result!!.startsWith("no listener"), result)
        assertTrue(gch.bound)
    }

    @Test
    fun aSecondOfferForABusyPurposeIsRefused() {
        val p = pair()
        p.openBulk(Recorder("g"), Recorder("c"))
        val r = p.gateway.open(ChannelPurpose.BULK, 5_000, Recorder("g2"))
        assertEquals(L2capGatewayChannels.OpenResult.Failed("offer refused: PURPOSE_BUSY"), r)
        assertEquals(0, p.ports.openServers, "the refused offer's listener closed at once")
        val m = p.gateway.open(ChannelPurpose.MEDIA, 5_000, Recorder("g3"))
        assertTrue(m is L2capGatewayChannels.OpenResult.Offered, "another purpose is free")
    }

    @Test
    fun aBindForAnotherPurposeIsRefused() {
        rawBindCase(bindPurpose = L2capPurpose.L2CAP_PURPOSE_MEDIA, expect = "BIND_REFUSED", detail = "PURPOSE_MISMATCH")
    }

    @Test
    fun aBindNamingAnotherOfferIsRefused() {
        rawBindCase(bindOfferId = ByteArray(16) { 0x77 }, expect = "BIND_REFUSED", detail = "OFFER_MISMATCH")
    }

    @Test
    fun aFirstRecordThatIsNotABindIsRefused() {
        rawBindCase(
            body = { it.setSyncRequest(SyncRequest.newBuilder().setDataset(SyncDataset.SYNC_DATASET_SMS).setPageSize(10)) },
            expect = "BIND_REFUSED",
            detail = "not l2cap_bind",
        )
    }

    @Test
    fun aFirstRecordWithABodyNotAllowedOnTheChannelIsRefused() {
        rawBindCase(body = { it.setPing(Ping.newBuilder().setNonce(ByteString.copyFrom(ByteArray(8)))) }, expect = "BIND_REFUSED", detail = "BODY_NOT_ALLOWED")
    }

    @Test
    fun aFirstRecordOfAnotherSessionIdIsRefused() {
        rawBindCase(envelopeSid = ByteArray(16) { 9 }, expect = "BIND_REFUSED", detail = "SESSION_MISMATCH")
    }

    @Test
    fun aFirstRecordOnTheWrongLf1ChannelIsRefused() {
        rawBindCase(channel = Channel.CHANNEL_MEDIA, expect = "BIND_REFUSED", detail = "BAD_CHANNEL")
    }

    @Test
    fun aFirstRecordThatFailsAuthenticationIsRefused() {
        rawBindCase(raw = byteArrayOf(0x55, 1, 2, 3), expect = "BIND_REFUSED", detail = "failed authentication")
    }

    @Test
    fun aBindAfterExpiryIsRefused() {
        rawBindCase(delayMs = 5_000, validMs = 4_000, expect = "EXPIRED", detail = "bind refused: EXPIRED")
    }

    @Test
    fun anLs1HeaderAboveTheHandshakeLimitEndsTheChannelOnly() {
        val p = pair()
        val gh = Recorder("g")
        val raw = rawConnect(p, gh, handshake = false)
        raw.sendBytes(byteArrayOf(0, 0, 1, 1)) // 257 > 256 before the channel handshake
        p.world.drain()
        assertEquals("OPEN_FAILED", reason(gh.end))
        assertTrue(gh.end!!.detail.contains("LS1 TOO_LONG"), gh.end!!.detail)
        assertTrue(p.gateway.active)
        assertEquals(listOf("OPEN_FAILED"), p.gControl.releases())
    }

    @Test
    fun anLs1HeaderAboveTheRecordLimitEndsABoundChannel() {
        val p = pair()
        val gh = Recorder("g")
        val ch = Recorder("c")
        p.openBulk(gh, ch)
        val (cEnd, _) = p.ports.pipes.single()
        val n = ProtocolLimits.MAX_RECORD_BYTES + 1
        cEnd.sendBytes(byteArrayOf((n ushr 24).toByte(), (n ushr 16).toByte(), (n ushr 8).toByte(), n.toByte()))
        p.world.drain()
        assertEquals("OPEN_FAILED", reason(gh.end))
        assertTrue(gh.end!!.detail.contains("LS1 TOO_LONG"))
        assertNotNull(ch.end)
        assertFalse(p.gateway.inUse())
    }

    @Test
    fun aZeroLengthFrameEndsTheChannel() {
        val p = pair()
        val gh = Recorder("g")
        p.openBulk(gh, Recorder("c"))
        p.ports.pipes.single().first.sendBytes(byteArrayOf(0, 0, 0, 0))
        p.world.drain()
        assertTrue(gh.end!!.detail.contains("LS1 ZERO_LENGTH"))
    }

    @Test
    fun theStreamEndingInsideARecordEndsTheChannel() {
        val p = pair()
        val gh = Recorder("g")
        p.openBulk(gh, Recorder("c"))
        val (cEnd, _) = p.ports.pipes.single()
        cEnd.sendBytes(byteArrayOf(0, 0, 0, 10, 1, 2, 3))
        cEnd.endStream()
        p.world.drain()
        assertEquals("OPEN_FAILED", reason(gh.end))
        assertTrue(gh.end!!.detail.contains("LS1 TRUNCATED_RECORD"), gh.end!!.detail)
    }

    @Test
    fun aStreamThatEndsWithoutAReleaseIsOpenFailed() {
        val p = pair()
        val gh = Recorder("g")
        val ch = Recorder("c")
        p.openBulk(gh, ch)
        p.ports.pipes.single().first.endStream()
        p.world.drain()
        assertEquals("OPEN_FAILED", reason(gh.end))
        assertTrue(gh.end!!.detail.contains("clean end"))
    }

    @Test
    fun aRecordThatFailsAuthenticationOnABoundChannelEndsIt() {
        val p = pair()
        val gh = Recorder("g")
        val ch = Recorder("c")
        p.openBulk(gh, ch)
        p.ports.pipes.single().first.send(byteArrayOf(0x55, 1)) // not sealed by the channel's cipher state
        p.world.drain()
        assertEquals("OPEN_FAILED", reason(gh.end))
        assertTrue(gh.end!!.detail.contains("failed authentication"))
        assertTrue(p.gateway.active, "control is never ended by a channel failure")
    }

    @Test
    fun theEndOfTheControlSessionEndsEveryChannel() {
        val p = pair()
        val gh = Recorder("g")
        val ch = Recorder("c")
        p.openBulk(gh, ch)
        p.ports.holdConnects = true
        val mh = Recorder("gm")
        assertTrue(p.gateway.open(ChannelPurpose.MEDIA, 10_000, mh) is L2capGatewayChannels.OpenResult.Offered)
        assertEquals(1, p.ports.openServers)
        val before = p.gControl.sent.size + p.cControl.sent.size
        p.gateway.endSession()
        p.companion.endSession()
        p.world.drain()
        assertEquals("SESSION_ENDED", reason(gh.end))
        assertEquals("SESSION_ENDED", reason(mh.end))
        assertEquals("SESSION_ENDED", reason(ch.end))
        assertEquals(before, p.gControl.sent.size + p.cControl.sent.size, "nothing is sent on a control session that ended")
        assertEquals(0, p.ports.openServers)
        assertFalse(p.gateway.inUse())
        assertFalse(p.companion.inUse())
        assertEquals(L2capGatewayChannels.OpenResult.Failed("no control session"), p.gateway.open(ChannelPurpose.BULK, 1_000, Recorder("x")))
        p.world.advance(20_000)
        assertEquals(1, gh.ends.size)
        assertEquals(1, mh.ends.size)
    }

    @Test
    fun anOfferWithoutAUserIsDeclined() {
        val p = pair()
        val gh = Recorder("g")
        p.openBulk(gh, null)
        assertEquals("NOT_NEEDED", reason(gh.end))
        assertTrue(gh.end!!.byPeer)
        assertEquals(0, p.ports.openServers)
        assertEquals(0, p.ports.pipes.size)
    }

    @Test
    fun noChannelIsOpenedOrKeptInTheBackground() {
        val p = pair()
        val gh = Recorder("g")
        val ch = Recorder("c")
        p.openBulk(gh, ch)
        p.companion.setForeground(false)
        p.world.drain()
        assertEquals("NOT_NEEDED", reason(ch.end))
        assertEquals("NOT_NEEDED", reason(gh.end))
        assertTrue(gh.end!!.byPeer)
        val gh2 = Recorder("g2")
        val ch2 = Recorder("c2")
        p.openBulk(gh2, ch2)
        assertEquals(0, ch2.bound)
        assertEquals(0, p.ports.pipes.size - 1, "no channel opened in the background")
        assertEquals("NOT_NEEDED", reason(gh2.end))
        p.companion.setForeground(true)
        val gh3 = Recorder("g3")
        assertTrue(p.openBulk(gh3, Recorder("c3")).bound)
    }

    // ---- background exemption (ADR-0008 decision 7, amendment 2026-12-04) ------------------------------------------

    @Test
    fun aKeptMediaChannelSurvivesTheBackground() {
        val p = pair()
        assertTrue(p.companion.keepInBackground(ChannelPurpose.MEDIA, true))
        val mg = Recorder("mg")
        val mc = Recorder("mc")
        val bg = Recorder("bg")
        val bc = Recorder("bc")
        val media = p.openMedia(mg, mc)
        p.openBulk(bg, bc)
        assertTrue(media.bound)
        p.companion.setForeground(false)
        p.world.drain()
        // BULK goes, MEDIA stays and still carries records both ways.
        assertEquals("NOT_NEEDED", reason(bc.end))
        assertEquals("NOT_NEEDED", reason(bg.end))
        assertTrue(mc.ends.isEmpty() && mg.ends.isEmpty(), "the kept MEDIA channel is not released")
        assertTrue(media.send(byteArrayOf(7)))
        assertTrue(mc.channel!!.send(byteArrayOf(8, 9)))
        p.world.drain()
        assertTrue(mc.records.single().contentEquals(byteArrayOf(7)))
        assertTrue(mg.records.single().contentEquals(byteArrayOf(8, 9)))
        assertTrue(p.companion.inUse())
        // The call ends while the app is still in the background: the MEDIA channel is released at once.
        assertTrue(p.companion.keepInBackground(ChannelPurpose.MEDIA, false))
        p.world.drain()
        assertEquals("NOT_NEEDED", reason(mc.end))
        assertEquals("NOT_NEEDED", reason(mg.end))
        assertTrue(mg.end!!.byPeer)
        assertFalse(p.companion.inUse())
        assertEquals(0, p.companion.liveChannels)
    }

    @Test
    fun inTheBackgroundOnlyAKeptMediaOfferIsAccepted() {
        val p = pair()
        p.companion.setForeground(false)
        // Not kept: a MEDIA offer is declined like any other.
        val g1 = Recorder("g1")
        val c1 = Recorder("c1")
        p.openMedia(g1, c1)
        assertEquals(0, c1.bound)
        assertEquals("NOT_NEEDED", reason(g1.end))
        // Kept: the MEDIA offer is accepted and bound in the background; a BULK offer is still declined.
        p.companion.keepInBackground(ChannelPurpose.MEDIA, true)
        val g2 = Recorder("g2")
        val c2 = Recorder("c2")
        assertTrue(p.openMedia(g2, c2).bound)
        assertEquals(1, c2.bound)
        val g3 = Recorder("g3")
        val c3 = Recorder("c3")
        p.openBulk(g3, c3)
        assertEquals(0, c3.bound)
        assertEquals("NOT_NEEDED", reason(g3.end))
        assertTrue(p.log.any { it.contains("declined: app in the background") })
    }

    @Test
    fun onlyMediaCanBeKeptInTheBackground() {
        val p = pair()
        assertFalse(p.companion.keepInBackground(ChannelPurpose.BULK, true))
        assertFalse(p.companion.keptInBackground(ChannelPurpose.BULK))
        val gh = Recorder("g")
        val ch = Recorder("c")
        p.openBulk(gh, ch)
        p.companion.setForeground(false)
        p.world.drain()
        assertEquals("NOT_NEEDED", reason(ch.end))
        assertEquals("NOT_NEEDED", reason(gh.end))
    }

    @Test
    fun clearingTheKeepInFrontReleasesNothing() {
        val p = pair()
        p.companion.keepInBackground(ChannelPurpose.MEDIA, true)
        assertTrue(p.companion.keptInBackground(ChannelPurpose.MEDIA))
        val mg = Recorder("mg")
        val mc = Recorder("mc")
        p.openMedia(mg, mc)
        p.companion.keepInBackground(ChannelPurpose.MEDIA, false)
        p.world.drain()
        assertFalse(p.companion.keptInBackground(ChannelPurpose.MEDIA))
        assertTrue(mc.ends.isEmpty() && mg.ends.isEmpty(), "in front a channel lives on without the keep flag")
        // Without the flag, going to the background now releases it.
        p.companion.setForeground(false)
        p.world.drain()
        assertEquals("NOT_NEEDED", reason(mc.end))
    }

    /**
     * FRAMING.md 7.7: a media sender reads the channel's send backlog; it is the stream's pending count while the
     * channel is bound and 0 otherwise (offered, in the handshake, closed), on both sides.
     */
    @Test
    fun sendBacklogForwardsTheStreamsPendingCountOnlyWhileBound() {
        val p = pair()
        p.ports.holdNewPipes = true
        val gh = Recorder("g")
        val ch = Recorder("c")
        p.companion.setAcceptor(ChannelPurpose.MEDIA) { ch }
        val r = p.gateway.open(ChannelPurpose.MEDIA, 10_000, gh)
        val gch = (r as L2capGatewayChannels.OpenResult.Offered).channel
        assertEquals(0, gch.sendBacklog, "offered")
        p.world.drain()
        val (c, g) = p.ports.pipes.single()
        g.pending = 3
        c.pending = 2
        assertFalse(gch.bound)
        assertEquals(0, gch.sendBacklog, "the handshake is held: not bound yet")
        c.release()
        g.release()
        p.world.drain()
        assertTrue(gch.bound)
        assertEquals(3, gch.sendBacklog)
        assertEquals(2, ch.channel!!.sendBacklog)
        g.pending = 0
        assertEquals(0, gch.sendBacklog)
        gch.release()
        p.world.drain()
        c.pending = 5
        assertEquals(0, gch.sendBacklog, "a closed channel has no backlog")
        assertEquals(0, ch.channel!!.sendBacklog)
    }

    @Test
    fun theCompanionDeclinesASecondChannelOfTheSamePurpose() {
        val p = pair()
        p.openBulk(Recorder("g"), Recorder("c"))
        // A gateway that offered BULK twice (not ours: our book refuses PURPOSE_BUSY) is declined by the companion.
        val dup = Envelope.newBuilder().setL2CapOffer(
            com.example.simcompanion.protocol.v1.L2capOffer.newBuilder()
                .setOfferId(ByteString.copyFrom(ByteArray(16) { 0x44 })).setPsm(0x90)
                .setPurpose(L2capPurpose.L2CAP_PURPOSE_BULK).setValidForMs(5_000),
        ).build()
        p.companion.onEnvelope(dup)
        p.world.drain()
        assertTrue(p.log.any { it.contains("declined: a channel of this purpose is open") })
    }

    @Test
    fun openFailsWithoutCatalogueMinorListenerOrControl() {
        val p0 = pair(minor = 0)
        assertTrue((p0.gateway.open(ChannelPurpose.BULK, 1_000, Recorder("g")) as L2capGatewayChannels.OpenResult.Failed).reason.contains("minor 0"))
        assertEquals(0, p0.ports.listens)
        val p1 = pair()
        p1.ports.listenFails = true
        assertTrue((p1.gateway.open(ChannelPurpose.BULK, 1_000, Recorder("g")) as L2capGatewayChannels.OpenResult.Failed).reason.contains("listen failed"))
        val p2 = pair()
        p2.gControl.ready = false
        val gh = Recorder("g")
        assertTrue(p2.gateway.open(ChannelPurpose.BULK, 1_000, gh) is L2capGatewayChannels.OpenResult.Failed)
        assertEquals(0, p2.ports.openServers, "no listener without its offer")
        assertTrue(gh.ends.isEmpty())
        p2.world.advance(5_000)
        assertTrue(gh.ends.isEmpty())
    }

    @Test
    fun aCompanionConnectThatFailsReleasesTheOffer() {
        val p = pair()
        val gh = Recorder("g")
        val ch = Recorder("c")
        p.companion.setAcceptor(ChannelPurpose.BULK) { ch }
        p.ports.holdConnects = true
        p.gateway.open(ChannelPurpose.BULK, 10_000, gh)
        p.world.drain()
        p.ports.servers.values.toList().forEach { it.close() } // the listener vanished
        p.ports.pending.forEach { it() }
        p.world.drain()
        assertEquals("OPEN_FAILED", reason(ch.end))
        assertTrue(ch.end!!.detail.contains("open failed"))
        assertTrue(p.cControl.releases().contains("OPEN_FAILED"))
        assertFalse(p.companion.inUse())
    }

    // ---- a companion written by hand, for the gateway's bind checks ------------------------------------------------

    private class RawPeer(val end: PipeEnd, var session: SecureSession?) {
        fun sendBytes(b: ByteArray) = end.sendBytes(b)
    }

    private fun rawConnect(p: Pair2, gh: Recorder, validMs: Int = 10_000, handshake: Boolean = true): RawPeer {
        p.companion.endSession() // the hand-written peer below plays the companion
        val r = p.gateway.open(ChannelPurpose.BULK, validMs, gh) as L2capGatewayChannels.OpenResult.Offered
        p.world.drain()
        val offer = p.gControl.sent.last { it.bodyCase == Envelope.BodyCase.L2CAP_OFFER }.l2CapOffer
        var stream: PipeEnd? = null
        p.ports.connect(offer.psm) { s, _ -> stream = s as PipeEnd }
        p.world.drain()
        val end = stream!!
        val peer = RawPeer(end, null)
        if (!handshake) {
            end.start({}, {})
            return peer
        }
        var hs: ChannelHandshake? = null
        end.start({ rec -> hs?.onRecord(rec) }, {})
        hs = ChannelAuthenticator(CountingKeyring()).start(true, sid, r.channel.offerId, 1, { m -> end.send(m) }) { res ->
            if (res is ChannelHandshakeResult.Success) {
                peer.session = res.session
                end.handshakeFinished()
            }
        }
        p.world.drain()
        assertNotNull(peer.session)
        return peer
    }

    private fun rawBindCase(
        bindPurpose: L2capPurpose = L2capPurpose.L2CAP_PURPOSE_BULK,
        bindOfferId: ByteArray? = null,
        envelopeSid: ByteArray = sid,
        channel: Channel = Channel.CHANNEL_BULK,
        body: ((Envelope.Builder) -> Unit)? = null,
        raw: ByteArray? = null,
        delayMs: Long = 0,
        validMs: Int = 10_000,
        expect: String,
        detail: String,
    ) {
        val p = pair()
        val gh = Recorder("g")
        val peer = rawConnect(p, gh, validMs)
        val offerId = p.gControl.sent.last { it.bodyCase == Envelope.BodyCase.L2CAP_OFFER }.l2CapOffer.offerId
        if (delayMs > 0) {
            // Hold the gateway's expiry timer off by delivering the bind exactly when the clock passed the validity.
            p.world.now += delayMs
        }
        val record = raw ?: peer.session!!.seal(
            Envelope.newBuilder()
                .setProtocolMajor(ProtocolVersion.MAJOR).setProtocolMinor(1)
                .setMessageId(ByteString.copyFrom(ByteArray(16) { 3 }))
                .setSessionId(ByteString.copyFrom(envelopeSid))
                .setDirection(Direction.DIRECTION_COMPANION_TO_GATEWAY)
                .setChannel(channel).setSequence(1)
                .also { b ->
                    if (body != null) {
                        body(b)
                    } else {
                        b.setL2CapBind(
                            L2capBind.newBuilder()
                                .setOfferId(bindOfferId?.let { ByteString.copyFrom(it) } ?: offerId)
                                .setPurpose(bindPurpose),
                        )
                    }
                }
                .build().toByteArray(),
        )!!
        peer.end.send(record)
        p.world.drain()
        assertEquals(0, gh.bound)
        assertEquals(expect, reason(gh.end), "${gh.end}")
        assertTrue(gh.end!!.detail.contains(detail), gh.end!!.detail)
        assertTrue(p.gControl.releases().contains(expect))
        assertTrue(peer.end.closed, "the refused channel is closed")
        assertFalse(p.gateway.inUse())
        assertTrue(p.gateway.active, "control is never ended by a channel failure")
        // The offer is used up: a correct bind cannot follow on another connection.
        assertEquals(0, p.ports.openServers)
    }
}
