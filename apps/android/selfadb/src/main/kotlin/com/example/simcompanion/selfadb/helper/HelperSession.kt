package com.example.simcompanion.selfadb.helper

import java.io.IOException
import java.io.InputStream
import java.io.OutputStream

/**
 * What the helper needs from the phone's audio stack. The Android implementation (module `:prodhelper`) opens the
 * call-audio AudioRecord/AudioTrack routes as the shell uid; the host tests use a synthetic one. Keeping the session
 * logic here, pure, means the protocol the app relies on is the one the tests run.
 */
interface HelperAudio {
    val sdk: Int
    val captureMethods: Set<CaptureMethod>
    val injectMethods: Set<InjectMethod>

    /** Opens and starts a downlink capture; throws on failure (the kind is reported, never the message). */
    fun openCapture(method: CaptureMethod, rate: Int): Capture

    /** Opens and starts an uplink injection; throws on failure. */
    fun openInject(method: InjectMethod, rate: Int): Inject

    interface Capture {
        /** Blocking read of up to `buf.size` samples; <= 0 when the capture ended. */
        fun read(buf: ShortArray): Int

        /** Discards up to [max] already-buffered samples without blocking; returns how many (stale audio at open). */
        fun drain(max: Int): Int = 0
        fun stop()
    }

    interface Inject {
        fun write(buf: ShortArray, n: Int)

        /** Whether the track is routed to the call's uplink device; null when unknown. */
        fun routedToCall(): Boolean?
        fun stop()
    }
}

/**
 * The helper side of [HelperWire]: sends HELLO, then serves START/STOP/UP/PING/BYE from [input] until BYE or end of
 * stream, while one capture thread per START sends DOWN frames. Returns the process exit code. All audio stops before
 * it returns, whatever ended the session. Nothing is logged with audio; [log] gets events and counts only.
 */
class HelperSession(
    private val input: InputStream,
    private val output: OutputStream,
    private val audio: HelperAudio,
    private val uid: Int,
    private val pid: Int,
    private val log: (String) -> Unit = {},
    private val startThread: (String, () -> Unit) -> Thread = { name, body -> Thread(body, name).apply { isDaemon = true; start() } },
) {
    private val lock = Any()
    private val sendLock = Any()
    private var capture: HelperAudio.Capture? = null
    private var inject: HelperAudio.Inject? = null
    private var seq = 0
    @Volatile private var runningSeq = 0
    @Volatile private var outputBroken = false

    fun run(): Int {
        if (audio.sdk < MIN_SDK) {
            send(HelperMessage.Fault(FaultCode.UNSUPPORTED_SDK))
            log("unsupported sdk ${audio.sdk}")
            return EXIT_UNSUPPORTED
        }
        send(HelperMessage.Hello(HelperWire.PROTOCOL_VERSION, audio.sdk, uid, pid, audio.captureMethods, audio.injectMethods))
        try {
            while (true) {
                val m = try {
                    HelperWire.read(input)
                } catch (e: HelperProtocolException) {
                    log("protocol error: ${e.message}")
                    send(HelperMessage.Fault(FaultCode.PROTOCOL))
                    return EXIT_PROTOCOL
                } ?: run {
                    log("stdin closed")
                    return EXIT_OK
                }
                when (m) {
                    is HelperMessage.Start -> start(m)
                    is HelperMessage.Stop -> stop(StopReason.REQUESTED)
                    is HelperMessage.Up -> synchronized(lock) { inject }?.let { inj ->
                        try {
                            inj.write(m.pcm, m.pcm.size)
                        } catch (e: Exception) {
                            log("inject write failed: ${ErrorKind.classify(e)}")
                        }
                    }
                    is HelperMessage.Ping -> send(HelperMessage.Pong(m.nonce))
                    is HelperMessage.Bye -> {
                        log("bye")
                        return EXIT_OK
                    }
                    else -> {
                        log("unexpected frame type ${m.type}")
                        send(HelperMessage.Fault(FaultCode.PROTOCOL))
                        return EXIT_PROTOCOL
                    }
                }
            }
        } catch (e: IOException) {
            log("stdin failed: ${e.javaClass.simpleName}")
            return EXIT_OK
        } finally {
            stop(null)
        }
    }

    private fun start(req: HelperMessage.Start) {
        val thisSeq: Int
        val cap: HelperAudio.Capture?
        synchronized(lock) {
            stopLocked(StopReason.REPLACED)
            thisSeq = ++seq
            val capRes = runCatching { audio.openCapture(req.capture, req.rate) }
            val injRes = req.inject?.let { m -> runCatching { audio.openInject(m, req.rate) } }
            cap = capRes.getOrNull()
            val inj = injRes?.getOrNull()
            capture = cap
            inject = inj
            runningSeq = if (cap != null) thisSeq else 0
            val routed = inj?.let { runCatching { it.routedToCall() }.getOrNull() }
            send(
                HelperMessage.Started(
                    seq = thisSeq,
                    rate = req.rate,
                    capture = if (cap != null) Opened.OPEN else Opened.FAILED,
                    captureError = capRes.exceptionOrNull()?.let { ErrorKind.classify(it) } ?: ErrorKind.NONE,
                    inject = when { injRes == null -> Opened.NOT_REQUESTED; inj != null -> Opened.OPEN; else -> Opened.FAILED },
                    injectError = injRes?.exceptionOrNull()?.let { ErrorKind.classify(it) } ?: ErrorKind.NONE,
                    routedToCall = routed,
                ),
            )
            log("start seq=$thisSeq rate=${req.rate} capture=${req.capture}:${cap != null} inject=${req.inject}:${inj != null}")
        }
        if (cap != null) {
            // Audio captured while the inject side was opening is stale: drop up to [STALE_DRAIN_MS] of it first.
            if (req.trimBacklog) runCatching { cap.drain(req.rate * STALE_DRAIN_MS / 1000) }
            startThread(DOWNLINK_THREAD) { downlink(cap, thisSeq, req.rate) }
        }
    }

    private fun downlink(cap: HelperAudio.Capture, thisSeq: Int, rate: Int) {
        val frame = ShortArray(rate / 50) // 20 ms
        var reason = StopReason.CAPTURE_ENDED
        while (runningSeq == thisSeq) {
            val n = try { cap.read(frame) } catch (e: Exception) { -1 }
            if (n <= 0 || runningSeq != thisSeq) break
            if (!send(HelperMessage.Down(if (n == frame.size) frame.copyOf() else frame.copyOf(n)))) {
                reason = StopReason.SEND_FAILED
                break
            }
        }
        synchronized(lock) {
            if (runningSeq == thisSeq) {
                // The capture ended on its own (or the app stopped reading): release both directions and say so.
                stopLocked(reason)
            }
        }
    }

    private fun stop(reason: StopReason?) = synchronized(lock) { stopLocked(reason) }

    /** Releases capture and injection; reports STOPPED for a running START unless [reason] is null (session end). */
    private fun stopLocked(reason: StopReason?) {
        val wasSeq = runningSeq
        val hadAudio = capture != null || inject != null
        runningSeq = 0
        runCatching { capture?.stop() }
        runCatching { inject?.stop() }
        capture = null
        inject = null
        if (hadAudio && reason != null && wasSeq != 0) send(HelperMessage.Stopped(wasSeq, reason))
    }

    /** Sends one frame; false once stdout is broken (the app is gone), after which nothing more is attempted. */
    private fun send(m: HelperMessage): Boolean = synchronized(sendLock) {
        if (outputBroken) return false
        try {
            HelperWire.write(output, m)
            true
        } catch (e: IOException) {
            outputBroken = true
            false
        }
    }

    companion object {
        /** Below Android 11 there is no call-audio capture route for the shell uid (LAB-001 CallAudio). */
        const val MIN_SDK = 30
        const val STALE_DRAIN_MS = 1000
        const val DOWNLINK_THREAD = "callaudio-downlink"
        const val EXIT_OK = 0
        const val EXIT_PROTOCOL = 3
        const val EXIT_UNSUPPORTED = 4
    }
}
