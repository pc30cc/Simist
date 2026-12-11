package com.example.simcompanion.callaudio

import com.example.simcompanion.selfadb.helper.CaptureMethod
import com.example.simcompanion.selfadb.helper.HelperCallBridge
import com.example.simcompanion.selfadb.helper.HelperMessage
import com.example.simcompanion.selfadb.helper.InjectMethod
import com.example.simcompanion.selfadb.helper.Opened
import com.example.simcompanion.selfadb.service.CallAudioCapability
import com.example.simcompanion.selfadb.service.CallAudioCard
import com.example.simcompanion.selfadb.service.CallAudioLifecycle
import com.example.simcompanion.selfadb.service.CallAudioLifecycle.Event
import com.example.simcompanion.selfadb.service.CallAudioState
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CopyOnWriteArrayList

/**
 * The route's runtime (S5-c) over a scripted [RouteOps]: the lifecycle's effects carried out, the one helper session it
 * allows, honest state on the card, and no use of an outcome the lifecycle has moved past.
 */
class CallAudioRuntimeTest {
    private val loop = ManualLoop()
    private val worker = QueueExecutor()
    private val ops = FakeRouteOps()
    private val runtime = CallAudioRuntime(ops, loop, worker)

    @After
    fun tearDown() {
        ops.channels.forEach {
            it.deferEnd = false
            it.hangUp()
        }
    }

    private fun facts(
        paired: Boolean = true,
        debuggingOn: Boolean = true,
        wifi: Boolean = true,
        auto: Boolean = true,
        canWrite: Boolean = false,
        afterBoot: Boolean = false,
    ) = Event.Started(paired, debuggingOn, wifi, auto, canWrite, afterBoot)

    /** Runs the loop and the worker until both are idle. */
    private fun settle() {
        while (loop.runAll() + worker.runAll() > 0) Unit
    }

    private fun active(granted: Boolean = false, facts: Event.Started = facts()) {
        ops.outcomes += ops.ready(granted)
        runtime.start(facts)
        settle()
        assertEquals(CallAudioState.ACTIVE, runtime.snapshot.state)
    }

    @Test
    fun `a paired phone with debugging and Wi-Fi on connects, and only the helper's HELLO makes it active`() {
        val seen = CopyOnWriteArrayList<CallAudioState>()
        runtime.observe { seen += it.state }
        ops.outcomes += ops.ready(granted = true)
        runtime.start(facts())
        loop.runAll()
        assertEquals(CallAudioState.CONNECTING, runtime.snapshot.state)
        assertFalse(runtime.snapshot.serving)
        settle()
        val s = runtime.snapshot
        assertEquals(CallAudioState.ACTIVE, s.state)
        assertEquals(CallAudioCard.Active, s.card)
        assertTrue(s.serving)
        assertEquals(CallAudioCapability.Offered(setOf(CaptureMethod.INTERCEPT), setOf(InjectMethod.INTERCEPT)), s.capability)
        // The grant made during this connect reached the lifecycle.
        assertTrue(s.canWriteSecureSettings)
        assertEquals(listOf(true), ops.grants)
        assertEquals(listOf(CallAudioState.CONNECTING, CallAudioState.ACTIVE), seen.distinct())
    }

    @Test
    fun `the permission is asked for only with the user's switch on and only while it is missing`() {
        ops.outcomes += ops.ready()
        runtime.start(facts(auto = false))
        settle()
        ops.outcomes += ops.ready()
        runtime.start(facts(canWrite = true))
        settle()
        assertEquals(listOf(false, false), ops.grants)
        // The first session was closed by the restart.
        assertEquals(1, ops.connections[0].closes)
    }

    @Test
    fun `an outcome that arrives after the lifecycle moved on is closed and never used`() {
        ops.outcomes += ops.ready(granted = true)
        runtime.start(facts())
        loop.runAll() // the connect is queued on the worker
        runtime.onWifiChanged(false)
        loop.runAll() // Wi-Fi left: the lifecycle disconnects
        settle() // now the old connect reaches the helper
        val s = runtime.snapshot
        assertEquals(CallAudioState.DEGRADED, s.state)
        assertFalse(s.serving)
        assertEquals(CallAudioCapability.Unknown, s.capability)
        waitUntil("the stale session closed") { ops.connections[0].closes == 1 && ops.channels[0].closed.get() }
        // The grant it made is still true of the phone.
        assertTrue(s.canWriteSecureSettings)
    }

    @Test
    fun `a helper link that ends while active is a loss, then a reconnect after the backoff`() {
        active()
        ops.channels[0].hangUp()
        waitUntil("the link's close reported") { loop.pending > 0 }
        settle()
        assertEquals(CallAudioState.DEGRADED, runtime.snapshot.state)
        assertFalse(runtime.snapshot.serving)
        assertEquals(1, ops.connections[0].closes)
        ops.outcomes += ops.ready()
        loop.advance(CallAudioLifecycle.retryDelay(1) - 1)
        settle()
        assertEquals(1, ops.grants.size)
        loop.advance(1)
        settle()
        assertEquals(2, ops.grants.size)
        assertEquals(CallAudioState.ACTIVE, runtime.snapshot.state)
    }

    @Test
    fun `an old session's late close does not touch the new session`() {
        active()
        val old = ops.channels[0]
        old.deferEnd = true
        // A reader between two reads would still see its link closed and report it at once: close only once it is held.
        waitUntil("the old link's reader held inside read") { old.held }
        runtime.onWifiChanged(false)
        runtime.onWifiChanged(true)
        ops.outcomes += ops.ready()
        settle() // the old session is closed and a new one is up; the old link's reader is held until deliverEnd
        assertEquals(CallAudioState.ACTIVE, runtime.snapshot.state)
        assertEquals(0, loop.pending)
        old.deliverEnd()
        waitUntil("the old link's end reported") { loop.pending > 0 }
        settle()
        assertEquals(CallAudioState.ACTIVE, runtime.snapshot.state)
        assertTrue(runtime.snapshot.serving)
        assertEquals(0, ops.connections[1].closes)
    }

    @Test
    fun `a transient failure backs off, retries and gets there`() {
        ops.outcomes += { RouteOps.Connected.Failed("no connect service") }
        runtime.start(facts())
        settle()
        assertEquals(CallAudioState.DEGRADED, runtime.snapshot.state)
        assertEquals(CallAudioCard.Degraded, runtime.snapshot.card)
        ops.outcomes += ops.ready()
        loop.advance(CallAudioLifecycle.retryDelay(1))
        settle()
        assertEquals(CallAudioState.ACTIVE, runtime.snapshot.state)
    }

    @Test
    fun `a lost pairing deletes our key and sends the user back to setup`() {
        ops.outcomes += { RouteOps.Connected.PairingLost }
        runtime.start(facts())
        settle()
        val s = runtime.snapshot
        assertEquals(CallAudioState.NEEDS_SETUP, s.state)
        assertFalse(s.paired)
        assertEquals(1, ops.forgets)
        loop.advance(120_000)
        settle()
        assertEquals("no reconnect without a pairing", 1, ops.grants.size)
    }

    @Test
    fun `a phone the helper calls unsupported says so and is not retried`() {
        ops.outcomes += { RouteOps.Connected.Unsupported }
        runtime.start(facts())
        settle()
        assertEquals(CallAudioState.NOT_SUPPORTED, runtime.snapshot.state)
        assertEquals(CallAudioCard.NotSupported(CallAudioCapability.Reason.UNSUPPORTED_SDK), runtime.snapshot.card)
        loop.advance(120_000)
        settle()
        assertEquals(1, ops.grants.size)
    }

    @Test
    fun `pairing runs once at a time, and a pairing that succeeds connects`() {
        runtime.start(facts(paired = false))
        settle()
        assertEquals(CallAudioState.NEEDS_SETUP, runtime.snapshot.state)
        val results = CopyOnWriteArrayList<SelfAdbClient.PairResult>()
        runtime.pair("123456") { results += it }
        loop.runAll()
        assertEquals(CallAudioState.PAIRING, runtime.snapshot.state)
        runtime.pair("654321") { results += it }
        loop.runAll()
        assertEquals(listOf<SelfAdbClient.PairResult>(SelfAdbClient.PairResult.Failed(null)), results)
        ops.outcomes += ops.ready()
        settle()
        assertEquals(listOf("123456"), ops.codes)
        assertEquals(SelfAdbClient.PairResult.Paired, results.last())
        assertTrue(runtime.snapshot.paired)
        assertEquals(CallAudioState.ACTIVE, runtime.snapshot.state)
    }

    @Test
    fun `a wrong code leaves setup open and nothing paired`() {
        ops.pairResult = SelfAdbClient.PairResult.WrongCode
        runtime.start(facts(paired = false))
        settle()
        val results = CopyOnWriteArrayList<SelfAdbClient.PairResult>()
        runtime.pair("000000") { results += it }
        settle()
        assertEquals(listOf<SelfAdbClient.PairResult>(SelfAdbClient.PairResult.WrongCode), results)
        assertEquals(CallAudioState.NEEDS_SETUP, runtime.snapshot.state)
        assertFalse(runtime.snapshot.paired)
        assertTrue(ops.grants.isEmpty())
    }

    @Test
    fun `nothing pairs while the route is stopped`() {
        val results = CopyOnWriteArrayList<SelfAdbClient.PairResult>()
        runtime.pair("123456") { results += it }
        settle()
        assertEquals(listOf<SelfAdbClient.PairResult>(SelfAdbClient.PairResult.Failed(null)), results)
        assertTrue(ops.codes.isEmpty())
    }

    @Test
    fun `after a restart the system's turn-off is undone once, and a refused write drops the permission`() {
        ops.reEnableResult = false
        runtime.start(facts(debuggingOn = false, canWrite = true, afterBoot = true))
        settle()
        assertEquals(1, ops.reEnables)
        val s = runtime.snapshot
        assertFalse(s.canWriteSecureSettings)
        assertEquals(CallAudioState.DISCONNECTED_AFTER_REBOOT, s.state)
        assertEquals(CallAudioCard.DisconnectedAfterReboot, s.card)
    }

    @Test
    fun `a call's audio runs over the helper and its confirmed route feeds the verdict`() {
        // A phone that offers capture but no injection: the call can only ever be one-way.
        ops.outcomes += ops.ready(hello = FakeHelperChannel.HELLO.copy(injectMethods = emptySet()))
        runtime.start(facts())
        settle()
        assertEquals(CallAudioCard.Active, runtime.snapshot.card)
        val routes = CopyOnWriteArrayList<HelperMessage.Started>()
        val sink = object : HelperCallBridge.Sink {
            override fun onDownlink(frame: ShortArray) = Unit
            override fun nextUplink() = ShortArray(320)
            override fun onRoute(started: HelperMessage.Started) {
                routes += started
            }
            override fun onFailed(reason: String) = Unit
        }
        assertTrue(runtime.startCall(sink))
        val channel = ops.channels[0]
        waitUntil("START sent") { channel.sent.any { it is HelperMessage.Start } }
        channel.push(FakeHelperChannel.started(seq = 1, inject = Opened.NOT_REQUESTED))
        waitUntil("the route reported") { routes.isNotEmpty() && loop.pending > 0 }
        settle()
        assertEquals(CallAudioCapability.DownlinkOnly, runtime.snapshot.capability)
        assertEquals(CallAudioCapability.DownlinkOnly, runtime.snapshot.confirmedOutcome)
        assertEquals(CallAudioCard.DownlinkOnly, runtime.snapshot.card)
        runtime.stopCall()
        waitUntil("STOP sent") { channel.sent.any { it === HelperMessage.Stop } }
    }

    @Test
    fun `no call audio is offered before the helper is up`() {
        runtime.start(facts())
        loop.runAll()
        assertFalse(runtime.startCall(object : HelperCallBridge.Sink {
            override fun onDownlink(frame: ShortArray) = Unit
            override fun nextUplink() = ShortArray(320)
            override fun onFailed(reason: String) = Unit
        }))
    }

    @Test
    fun `a kept one-way outcome shows one-way after a restart, not two-way`() {
        ops.outcomes += ops.ready()
        runtime.start(facts(), kept = CallAudioCapability.DownlinkOnly)
        settle()
        assertEquals(CallAudioState.ACTIVE, runtime.snapshot.state)
        assertEquals(CallAudioCard.DownlinkOnly, runtime.snapshot.card)
    }

    @Test
    fun `unpair ends the session, deletes our key and forgets the verdict`() {
        active()
        runtime.unpair()
        settle()
        val s = runtime.snapshot
        assertEquals(CallAudioState.NEEDS_SETUP, s.state)
        assertFalse(s.serving)
        assertEquals(CallAudioCapability.Unknown, s.capability)
        assertEquals(1, ops.forgets)
        waitUntil("the session closed") { ops.connections[0].closes == 1 }
    }

    @Test
    fun `shutdown ends the session and nothing runs until the next start`() {
        active()
        runtime.shutdown()
        settle()
        assertFalse(runtime.snapshot.serving)
        assertEquals(CallAudioState.DEGRADED, runtime.snapshot.state)
        waitUntil("the session closed") { ops.connections[0].closes == 1 }
        runtime.onWifiChanged(false)
        runtime.onWifiChanged(true)
        loop.advance(120_000)
        settle()
        assertEquals(1, ops.grants.size)
    }
}
