package com.example.simcompanion.gateway.media

import android.content.Context
import com.example.simcompanion.core.media.MediaSendQueue
import com.example.simcompanion.core.media.MediaWarmup
import com.example.simcompanion.gateway.telephony.calls.CallSnapshot
import com.example.simcompanion.gateway.telephony.calls.CallState
import com.example.simcompanion.protocol.ChannelEnd
import com.example.simcompanion.protocol.ChannelHandler
import com.example.simcompanion.protocol.L2capChannel
import com.example.simcompanion.protocol.L2capGatewayChannels
import com.example.simcompanion.protocol.LinkClock
import com.example.simcompanion.protocol.LinkTimer
import java.util.concurrent.Executor
import java.util.concurrent.atomic.AtomicBoolean

/** Where the call's audio comes from on this build: the flavor's provider ([FlavorCallAudioPorts]); null when none. */
fun interface CallAudioPortSource {
    fun current(): CallAudioPort?

    /**
     * Calls [listener] (on any thread) when [current] may have changed, until the returned handle is closed (audio r2
     * U2: the lab bridge connected or went). The development provider never changes, so by default nothing is called.
     */
    fun observe(listener: () -> Unit): AutoCloseable = AutoCloseable {}

    /**
     * Runs the flavor's call-audio route while the gateway's link service runs (WS-SELFADB S5-c: the product route
     * connects to its helper only while held); closing the handle releases it. Nothing to run in development or lab.
     */
    fun attach(context: Context): AutoCloseable = AutoCloseable {}

    /** The route's screens for the shell (WS-SELFADB S5-d); null where the flavor has no route to set up. */
    val setupUi: CallAudioSetupUi? get() = null
}

/** Offers one MEDIA channel on the current control session (`L2capGatewayChannels.open(MEDIA, validForMs, handler)`). */
fun interface MediaChannelOpener {
    fun open(validForMs: Int, handler: ChannelHandler): L2capGatewayChannels.OpenResult
}

/** The pump as the controller drives it ([GatewayMediaPump] in the app; a fake in tests). */
interface MediaPump {
    fun start(): Boolean
    fun stop()
    fun onMediaRecord(record: ByteArray)
    fun onChannelClosed(reason: String)
}

/**
 * WS-G glue on the gateway: a call's audio over the authenticated L2CAP MEDIA channel (ADR-0008, FRAMING.md 7).
 *
 * While an authenticated control session is READY ([onSessionReady] .. [onSessionEnded]) and a call has reached ACTIVE
 * ([onCall]; HELD keeps it, the end of every such call ends it), it offers one MEDIA channel, provided the flavor has a
 * [CallAudioPort] ([ports]; never in development builds, so no MEDIA offer is ever made there). When the iPhone binds
 * the channel a [GatewayMediaPump] starts over that port, its records go out with the channel's `send`, the channel's
 * records go to `onMediaRecord`, and its end to `onChannelClosed`. When the call or the session ends the pump stops and
 * the channel is released.
 *
 * At most one media channel. An offer that fails, is declined, expires or whose channel drops is followed by at most
 * one more offer for the same call, after [retryDelayMs]; then nothing until the call ends (no loop). A new control
 * session during the call starts the count again.
 *
 * Every method runs on the link context ([clock]'s thread, the link Handler); the pump's downlink frames arrive on the
 * port's audio thread and go through a [MediaSendQueue] (FRAMING.md 7.7) drained on the link context through [post]:
 * a frame older than 60 ms is dropped before sealing and frames wait while the channel's send backlog is 4 or more, so
 * a Bluetooth hold-up never fills the channel's own queue (whose overflow would close it). Logs carry counts and
 * reasons only, never audio, numbers or keys.
 *
 * Codec warm-up (audio r2 U5): [warmUp] is asked for once, as soon as a call is RINGING_IN, DIALING, CONNECTING or up
 * (ACTIVE, HELD) while the flavor has a call audio port: at the call's state change, or when the port appears
 * ([portsChanged]), and always before a MEDIA offer, never while a media attempt is current (so never while a call's
 * media runs; U5 review round 1). By default that is the process's [MediaWarmup] on its own thread at background
 * priority ([MediaWarmupThread]), never the link Handler. Without a port nothing is asked, so a development build (whose
 * provider never has one) never warms up.
 */
class CallMediaController(
    private val ports: CallAudioPortSource,
    private val clock: LinkClock,
    private val post: (() -> Unit) -> Unit,
    private val newPump: (CallAudioPort, MediaRecordChannel) -> MediaPump = { port, channel ->
        GatewayMediaPump(port, channel, MediaClock { clock.nowMs() }).asMediaPump()
    },
    private val validForMs: Int = OFFER_VALID_MS,
    private val retryDelayMs: Long = RETRY_DELAY_MS,
    private val log: (String) -> Unit = {},
    private val warmUp: () -> Unit = { MediaWarmup.process.request(MediaWarmupThread) { line -> log(line) } },
) {
    private var opener: MediaChannelOpener? = null
    /** Live calls that reached ACTIVE (ids are opaque registry ids, never logged). */
    private val connected = LinkedHashSet<String>()
    /** Live calls whose latest state is one of [WARM_UP_STATES]. */
    private val comingUp = LinkedHashSet<String>()
    private var offers = 0
    private var current: Attempt? = null
    private var retryTimer: LinkTimer? = null
    private var noPortLogged = false
    private var portWatch: AutoCloseable? = null
    private var warmUpAsked = false

    /** Counts for tests and the log. */
    var offersMade = 0
        private set
    var pumpsStarted = 0
        private set

    /** A media channel is offered or bound. */
    val active: Boolean get() = current != null

    /** The bound channel's pump runs. */
    val pumping: Boolean get() = current?.pump != null

    /** An authenticated control session reached READY; [opener] offers channels on it. */
    fun onSessionReady(opener: MediaChannelOpener) {
        if (this.opener != null) onSessionEnded()
        this.opener = opener
        offers = 0
        portWatch = ports.observe { post { portsChanged() } }
        evaluate()
    }

    /**
     * The flavor's call audio port may have changed (the lab bridge connected or went): a call already ACTIVE gets its
     * offer now, not only at its next state change (WS-G open question 4). Link context.
     */
    fun portsChanged() {
        noPortLogged = false
        evaluate() // a port that appeared after ACTIVE (and the warm-up first)
    }

    /**
     * The control session left READY: the pump stops; the channel needs no release (the channel manager ends every
     * channel with SESSION_ENDED).
     */
    fun onSessionEnded() {
        opener = null
        portWatch?.close()
        portWatch = null
        cancelRetry()
        drop(release = false, why = "control session ended")
    }

    /** A call snapshot from the call registry (posted to the link context). */
    fun onCall(s: CallSnapshot) {
        when {
            s.state.ended -> connected -= s.callId
            s.state == CallState.ACTIVE -> connected += s.callId
            else -> {}
        }
        if (s.state in WARM_UP_STATES) comingUp += s.callId else comingUp -= s.callId
        warmUpIfWanted() // at the call's state change
        if (connected.isEmpty()) {
            cancelRetry()
            drop(release = true, why = "call ended")
            offers = 0
            noPortLogged = false
        } else {
            evaluate()
        }
    }

    /**
     * Asks for the codec warm-up once: a call coming up or up, a call audio port, and no media attempt yet (never while
     * a call's media runs). Link context.
     */
    private fun warmUpIfWanted() {
        if (warmUpAsked) return
        if (current != null) return // never while a call's media runs
        if (comingUp.isEmpty() && connected.isEmpty()) return
        if (ports.current() == null) return // no port: never (development builds)
        warmUpAsked = true
        warmUp()
    }

    private fun evaluate() {
        warmUpIfWanted() // before any offer
        val open = opener ?: return
        if (connected.isEmpty() || current != null || retryTimer != null) return
        if (offers >= MAX_OFFERS_PER_CALL) return
        val port = ports.current()
        if (port == null) {
            if (!noPortLogged) log("media: no call audio port on this build: no MEDIA offer")
            noPortLogged = true
            return
        }
        offers++
        offersMade++
        val a = Attempt(port)
        current = a
        when (val r = open.open(validForMs, a)) {
            is L2capGatewayChannels.OpenResult.Offered -> {
                a.channel = r.channel
                log("media: MEDIA offer $offers of $MAX_OFFERS_PER_CALL made")
            }
            is L2capGatewayChannels.OpenResult.Failed -> {
                if (current === a) current = null
                log("media: MEDIA offer $offers of $MAX_OFFERS_PER_CALL not made (${r.reason})")
                scheduleRetry()
            }
        }
    }

    private fun scheduleRetry() {
        if (opener == null || connected.isEmpty()) return
        if (offers >= MAX_OFFERS_PER_CALL) {
            log("media: no more MEDIA offers for this call ($offers made)")
            return
        }
        cancelRetry()
        retryTimer = clock.schedule(retryDelayMs) {
            retryTimer = null
            evaluate()
        }
    }

    private fun cancelRetry() {
        retryTimer?.cancel()
        retryTimer = null
    }

    /** Ends the current attempt on our side: pump first (no frame after), then the channel ([release]). */
    private fun drop(release: Boolean, why: String) {
        val a = current ?: return
        current = null
        a.closed = true
        a.sendQueue.close()
        val p = a.pump
        a.pump = null
        p?.stop()
        if (release) a.channel?.release()
        log("media: media stopped ($why) | ${a.sendQueue.logLine()}")
    }

    private inner class Attempt(source: CallAudioPort) : ChannelHandler {
        /** [source] as the pump sees it: a failure it reports after its start reaches [portFailed] (audio r2 U2). */
        val port: CallAudioPort = object : CallAudioPort {
            override fun start(sink: CallAudioPort.Sink) = source.start(object : CallAudioPort.Sink by sink {
                override fun onPortFailed(reason: String) {
                    sink.onPortFailed(reason) // the pump stops on the port's thread
                    post { portFailed(reason) }
                }
            })

            override fun stop() = source.stop()
        }
        var channel: L2capChannel? = null
        var pump: MediaPump? = null
        @Volatile var closed = false
        val sendQueue = MediaSendQueue()
        /** At most one drain waits on the link context, however long it stalls. */
        private val drainPosted = AtomicBoolean()

        override fun onBound(channel: L2capChannel) {
            if (current !== this || closed) {
                channel.release()
                return
            }
            this.channel = channel
            val p = newPump(port, object : MediaRecordChannel {
                override fun send(record: ByteArray) = sendFromAudioThread(record)
                override fun countsLine() = sendQueue.logLine()
            })
            pump = p
            if (p.start()) {
                pumpsStarted++
                log("media: MEDIA channel bound, pump started")
            } else {
                // The port refused (helper gone, call not bridged): no audio for this attempt; one more offer at most.
                pump = null
                current = null
                closed = true
                channel.release()
                log("media: MEDIA channel bound but the call audio port did not start")
                scheduleRetry()
            }
        }

        /** The port failed after it started (link context): no audio for this attempt; release, one more offer at most. */
        fun portFailed(reason: String) {
            if (current !== this) return
            log("media: call audio port failed ($reason)")
            drop(release = true, why = "call audio port failed")
            scheduleRetry()
        }

        override fun onRecord(channel: L2capChannel, record: ByteArray) {
            if (current === this) pump?.onMediaRecord(record)
        }

        override fun onClosed(channel: L2capChannel, end: ChannelEnd) {
            closed = true
            sendQueue.close()
            val p = pump
            pump = null
            p?.onChannelClosed(end.reasonName)
            if (current !== this) return
            current = null
            log("media: MEDIA channel ended ${end.reasonName}${if (end.byPeer) " by peer" else ""} | ${sendQueue.logLine()}")
            scheduleRetry()
        }

        /**
         * The pump's downlink record, on the port's audio thread: queued (bounded, the oldest dropped) and drained on
         * the link context, where stale records are dropped before sealing (FRAMING.md 7.7).
         */
        fun sendFromAudioThread(record: ByteArray): Boolean {
            if (closed) return false
            if (!sendQueue.offer(record, clock.nowMs())) return false
            if (drainPosted.compareAndSet(false, true)) post {
                drainPosted.set(false)
                val ch = channel
                if (!closed && ch != null) sendQueue.drain(clock.nowMs(), { ch.sendBacklog }) { ch.send(it) }
            }
            return true
        }
    }

    companion object {
        /** An offer's validity (ADR-0008: at most 30 s). */
        const val OFFER_VALID_MS = 10_000
        /** The first offer and one retry per call. */
        const val MAX_OFFERS_PER_CALL = 2
        const val RETRY_DELAY_MS = 2_000L
        /** The call states at which the codec warm-up is asked for (a call coming up, or up). */
        val WARM_UP_STATES = setOf(CallState.RINGING_IN, CallState.DIALING, CallState.CONNECTING, CallState.ACTIVE)
    }
}

/**
 * The codec warm-up's thread (audio r2 U5): a new daemon thread [NAME] per task at background priority, so the warm-up
 * never runs on the calling thread (the link Handler) or competes with a call's audio threads.
 */
object MediaWarmupThread : Executor {
    const val NAME = "media-warmup"

    override fun execute(command: Runnable) = newThread(command).start()

    private fun newThread(command: Runnable) = Thread({ backgroundPriority(); command.run() }, NAME).apply { isDaemon = true }

    private fun backgroundPriority() {
        runCatching { android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_BACKGROUND) }
    }
}

/** [GatewayMediaPump] as the controller's [MediaPump]. */
fun GatewayMediaPump.asMediaPump(): MediaPump = object : MediaPump {
    override fun start() = this@asMediaPump.start()
    override fun stop() = this@asMediaPump.stop()
    override fun onMediaRecord(record: ByteArray) = this@asMediaPump.onMediaRecord(record)
    override fun onChannelClosed(reason: String) = this@asMediaPump.onChannelClosed(reason)
}
