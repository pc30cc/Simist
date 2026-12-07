package com.example.simcompanion.gateway.media

import com.example.simcompanion.core.media.MediaConstants
import com.example.simcompanion.core.media.MediaFrame
import com.example.simcompanion.core.media.MediaStream
import com.example.simcompanion.gateway.telephony.calls.CallDirection
import com.example.simcompanion.gateway.telephony.calls.CallSnapshot
import com.example.simcompanion.gateway.telephony.calls.CallState
import com.example.simcompanion.protocol.ChannelEnd
import com.example.simcompanion.protocol.ChannelHandler
import com.example.simcompanion.protocol.ChannelPurpose
import com.example.simcompanion.protocol.L2capChannel
import com.example.simcompanion.protocol.L2capGatewayChannels
import com.example.simcompanion.protocol.LinkClock
import com.example.simcompanion.protocol.LinkTimer
import com.example.simcompanion.protocol.v1.L2capReleaseReason
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The gateway's call media glue (WS-G) against fakes: a manual clock and link queue, a fake channel opener, a fake pump
 * and port. Synthetic bytes only; no call, no helper, no phone. Not evidence for G2-MEDIA.
 */
class CallMediaControllerTest {
    private companion object {
        val OFFER_MADE = Regex("media: MEDIA offer \\d+ of \\d+ made")
    }

    private class World : LinkClock {
        var now = 0L
        val queue = ArrayDeque<() -> Unit>()
        private val timers = mutableListOf<Pair<Long, () -> Unit>>()

        override fun nowMs() = now

        override fun schedule(delayMs: Long, task: () -> Unit): LinkTimer {
            val t = (now + delayMs) to task
            timers += t
            return LinkTimer { timers.remove(t) }
        }

        fun drain() {
            while (queue.isNotEmpty()) queue.removeFirst()()
        }

        fun advance(ms: Long) {
            val end = now + ms
            while (true) {
                drain()
                val next = timers.filter { it.first <= end }.minByOrNull { it.first } ?: break
                timers.remove(next)
                now = next.first
                next.second()
            }
            now = end
            drain()
        }

        val pendingTimers: Int get() = timers.size
    }

    private class FakeChannel(val handler: ChannelHandler) : L2capChannel {
        override val purpose = ChannelPurpose.MEDIA
        override val offerId = ByteArray(16) { 0x11 }
        override var bound = false
        var closed = false
        var releases = 0
        val sent = mutableListOf<ByteArray>()
        /** A stalled link: sent frames stay in the transport's queue (8 frames, then the stream refuses and closes). */
        var stalled = false
        var backlog = 0

        override val sendBacklog: Int get() = if (bound && !closed) backlog else 0

        override fun send(record: ByteArray): Boolean {
            if (!bound || closed) return false
            if (stalled && backlog >= 8) {
                peerEnds(L2capReleaseReason.L2CAP_RELEASE_REASON_OPEN_FAILED) // the real stream closes on overflow
                return false
            }
            sent += record
            if (stalled) backlog++
            return true
        }

        override fun release() {
            if (closed) return
            closed = true
            releases++
            handler.onClosed(this, ChannelEnd(L2capReleaseReason.L2CAP_RELEASE_REASON_NOT_NEEDED, false, "released"))
        }

        fun bind() {
            bound = true
            handler.onBound(this)
        }

        fun peerEnds(reason: L2capReleaseReason) {
            closed = true
            handler.onClosed(this, ChannelEnd(reason, true, "by peer"))
        }
    }

    private class Opener : MediaChannelOpener {
        val channels = mutableListOf<FakeChannel>()
        var fail: String? = null
        val validities = mutableListOf<Int>()

        override fun open(validForMs: Int, handler: ChannelHandler): L2capGatewayChannels.OpenResult {
            validities += validForMs
            fail?.let { return L2capGatewayChannels.OpenResult.Failed(it) }
            return L2capGatewayChannels.OpenResult.Offered(FakeChannel(handler).also { channels += it })
        }

        val last: FakeChannel get() = channels.last()
    }

    /** Keeps the sink it was started with, so a test can fail it on "the port's thread" (audio r2 U2). */
    private class FakePort : CallAudioPort {
        var sink: CallAudioPort.Sink? = null
        override fun start(sink: CallAudioPort.Sink): Boolean {
            this.sink = sink
            return true
        }
        override fun stop() {}
    }

    /** The flavor's provider with an observable port (the lab bridge connecting or going). */
    private class Ports(var port: CallAudioPort?) : CallAudioPortSource {
        val listeners = mutableListOf<() -> Unit>()
        override fun current() = port
        override fun observe(listener: () -> Unit): AutoCloseable {
            listeners += listener
            return AutoCloseable { listeners -= listener }
        }
        fun change(p: CallAudioPort?) {
            port = p
            listeners.toList().forEach { it() }
        }
    }

    private class FakePump(val port: CallAudioPort, val channel: MediaRecordChannel, val accept: Boolean) : MediaPump {
        var started = 0
        var stopped = 0
        val records = mutableListOf<ByteArray>()
        val closedReasons = mutableListOf<String>()
        val portFailures = mutableListOf<String>()

        private val sink = object : CallAudioPort.Sink {
            override fun onDownlink(frame: ShortArray) {}
            override fun nextUplink() = ShortArray(0)
            override fun onPortFailed(reason: String) { portFailures += reason }
        }

        override fun start(): Boolean {
            started++
            return accept && port.start(sink)
        }

        override fun stop() {
            stopped++
        }

        override fun onMediaRecord(record: ByteArray) {
            records += record
        }

        override fun onChannelClosed(reason: String) {
            closedReasons += reason
        }
    }

    private class Rig(port: CallAudioPort? = FakePort(), pumpAccepts: Boolean = true) {
        val world = World()
        val opener = Opener()
        val pumps = mutableListOf<FakePump>()
        val log = mutableListOf<String>()
        val ports = Ports(port)
        /** Warm-up requests and MEDIA offers, in the order they happened (audio r2 U5). */
        val events = mutableListOf<String>()
        val controller = CallMediaController(
            ports = ports,
            clock = world,
            post = { task -> world.queue += task },
            newPump = { p, ch -> FakePump(p, ch, pumpAccepts).also { pumps += it } },
            log = { log += it; if (OFFER_MADE.matches(it)) events += "offer" },
            warmUp = { events += "warm-up" },
        )
        val pump: FakePump get() = pumps.last()
        val warmUps: Int get() = events.count { it == "warm-up" }
    }

    private var rev = 0L
    private fun call(id: String, state: CallState) = CallSnapshot(
        callId = id, revision = ++rev, direction = CallDirection.OUTGOING, state = state, subscriptionId = 1,
        number = null, supportedActions = emptySet(), connectedAtWallMillis = null, endCause = null, endTone = null,
        originatingOperationId = null,
    )

    @Test
    fun anActiveCallOnAReadySessionOffersOneMediaChannel() {
        val r = Rig()
        r.controller.onSessionReady(r.opener)
        assertEquals(0, r.opener.channels.size)
        r.controller.onCall(call("c1", CallState.DIALING))
        assertEquals("no offer before the call is ACTIVE", 0, r.opener.channels.size)
        r.controller.onCall(call("c1", CallState.ACTIVE))
        assertEquals(1, r.opener.channels.size)
        assertEquals(listOf(CallMediaController.OFFER_VALID_MS), r.opener.validities)
        // Later snapshots of the same call (and a second ACTIVE call) make no second channel.
        r.controller.onCall(call("c1", CallState.ACTIVE))
        r.controller.onCall(call("c2", CallState.ACTIVE))
        r.controller.onCall(call("c1", CallState.HELD))
        assertEquals(1, r.opener.channels.size)
        assertTrue(r.controller.active)
    }

    @Test
    fun aCallAlreadyActiveWhenTheSessionBecomesReadyIsOffered() {
        val r = Rig()
        r.controller.onCall(call("c1", CallState.ACTIVE))
        assertEquals(0, r.opener.channels.size)
        r.controller.onSessionReady(r.opener)
        assertEquals(1, r.opener.channels.size)
    }

    @Test
    fun theBoundChannelStartsThePumpAndRoutesRecordsBothWays() {
        val r = Rig()
        r.controller.onSessionReady(r.opener)
        r.controller.onCall(call("c1", CallState.ACTIVE))
        assertTrue(r.pumps.isEmpty())
        val ch = r.opener.last
        ch.bind()
        assertEquals(1, r.pumps.size)
        assertEquals(1, r.pump.started)
        assertTrue(r.controller.pumping)
        // Channel → pump.
        val up = byteArrayOf(1, 2, 3)
        ch.handler.onRecord(ch, up)
        assertArrayEquals(up, r.pump.records.single())
        // Pump (audio thread) → link context → channel.send.
        val down = byteArrayOf(9, 8)
        assertTrue(r.pump.channel.send(down))
        assertTrue("nothing is sent off the link context", ch.sent.isEmpty())
        r.world.drain()
        assertArrayEquals(down, ch.sent.single())
    }

    @Test
    fun theCallEndingStopsThePumpAndReleasesTheChannel() {
        val r = Rig()
        r.controller.onSessionReady(r.opener)
        r.controller.onCall(call("c1", CallState.ACTIVE))
        val ch = r.opener.last
        ch.bind()
        r.controller.onCall(call("c1", CallState.ENDED))
        assertEquals(1, r.pump.stopped)
        assertEquals(1, ch.releases)
        assertFalse(r.controller.active)
        assertTrue("no retry after the call ended", r.world.pendingTimers == 0)
        // A frame the audio thread had in hand is not sent after the end.
        assertFalse(r.pump.channel.send(byteArrayOf(1)))
        r.world.advance(60_000)
        assertEquals(1, r.opener.channels.size)
        // The next call gets a fresh offer.
        r.controller.onCall(call("c2", CallState.ACTIVE))
        assertEquals(2, r.opener.channels.size)
    }

    @Test
    fun theMediaEndsOnlyWithTheLastConnectedCall() {
        val r = Rig()
        r.controller.onSessionReady(r.opener)
        r.controller.onCall(call("c1", CallState.ACTIVE))
        r.controller.onCall(call("c2", CallState.ACTIVE))
        r.opener.last.bind()
        r.controller.onCall(call("c1", CallState.ENDED))
        assertEquals(0, r.pump.stopped)
        assertEquals(0, r.opener.last.releases)
        r.controller.onCall(call("c2", CallState.FAILED))
        assertEquals(1, r.pump.stopped)
        assertEquals(1, r.opener.last.releases)
    }

    @Test
    fun theSessionEndingStopsThePumpWithoutARelease() {
        val r = Rig()
        r.controller.onSessionReady(r.opener)
        r.controller.onCall(call("c1", CallState.ACTIVE))
        val ch = r.opener.last
        ch.bind()
        r.controller.onSessionEnded()
        assertEquals(1, r.pump.stopped)
        assertEquals("the channel manager ends channels with the session; no l2cap_release", 0, ch.releases)
        // The manager's SESSION_ENDED arrives after: nothing more happens.
        ch.peerEnds(L2capReleaseReason.L2CAP_RELEASE_REASON_SESSION_ENDED)
        r.world.advance(60_000)
        assertEquals(1, r.opener.channels.size)
        assertFalse(r.controller.active)
        // A new session during the same call offers again.
        r.controller.onSessionReady(r.opener)
        assertEquals(2, r.opener.channels.size)
    }

    @Test
    fun theDevelopmentProviderNeverOffers() {
        val r = Rig(port = null)
        r.controller.onSessionReady(r.opener)
        r.controller.onCall(call("c1", CallState.ACTIVE))
        r.world.advance(60_000)
        assertEquals(0, r.opener.channels.size)
        assertEquals(0, r.controller.offersMade)
        assertEquals(1, r.log.count { it.contains("no call audio port") })
        // The real development class says the same, and its default observe never calls back (it never changes).
        assertNull(FlavorCallAudioPorts.current())
        val c = CallMediaController(FlavorCallAudioPorts, r.world, { task -> r.world.queue += task }, log = { r.log += it })
        c.onSessionReady(r.opener)
        c.onCall(call("c9", CallState.ACTIVE))
        r.world.advance(60_000)
        c.onSessionEnded()
        assertEquals(0, r.opener.channels.size)
        assertEquals("no warm-up without a port", 0, r.warmUps)
    }

    /**
     * Audio r2 U5: the development flavor can never start the codec warm-up. Its provider has no call audio port, so
     * no call state asks for it, with or without a session (also in the lab variant with no bridge connected).
     */
    @Test
    fun theDevelopmentProviderNeverWarmsUp() {
        assertNull(FlavorCallAudioPorts.current())
        val world = World()
        var warmUps = 0
        val c = CallMediaController(FlavorCallAudioPorts, world, { task -> world.queue += task }, warmUp = { warmUps++ })
        for (state in CallState.entries) c.onCall(call("c1", state))
        c.onSessionReady(Opener())
        for (state in CallState.entries) c.onCall(call("c2", state))
        world.advance(60_000)
        c.onSessionEnded()
        assertEquals(0, warmUps)
    }

    /**
     * Audio r2 U5: the warm-up is asked for once, at the first ringing (or dialing, connecting, active) call seen while
     * a port exists, before any MEDIA offer; never while there is no port, and not again for later calls.
     */
    @Test
    fun theWarmUpIsAskedOnceAtTheFirstRingingCallWithAPort() {
        val r = Rig(port = null)
        r.controller.onSessionReady(r.opener)
        r.controller.onCall(call("c0", CallState.RINGING_IN))
        r.controller.onCall(call("c0", CallState.ACTIVE))
        r.controller.onCall(call("c0", CallState.ENDED))
        assertEquals("never without a port", 0, r.warmUps)
        // A port: states that are not a call coming up ask for nothing.
        r.ports.change(FakePort())
        r.world.drain()
        r.controller.onCall(call("c1", CallState.STATE_UNKNOWN))
        r.controller.onCall(call("c1", CallState.ENDED))
        assertEquals(0, r.warmUps)
        // The first ringing call with a port asks for it at once, before its MEDIA offer.
        r.controller.onCall(call("c2", CallState.RINGING_IN))
        assertEquals(listOf("warm-up"), r.events)
        r.controller.onCall(call("c2", CallState.ACTIVE))
        assertEquals(listOf("warm-up", "offer"), r.events)
        // Later calls and states ask for nothing more.
        r.controller.onCall(call("c2", CallState.ENDED))
        r.controller.onCall(call("c3", CallState.DIALING))
        r.controller.onCall(call("c3", CallState.ACTIVE))
        assertEquals(1, r.warmUps)
    }

    @Test
    fun aCallFirstSeenActiveWithAPortIsWarmedUpBeforeItsOffer() {
        val r = Rig()
        r.controller.onSessionReady(r.opener)
        r.controller.onCall(call("c1", CallState.ACTIVE))
        assertEquals(listOf("warm-up", "offer"), r.events)
        // Dialing and connecting calls ask for it too (a call coming up).
        for (state in listOf(CallState.DIALING, CallState.CONNECTING)) {
            val d = Rig()
            d.controller.onCall(call("c1", state))
            assertEquals(state.name, 1, d.warmUps)
        }
    }

    @Test
    fun aDeclinedOfferIsRetriedOnceThenNotAgain() {
        val r = Rig()
        r.controller.onSessionReady(r.opener)
        r.controller.onCall(call("c1", CallState.ACTIVE))
        r.opener.last.peerEnds(L2capReleaseReason.L2CAP_RELEASE_REASON_NOT_NEEDED)
        assertEquals(1, r.opener.channels.size)
        r.world.advance(CallMediaController.RETRY_DELAY_MS)
        assertEquals("one retry", 2, r.opener.channels.size)
        r.opener.last.peerEnds(L2capReleaseReason.L2CAP_RELEASE_REASON_EXPIRED)
        r.world.advance(10 * 60_000)
        r.controller.onCall(call("c1", CallState.ACTIVE))
        r.controller.onCall(call("c1", CallState.HELD))
        assertEquals("no loop", 2, r.opener.channels.size)
        assertEquals(2, r.controller.offersMade)
        assertTrue(r.log.any { it.contains("no more MEDIA offers") })
        assertTrue(r.pumps.isEmpty())
    }

    @Test
    fun anOfferThatCannotBeMadeIsRetriedOnce() {
        val r = Rig()
        r.opener.fail = "listen failed: test"
        r.controller.onSessionReady(r.opener)
        r.controller.onCall(call("c1", CallState.ACTIVE))
        r.world.advance(10 * 60_000)
        assertEquals(listOf(CallMediaController.OFFER_VALID_MS, CallMediaController.OFFER_VALID_MS), r.opener.validities)
        assertFalse(r.controller.active)
    }

    @Test
    fun aPortThatDoesNotStartReleasesTheChannel() {
        val r = Rig(pumpAccepts = false)
        r.controller.onSessionReady(r.opener)
        r.controller.onCall(call("c1", CallState.ACTIVE))
        val first = r.opener.last
        first.bind()
        assertEquals(1, first.releases)
        assertFalse(r.controller.pumping)
        r.world.advance(CallMediaController.RETRY_DELAY_MS)
        r.opener.last.bind()
        r.world.advance(10 * 60_000)
        assertEquals(2, r.opener.channels.size)
    }

    @Test
    fun aDroppedChannelStopsThePumpAndIsOfferedOnceMore() {
        val r = Rig()
        r.controller.onSessionReady(r.opener)
        r.controller.onCall(call("c1", CallState.ACTIVE))
        r.opener.last.bind()
        val firstPump = r.pump
        r.opener.last.peerEnds(L2capReleaseReason.L2CAP_RELEASE_REASON_OPEN_FAILED)
        assertEquals(listOf("OPEN_FAILED"), firstPump.closedReasons)
        r.world.advance(CallMediaController.RETRY_DELAY_MS)
        assertEquals(2, r.opener.channels.size)
        r.opener.last.bind()
        assertEquals(2, r.pumps.size)
        assertTrue(r.controller.pumping)
    }

    @Test
    fun downlinkFramesWaitingForTheLinkAreBounded() {
        val r = Rig()
        r.controller.onSessionReady(r.opener)
        r.controller.onCall(call("c1", CallState.ACTIVE))
        val ch = r.opener.last
        ch.bind()
        // The link thread does not run meanwhile: at most media.send.max_queued_frames (5) wait, the oldest dropped,
        // and a single drain waits on the link context however many frames came.
        val sends = (1..8).map { r.pump.channel.send(byteArrayOf(it.toByte())) }
        assertEquals(List(8) { true }, sends)
        assertEquals(1, r.world.queue.size)
        r.world.drain()
        assertEquals(listOf(4, 5, 6, 7, 8), ch.sent.map { it.single().toInt() })
        assertTrue(r.pump.channel.send(byteArrayOf(9)))
        r.world.drain()
        assertEquals(6, ch.sent.size)
        // The pump's stats line gets the same counters through its channel (audio r2 U5).
        val counts = r.pump.channel.countsLine()
        assertTrue("$counts", counts!!.startsWith("sendq sent=6 dropped_late=0 dropped_overflow=3 "))
        r.controller.onCall(call("c1", CallState.ENDED))
        assertTrue(r.log.last(), r.log.last().contains("sendq sent=6 dropped_late=0 dropped_overflow=3"))
    }

    /**
     * Review round 1: the DISCONTINUITY carry through the controller, on real MF1 downlink records (12-byte header and
     * a 4-byte payload). A new stream's flagged first record is dropped by the overflow while the link thread is
     * busy: the first record the channel gets carries the flag, every other byte is as the pump made it, and the
     * pump's own array is not changed.
     */
    @Test
    fun aDroppedDiscontinuityReachesTheChannelOnTheNextRecord() {
        val r = Rig()
        r.controller.onSessionReady(r.opener)
        r.controller.onCall(call("c1", CallState.ACTIVE))
        val ch = r.opener.last
        ch.bind()
        val records = (0 until 7).map { seq ->
            MediaFrame.encode(
                MediaStream.DOWNLINK, seq, seq * 960L, byteArrayOf(seq.toByte(), 0x5A, 0xA5.toByte(), 0x3C),
                flags = if (seq == 0) MediaConstants.FLAG_DISCONTINUITY else 0,
            )
        }
        val copies = records.map { it.copyOf() }
        for (rec in records) assertTrue(r.pump.channel.send(rec))
        r.world.drain()
        val frames = ch.sent.map { MediaFrame.decode(it, MediaStream.DOWNLINK) }
        assertEquals(listOf(2, 3, 4, 5, 6), frames.map { it.sequence })
        assertEquals(listOf(true, false, false, false, false), frames.map { it.discontinuity })
        val expected = copies[2].copyOf().also { it[2] = (it[2].toInt() or MediaConstants.FLAG_DISCONTINUITY).toByte() }
        assertTrue(ch.sent[0].size > MediaConstants.HEADER_BYTES)
        assertArrayEquals("only the flags byte changed", expected, ch.sent[0])
        for (i in 1 until 5) assertArrayEquals(copies[i + 2], ch.sent[i])
        for (i in records.indices) assertArrayEquals("the pump's record $i is unchanged", copies[i], records[i])
        r.controller.onCall(call("c1", CallState.ENDED))
        assertTrue(r.log.last(), r.log.last().contains("dropped_overflow=2") && r.log.last().contains("carried_disc=1"))
    }

    /**
     * A 400 ms Bluetooth hold-up (2tell-old measured 250-280 ms at every call start): the channel is never closed, it
     * gets at most media.send.max_backlog_frames (4) frames while stalled, and when the stall ends only frames at most
     * media.send.max_age_ms (60) old are sent.
     */
    @Test
    fun aStalledLinkDropsStaleFramesInsteadOfClosingTheChannel() {
        val r = Rig()
        r.controller.onSessionReady(r.opener)
        r.controller.onCall(call("c1", CallState.ACTIVE))
        val ch = r.opener.last
        ch.bind()
        ch.stalled = true
        val madeAt = mutableMapOf<Int, Long>()
        for (i in 0 until 20) { // 400 ms of downlink, one 20 ms frame at a time, the link thread keeping up
            madeAt[i] = r.world.now
            assertTrue(r.pump.channel.send(byteArrayOf(i.toByte())))
            r.world.drain()
            r.world.now += 20
        }
        assertFalse("a stall never closes the channel", ch.closed)
        assertEquals(4, ch.sent.size)
        assertEquals(listOf(0, 1, 2, 3), ch.sent.map { it.single().toInt() })
        // The stall ends: the transport writes what it held, and the next drain sends only fresh frames.
        ch.stalled = false
        ch.backlog = 0
        val sentBefore = ch.sent.size
        madeAt[20] = r.world.now
        assertTrue(r.pump.channel.send(byteArrayOf(20)))
        r.world.drain()
        val after = ch.sent.drop(sentBefore).map { it.single().toInt() }
        assertEquals(listOf(17, 18, 19, 20), after)
        assertTrue("only frames at most 60 ms old", after.all { r.world.now - madeAt.getValue(it) <= 60 })
        assertFalse(ch.closed)
        assertTrue(r.controller.pumping)
    }

    @Test
    fun aPortThatAppearsAfterActiveGivesExactlyOneOffer() {
        val r = Rig(port = null)
        r.controller.onSessionReady(r.opener)
        assertEquals("observing from the session's start", 1, r.ports.listeners.size)
        // A port with no ACTIVE call makes no offer.
        r.ports.change(FakePort())
        r.world.drain()
        assertEquals(0, r.opener.channels.size)
        r.ports.change(null)
        r.world.drain()
        r.controller.onCall(call("c1", CallState.ACTIVE))
        assertEquals(0, r.opener.channels.size)
        // The lab bridge connects during the ACTIVE call: the change is posted to the link context, then offered.
        r.ports.change(FakePort())
        assertEquals("nothing off the link context", 0, r.opener.channels.size)
        r.world.drain()
        assertEquals(1, r.opener.channels.size)
        // More changes while that offer stands make no second channel.
        r.ports.change(FakePort())
        r.world.drain()
        assertEquals(1, r.opener.channels.size)
        r.opener.last.bind()
        assertTrue(r.controller.pumping)
        r.world.advance(60_000)
        assertEquals(1, r.controller.offersMade)
        // The session's end stops observing; a change after it offers nothing.
        r.controller.onSessionEnded()
        assertEquals(0, r.ports.listeners.size)
        r.ports.change(FakePort())
        r.world.drain()
        assertEquals(1, r.opener.channels.size)
    }

    @Test
    fun aPortFailureReleasesTheChannelAndUsesTheOneRetry() {
        val port = FakePort()
        val r = Rig(port = port)
        r.controller.onSessionReady(r.opener)
        r.controller.onCall(call("c1", CallState.ACTIVE))
        val first = r.opener.last
        first.bind()
        assertTrue(r.controller.pumping)
        val firstPump = r.pump
        // The helper's START opened no capture: reported on the port's thread.
        port.sink!!.onPortFailed("helper START opened no capture")
        assertEquals("the pump hears it at once", listOf("helper START opened no capture"), firstPump.portFailures)
        assertEquals("nothing released off the link context", 0, first.releases)
        r.world.drain()
        assertEquals(1, first.releases)
        assertEquals(1, firstPump.stopped)
        assertFalse(r.controller.active)
        assertTrue(r.log.any { it == "media: call audio port failed (helper START opened no capture)" })
        // The one retry, and its failure ends the offers for this call.
        r.world.advance(CallMediaController.RETRY_DELAY_MS)
        assertEquals("one retry", 2, r.opener.channels.size)
        r.opener.last.bind()
        assertTrue(r.controller.pumping)
        port.sink!!.onPortFailed("helper connection ended")
        r.world.advance(10 * 60_000)
        assertEquals(1, r.opener.last.releases)
        assertEquals("no loop", 2, r.opener.channels.size)
        assertTrue(r.log.any { it.contains("no more MEDIA offers") })
        // A failure reported after its attempt ended changes nothing.
        port.sink!!.onPortFailed("helper connection ended")
        r.world.advance(60_000)
        assertEquals(1, r.opener.last.releases)
        assertEquals(2, r.opener.channels.size)
    }

    /**
     * U5 review round 1, the call first: a call ACTIVE before the lab bridge connects gets its warm-up when the port
     * appears, before its MEDIA offer, and nothing more once its media runs.
     */
    @Test
    fun aPortThatAppearsAfterActiveWarmsUpBeforeItsOffer() {
        val r = Rig(port = null)
        r.controller.onSessionReady(r.opener)
        r.controller.onCall(call("c1", CallState.ACTIVE))
        assertEquals(emptyList<String>(), r.events)
        r.ports.change(FakePort())
        r.world.drain()
        assertEquals(listOf("warm-up", "offer"), r.events)
        r.opener.last.bind()
        assertTrue(r.controller.pumping)
        r.controller.onCall(call("c1", CallState.ACTIVE))
        r.controller.onCall(call("c2", CallState.RINGING_IN))
        r.ports.change(FakePort())
        r.world.advance(60_000)
        assertEquals(listOf("warm-up", "offer"), r.events)
    }

    /** U5 review round 1, the port second for a ringing call: it is warmed up when the port appears, before ACTIVE. */
    @Test
    fun aRingingCallIsWarmedUpWhenThePortAppears() {
        val r = Rig(port = null)
        r.controller.onSessionReady(r.opener)
        r.controller.onCall(call("c1", CallState.RINGING_IN))
        assertEquals(0, r.warmUps)
        r.ports.change(FakePort())
        r.world.drain()
        assertEquals(listOf("warm-up"), r.events)
        r.controller.onCall(call("c1", CallState.ACTIVE))
        assertEquals(listOf("warm-up", "offer"), r.events)
    }

    /**
     * U5 review round 1: the warm-up never starts while a call's media runs. Here the lab bridge connects on its own
     * thread between the warm-up's look at the port and the offer's, so the offer goes out without one; while that
     * media runs no snapshot or port change starts it, and once the media has ended it comes before the next offer.
     */
    @Test
    fun theWarmUpNeverStartsWhileACallsMediaRuns() {
        val world = World()
        val opener = Opener()
        val events = mutableListOf<String>()
        val port = FakePort()
        var looks = 0
        val ports = CallAudioPortSource { if (looks++ < 2) null else port }
        val c = CallMediaController(
            ports, world, { task -> world.queue += task }, newPump = { p, ch -> FakePump(p, ch, true) },
            log = { if (OFFER_MADE.matches(it)) events += "offer" }, warmUp = { events += "warm-up" },
        )
        c.onSessionReady(opener)
        c.onCall(call("c1", CallState.ACTIVE))
        assertEquals("the offer went out without a warm-up (the race)", listOf("offer"), events)
        opener.last.bind()
        assertTrue(c.pumping)
        c.onCall(call("c1", CallState.ACTIVE))
        c.onCall(call("c2", CallState.RINGING_IN))
        c.portsChanged()
        world.advance(60_000)
        assertEquals("nothing while the media runs", listOf("offer"), events)
        // The first call ends (its media with it); the ringing one comes up: the warm-up first, then its offer.
        c.onCall(call("c1", CallState.ENDED))
        assertFalse(c.active)
        c.onCall(call("c2", CallState.ACTIVE))
        assertEquals(listOf("offer", "warm-up", "offer"), events)
    }
}
