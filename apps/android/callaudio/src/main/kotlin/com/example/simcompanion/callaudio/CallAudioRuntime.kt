package com.example.simcompanion.callaudio

import com.example.simcompanion.selfadb.helper.FaultCode
import com.example.simcompanion.selfadb.helper.HelperCallBridge
import com.example.simcompanion.selfadb.helper.HelperLink
import com.example.simcompanion.selfadb.helper.HelperMessage
import com.example.simcompanion.selfadb.service.CallAudioCapability
import com.example.simcompanion.selfadb.service.CallAudioCard
import com.example.simcompanion.selfadb.service.CallAudioLifecycle
import com.example.simcompanion.selfadb.service.CallAudioLifecycle.Effect
import com.example.simcompanion.selfadb.service.CallAudioLifecycle.Event
import com.example.simcompanion.selfadb.service.CallAudioState
import com.example.simcompanion.selfadb.service.CapabilityProbe
import java.io.Closeable
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.Executor

/**
 * Runs the call-audio route (WS-SELFADB S5-c): feeds [CallAudioLifecycle] with what the phone reports, carries out its
 * effects through [RouteOps], and owns the one helper session the lifecycle allows. Pure JVM apart from the seams, so
 * the host tests drive it with a manual [Loop] and executor.
 *
 * **Threads.** Every model change happens on [loop] (one thread, in order); every blocking step ([RouteOps]) runs on
 * [worker] and posts its outcome back. Each connect carries an attempt number: an outcome that arrives after the
 * lifecycle moved on (a Disconnect, a new connect) is closed and dropped, never used.
 *
 * **Honesty.** The state only becomes ACTIVE when the lifecycle accepts the helper's HELLO, the card comes from
 * [CallAudioCard.of] and the capability from [CapabilityProbe] (evidence only, owner D41), and the port is offered only
 * while ACTIVE. Nothing here logs or keeps audio: frames pass between [HelperCallBridge] and the caller's sink.
 */
class CallAudioRuntime(
    private val ops: RouteOps,
    private val loop: Loop,
    private val worker: Executor,
    private val log: (String) -> Unit = {},
) {
    /** The runtime's own thread: tasks run one at a time, in order. */
    interface Loop {
        fun post(task: () -> Unit)
        fun postDelayed(delayMillis: Long, task: () -> Unit)
    }

    /** What the UI and the media controller read. */
    data class Snapshot(
        val state: CallAudioState,
        val card: CallAudioCard,
        val capability: CallAudioCapability,
        /** The best real-call outcome seen (kept across restarts by the caller), or null. */
        val confirmedOutcome: CallAudioCapability?,
        val paired: Boolean,
        val autoReEnable: Boolean,
        val canWriteSecureSettings: Boolean,
        /** A helper is up and a call's audio can start ([startCall]). */
        val serving: Boolean,
    )

    private class Session(val link: HelperLink, val connection: Closeable, var bridge: HelperCallBridge? = null)

    // Loop-thread state.
    private var model = CallAudioLifecycle.Model()
    private val probe = CapabilityProbe()
    private var running = false
    private var attempt = 0
    private var session: Session? = null
    private var pairing = false

    // Read from any thread.
    @Volatile private var bridge: HelperCallBridge? = null
    @Volatile private var callBridge: HelperCallBridge? = null
    @Volatile var snapshot: Snapshot = snapshotOf()
        private set
    private val listeners = CopyOnWriteArrayList<(Snapshot) -> Unit>()

    /** Starts (or restarts) the route from the phone's current facts; [kept] is the outcome kept from an earlier run. */
    fun start(facts: Event.Started, kept: CallAudioCapability? = null) = loop.post {
        running = true
        probe.restore(kept)
        dispatch(facts)
    }

    /** Stops the route: the helper session ends; events and timers are ignored until the next [start]. */
    fun shutdown() = loop.post {
        if (!running) return@post
        run(Effect.Disconnect)
        running = false
        publish()
    }

    fun onDebuggingChanged(on: Boolean) = post(Event.DebuggingChanged(on))
    fun onWifiChanged(connected: Boolean) = post(Event.WifiChanged(connected))
    fun setAutoReEnable(on: Boolean) = post(Event.AutoReEnableChanged(on))

    /** The user unpaired in the app: our key and pin are deleted and setup starts over. */
    fun unpair() = post(Event.PairingLost)

    /**
     * Pairs with the code the user read in Settings. [done] gets the result on the loop thread. Refused (a
     * [SelfAdbClient.PairResult.Failed] without a kind) while the route is stopped, while another pairing runs, or on a
     * phone the helper already called unsupported.
     */
    fun pair(code: String, done: (SelfAdbClient.PairResult) -> Unit) = loop.post {
        if (!running || pairing) return@post done(SelfAdbClient.PairResult.Failed(null))
        dispatch(Event.PairingStarted)
        if (model.state != CallAudioState.PAIRING) return@post done(SelfAdbClient.PairResult.Failed(null))
        pairing = true
        worker.execute {
            val result = runCatching { ops.pair(code) }.getOrElse { SelfAdbClient.PairResult.Failed(null) }
            loop.post {
                pairing = false
                if (running) dispatch(if (result == SelfAdbClient.PairResult.Paired) Event.PairingSucceeded else Event.PairingFailed)
                done(result)
            }
        }
    }

    /** Calls [listener] on the loop thread after every change, until the handle is closed. */
    fun observe(listener: (Snapshot) -> Unit): AutoCloseable {
        listeners += listener
        return AutoCloseable { listeners -= listener }
    }

    /**
     * Starts one call's audio over the running helper (any thread). False when no helper is up, or the phone offers no
     * capture route. The route the helper confirms also feeds the capability verdict.
     */
    fun startCall(sink: HelperCallBridge.Sink): Boolean {
        val b = bridge ?: return false
        val started = b.start(object : HelperCallBridge.Sink {
            override fun onDownlink(frame: ShortArray) = sink.onDownlink(frame)
            override fun nextUplink(): ShortArray = sink.nextUplink()
            override fun onRoute(started: HelperMessage.Started) {
                loop.post {
                    probe.onStarted(started)
                    publish()
                }
                sink.onRoute(started)
            }
            override fun onFailed(reason: String) = sink.onFailed(reason)
        })
        if (started) callBridge = b
        return started
    }

    /** Stops the call's audio (any thread); no sink callback arrives after it returns. The helper keeps running. */
    fun stopCall() {
        callBridge?.stop()
        callBridge = null
    }

    private fun post(e: Event) = loop.post { if (running) dispatch(e) }

    private fun dispatch(e: Event) {
        val (next, effects) = CallAudioLifecycle.reduce(model, e)
        model = next
        effects.forEach(::run)
        publish()
    }

    private fun run(effect: Effect) {
        when (effect) {
            Effect.Connect -> connect()
            Effect.Disconnect -> {
                attempt++
                closeSession()
            }
            Effect.ReEnableDebugging -> worker.execute {
                val ok = runCatching { ops.reEnableDebugging() }.getOrDefault(false)
                if (!ok) post(Event.ReEnableFailed)
            }
            is Effect.StartTimer -> loop.postDelayed(effect.delayMillis) { if (running) dispatch(Event.Timer(effect.token)) }
            Effect.ForgetPairing -> {
                probe.reset()
                worker.execute { runCatching { ops.forgetPairing() } }
            }
        }
    }

    private fun connect() {
        val mine = ++attempt
        // Grant only when the user's automatic switch is on and the app does not already hold the permission.
        val grant = model.autoReEnable && !model.canWriteSecureSettings
        worker.execute {
            val outcome = runCatching { ops.connect(grant) }.getOrElse { RouteOps.Connected.Failed("connect threw") }
            loop.post { onConnected(mine, outcome) }
        }
    }

    private fun onConnected(mine: Int, outcome: RouteOps.Connected) {
        if (!running || mine != attempt) {
            // The lifecycle moved on while this attempt ran: never use its session. A grant it made is still a fact.
            if (outcome is RouteOps.Connected.Ready) {
                closeLater(Session(outcome.link, outcome.connection))
                if (outcome.granted && running) dispatch(Event.SecureSettingsGranted)
            }
            return
        }
        when (outcome) {
            is RouteOps.Connected.Ready -> {
                val s = Session(outcome.link, outcome.connection)
                session = s
                // The bridge starts the link's reader; a close it reports is handled on the loop, after this task.
                s.bridge = HelperCallBridge(outcome.link, onLinkClosed = { fault, _ -> loop.post { onLinkClosed(s, fault) } })
                probe.onHello(outcome.link.hello)
                dispatch(Event.HelperReady)
                if (outcome.granted) dispatch(Event.SecureSettingsGranted)
            }
            RouteOps.Connected.PairingLost -> dispatch(Event.PairingLost)
            RouteOps.Connected.Unsupported -> {
                probe.onFault(FaultCode.UNSUPPORTED_SDK)
                dispatch(Event.HelperUnsupported)
            }
            is RouteOps.Connected.Failed -> {
                log("call audio: connect failed (${outcome.reason})")
                dispatch(Event.ConnectFailed)
            }
        }
    }

    private fun onLinkClosed(s: Session, fault: FaultCode?) {
        if (session !== s) return
        closeSession()
        if (!running) return
        if (fault == FaultCode.UNSUPPORTED_SDK) {
            probe.onFault(fault)
            dispatch(Event.HelperUnsupported)
        } else {
            dispatch(Event.Lost)
        }
    }

    private fun closeSession() {
        val s = session ?: return
        session = null
        closeLater(s)
    }

    private fun closeLater(s: Session) {
        if (bridge === s.bridge) bridge = null
        if (callBridge === s.bridge) callBridge = null
        worker.execute {
            s.bridge?.let { runCatching { it.stop() } }
            runCatching { s.link.close() }
            runCatching { s.connection.close() }
        }
    }

    private fun publish() {
        bridge = session?.bridge?.takeIf { running && model.state == CallAudioState.ACTIVE }
        val next = snapshotOf()
        if (next == snapshot) return
        snapshot = next
        listeners.forEach { it(next) }
    }

    private fun snapshotOf(): Snapshot {
        val capability = probe.capability
        // Stopped (nothing holds the route): not connected, whatever the model said last; an unsupported phone stays so.
        val state = when {
            running || model.state == CallAudioState.NOT_SUPPORTED -> model.state
            model.paired -> CallAudioState.DEGRADED
            else -> CallAudioState.NEEDS_SETUP
        }
        return Snapshot(
            state = state,
            card = CallAudioCard.of(state, capability),
            capability = capability,
            confirmedOutcome = probe.confirmedOutcome,
            paired = model.paired,
            autoReEnable = model.autoReEnable,
            canWriteSecureSettings = model.canWriteSecureSettings,
            serving = bridge != null,
        )
    }
}
