package com.example.simcompanion.selfadb.helper

import java.io.IOException

/**
 * One call's audio over the product helper (WS-SELFADB S4): the seam the gateway's media pump plugs into. In the
 * product flavour (S5) a ten-line adapter makes it the app's `CallAudioPort` (16 kHz mono, 20 ms frames, downlink
 * pushed, uplink pulled at the capture's pace — the same contract the lab's `LabMediaPort` meets over the lab helper).
 *
 * **Route choice.** The helper's HELLO lists the routes this Android version offers. [start] tries them in the order
 * [CAPTURE_ORDER] × [INJECT_ORDER] (the interception API first on Android 13+, then the older routes) and takes the
 * first START whose capture **and** injection both opened. If no pair opens both, it falls back to the first route
 * whose capture opened, with injection off, and says so ([Sink.onRoute] gets that START's honest answer: the far end is
 * heard on the iPhone, the iPhone user is not heard in the call). If no capture opens at all, the call has no audio and
 * [Sink.onFailed] says so; nothing is ever reported as working that the helper did not confirm.
 *
 * **Pacing.** The helper captures the downlink in real time, so each 20 ms downlink frame is also the clock for one
 * uplink frame: right after a downlink frame goes to the sink, the sink is asked for the next uplink frame and it is
 * sent for injection (the lab's rule, LabMediaPort). Frames of another size are re-chunked to [frameSamples].
 *
 * Nothing is stored or logged but counts; frames pass through memory only.
 */
class HelperCallBridge(
    private val link: HelperLink,
    private val rate: Int = 16_000,
    private val frameSamples: Int = 320,
    /** Told when the helper link itself ends (the lifecycle's `Lost`), whether or not a call is running. */
    private val onLinkClosed: (FaultCode?, IOException?) -> Unit = { _, _ -> },
) {
    interface Sink {
        /** One [frameSamples]-sample downlink frame (the far end's voice), in capture order. */
        fun onDownlink(frame: ShortArray)

        /** The next uplink frame (the iPhone user's voice) to inject; asked once per downlink frame. */
        fun nextUplink(): ShortArray

        /** The route the helper confirmed for this call (capture open; injection open, failed or not requested). */
        fun onRoute(started: HelperMessage.Started) {}

        /** This call has no audio (no capture opened, capture ended, or the helper link ended). Once per [start]. */
        fun onFailed(reason: String)
    }

    private enum class Phase { IDLE, TRYING, RUNNING }

    private val lock = Any()
    private var sink: Sink? = null
    private var phase = Phase.IDLE
    private var plan: List<Pair<CaptureMethod, InjectMethod?>> = emptyList()
    private var planIndex = 0
    private var captureOnlyIndex = -1
    private var fallingBack = false
    private var runningSeq = -1
    private val pending = ShortArray(frameSamples)
    private var filled = 0

    /** The routes to try, best first, from what the helper offers on this phone. */
    val routePlan: List<Pair<CaptureMethod, InjectMethod?>> = planFor(link.hello)
    private var injecting = false

    @Volatile var downlinkFrames = 0L
        private set
    @Volatile var uplinkFrames = 0L
        private set

    init {
        require(rate in HelperWire.RATES) { "rate" }
        require(frameSamples > 0) { "frame size" }
        link.listen(object : HelperLink.Listener {
            override fun onStarted(started: HelperMessage.Started) = this@HelperCallBridge.onStarted(started)
            override fun onDownlink(pcm: ShortArray) = onCaptured(pcm)
            override fun onStopped(stopped: HelperMessage.Stopped) = this@HelperCallBridge.onStopped(stopped)
            override fun onClosed(fault: FaultCode?, error: IOException?) {
                fail("helper link closed")
                onLinkClosed(fault, error)
            }
        })
    }

    /** Starts this call's audio; false when the phone offers no capture route at all (nothing is sent). */
    fun start(sink: Sink): Boolean {
        synchronized(lock) {
            if (routePlan.isEmpty() || !link.isOpen) return false
            this.sink = sink
            plan = routePlan
            planIndex = 0
            captureOnlyIndex = -1
            fallingBack = false
            runningSeq = -1
            filled = 0
            phase = Phase.TRYING
        }
        return sendStart(routePlan[0])
    }

    /** Stops this call's audio; no sink callback arrives after it returns. The helper keeps running for the next call. */
    fun stop() {
        val wasActive: Boolean
        synchronized(lock) {
            wasActive = phase != Phase.IDLE
            sink = null
            phase = Phase.IDLE
            filled = 0
        }
        if (wasActive) runCatching { link.stop() }
    }

    private fun sendStart(route: Pair<CaptureMethod, InjectMethod?>): Boolean = try {
        link.start(HelperMessage.Start(rate, route.first, route.second, trimBacklog = true))
        true
    } catch (e: IOException) {
        fail("helper link closed")
        false
    }

    private fun onStarted(s: HelperMessage.Started) {
        var next: Pair<CaptureMethod, InjectMethod?>? = null
        synchronized(lock) {
            if (phase != Phase.TRYING) return
            val sk = sink ?: return
            val injectOk = s.inject == Opened.OPEN || s.inject == Opened.NOT_REQUESTED
            when {
                s.audioFlows && (injectOk || fallingBack) -> {
                    phase = Phase.RUNNING
                    runningSeq = s.seq
                    injecting = s.inject == Opened.OPEN
                    sk.onRoute(s)
                    return
                }
                s.audioFlows && captureOnlyIndex < 0 -> captureOnlyIndex = planIndex
            }
            planIndex++
            next = when {
                planIndex < plan.size -> plan[planIndex]
                captureOnlyIndex >= 0 -> {
                    // No route opened both directions: take the first that captured, injection off, and say so.
                    fallingBack = true
                    plan[captureOnlyIndex].first to null
                }
                else -> null
            }
        }
        val n = next
        if (n == null) fail("no capture route opened") else sendStart(n)
    }

    private fun onStopped(s: HelperMessage.Stopped) {
        val ended = synchronized(lock) { phase == Phase.RUNNING && s.seq == runningSeq }
        if (ended) fail(if (s.reason == StopReason.SEND_FAILED) "helper could not send" else "capture ended")
    }

    private fun onCaptured(samples: ShortArray) {
        synchronized(lock) {
            if (phase != Phase.RUNNING) return
            val sk = sink ?: return
            var at = 0
            while (at < samples.size) {
                val n = minOf(samples.size - at, frameSamples - filled)
                System.arraycopy(samples, at, pending, filled, n)
                filled += n
                at += n
                if (filled == frameSamples) {
                    filled = 0
                    sk.onDownlink(pending.copyOf())
                    downlinkFrames++
                    // Pulled even when nothing is injected, so the uplink jitter buffer keeps draining.
                    val up = sk.nextUplink()
                    if (!injecting) continue
                    try {
                        link.sendUplink(up)
                        uplinkFrames++
                    } catch (e: IOException) {
                        // The link is ending; onClosed reports it.
                        return
                    }
                }
            }
        }
    }

    private fun fail(reason: String) {
        val sk: Sink
        synchronized(lock) {
            if (phase == Phase.IDLE) return
            sk = sink ?: return
            sink = null
            phase = Phase.IDLE
        }
        sk.onFailed(reason)
    }

    companion object {
        val CAPTURE_ORDER = listOf(CaptureMethod.INTERCEPT, CaptureMethod.VOICE_DOWNLINK, CaptureMethod.TELEPHONY_RX, CaptureMethod.VOICE_CALL)
        val INJECT_ORDER = listOf(InjectMethod.INTERCEPT, InjectMethod.TELEPHONY_TX)

        fun planFor(hello: HelperMessage.Hello): List<Pair<CaptureMethod, InjectMethod?>> {
            val caps = CAPTURE_ORDER.filter { it in hello.captureMethods }
            val injs = INJECT_ORDER.filter { it in hello.injectMethods }
            return caps.flatMap { c -> if (injs.isEmpty()) listOf(c to null) else injs.map { c to it } }
        }
    }
}
