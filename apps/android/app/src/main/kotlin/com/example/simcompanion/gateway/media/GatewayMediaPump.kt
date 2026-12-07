package com.example.simcompanion.gateway.media

import com.example.simcompanion.core.media.ConcentusOpusDecoder
import com.example.simcompanion.core.media.ConcentusOpusEncoder
import com.example.simcompanion.core.media.FrameTiming
import com.example.simcompanion.core.media.JitterConfig
import com.example.simcompanion.core.media.MediaConstants
import com.example.simcompanion.core.media.MediaReceiver
import com.example.simcompanion.core.media.MediaSender
import com.example.simcompanion.core.media.MediaStream
import com.example.simcompanion.core.media.VoiceDecoder
import com.example.simcompanion.core.media.VoiceEncoder

/**
 * The gateway's media pump (WS-A): downlink PCM from [CallAudioPort] → Opus → MF1 records on [MediaRecordChannel];
 * uplink MF1 records from the channel ([onMediaRecord]) → jitter buffer → Opus → PCM back to the port when it asks
 * ([CallAudioPort.Sink.nextUplink]).
 *
 * [CallMediaController] creates the pump when a call's MEDIA channel is bound, feeds [onMediaRecord] from that channel
 * and calls [stop] when the call, the channel or the port ends; the channel it is given is the controller's send queue
 * (FRAMING.md 7.7). Concentus by default (the 2tell finding: synchronous, no MediaCodec IPC latency);
 * [MediaCodecOpusEncoder]/[MediaCodecOpusDecoder] are alternatives.
 *
 * Timing figures (audio r2 U5), on the stats line every [statsEveryFrames] downlink frames and at the stop:
 * - `encode_us_avg`/`encode_us_max`: the Opus encode of a downlink frame, [nanoTime] around the encoder call;
 * - `capture ...`: the spacing of the downlink frames as they arrive from the port ([FrameTiming] on [clock]), and
 *   `zero_s`, the seconds of downlink (50 frames each) in which every frame was all zeros;
 * - `sendq ...`: the channel's send-queue counters ([MediaRecordChannel.countsLine]).
 *
 * The periodic lines carry the encode and capture figures of their own interval (since the previous periodic line), so
 * a hold-up mid-call shows where it happened and the cold first encode stays in the first interval; the stop line
 * carries them for the whole call (U5 review round 1). The tx, rx and send-queue counters are cumulative on every line.
 *
 * Logs ([log]) carry counts, sequence numbers, loss/late percentages, buffer depth and times only, never samples or
 * payloads.
 */
class GatewayMediaPump(
    private val port: CallAudioPort,
    private val channel: MediaRecordChannel,
    private val clock: MediaClock,
    encoder: VoiceEncoder = ConcentusOpusEncoder(),
    decoder: VoiceDecoder = ConcentusOpusDecoder(),
    jitter: JitterConfig = JitterConfig(),
    private val statsEveryFrames: Int = 250,
    private val log: (String) -> Unit = { android.util.Log.i(TAG, it) },
    private val nanoTime: () -> Long = System::nanoTime,
) {
    enum class State { IDLE, RUNNING, STOPPED }

    private val txLock = Any()
    private val rxLock = Any()
    /** The encode timing, the capture spacing and the all-zero seconds over a span of downlink frames. */
    private class Span(val capture: FrameTiming = FrameTiming()) {
        var encodes = 0L
        var encodeNanos = 0L
        var encodeMaxNanos = 0L
        var zeroSeconds = 0L

        fun encoded(dt: Long) {
            encodes++
            encodeNanos += dt
            if (dt > encodeMaxNanos) encodeMaxNanos = dt
        }

        fun encodeFigures(): String {
            val avgUs = if (encodes == 0L) 0L else encodeNanos / encodes / 1000
            return "encode_us_avg=$avgUs encode_us_max=${encodeMaxNanos / 1000}"
        }

        fun captureFigures(): String = "capture ${capture.logLine()} zero_s=$zeroSeconds"

        /** The next interval: empty, its first gap measured from this one's last arrival. */
        fun next(): Span = Span(capture.next())
    }

    // Under txLock (audio r2 U5): the whole call's figures and the current interval's.
    private val call = Span()
    private var interval = Span()
    private var framesThisSecond = 0
    private var zeroFramesThisSecond = 0

    /** [encoder] with [nanoTime] around each call. */
    private val timedEncoder = object : VoiceEncoder {
        override fun encode(pcm: ShortArray): ByteArray? {
            val t0 = nanoTime()
            val packet = encoder.encode(pcm)
            val dt = nanoTime() - t0
            call.encoded(dt)
            interval.encoded(dt)
            return packet
        }

        override fun release() = encoder.release()
    }
    private val sender = MediaSender(MediaStream.DOWNLINK, timedEncoder)
    private val receiver = MediaReceiver(MediaStream.UPLINK, decoder, jitter)
    @Volatile var state: State = State.IDLE
        private set
    @Volatile var channelDrops = 0L
        private set
    private var downlinkFrames = 0L

    private val sink = object : CallAudioPort.Sink {
        override fun onDownlink(frame: ShortArray) = this@GatewayMediaPump.onDownlink(frame)
        override fun nextUplink(): ShortArray = this@GatewayMediaPump.nextUplink()
        override fun onPortFailed(reason: String) = this@GatewayMediaPump.onPortFailed(reason)
    }

    /** IDLE → RUNNING when the port starts; else STOPPED. Returns whether it runs. */
    fun start(): Boolean {
        synchronized(txLock) {
            check(state == State.IDLE) { "pump already used ($state)" }
            state = State.RUNNING
        }
        if (!port.start(sink)) {
            state = State.STOPPED
            log("media pump: port refused to start")
            return false
        }
        log("media pump: started")
        return true
    }

    /** RUNNING → STOPPED; the port stops first, so no callback runs after this returns. Idempotent. */
    fun stop() {
        val wasRunning = synchronized(txLock) { (state == State.RUNNING).also { state = State.STOPPED } }
        if (!wasRunning) return
        port.stop()
        log("media pump: stopped | ${statsLine()}")
    }

    /** The media channel closed (released, failed, or its control session ended): the pump stops. */
    fun onChannelClosed(reason: String) {
        if (state != State.RUNNING) return
        log("media pump: channel closed reason=$reason")
        stop()
    }

    /**
     * The port failed after it started (audio r2 U2; the port's thread): the pump stops, so nothing more is encoded or
     * played. The controller releases the channel. Logs the fixed reason and the counts only.
     */
    internal fun onPortFailed(reason: String) {
        if (state != State.RUNNING) return
        log("media pump: port failed reason=$reason")
        stop()
    }

    /** A record from the media channel (the channel's thread). Ignored unless RUNNING. */
    fun onMediaRecord(record: ByteArray) {
        if (state != State.RUNNING) return
        val now = clock.nowMs()
        synchronized(rxLock) { receiver.onRecord(record, now) }
    }

    internal fun onDownlink(frame: ShortArray) {
        val record = synchronized(txLock) {
            if (state != State.RUNNING) return
            downlinkFrames++
            arrived(clock.nowMs())
            countZeroSecond(frame)
            sender.frame(frame)
        }
        if (record != null && !channel.send(record)) channelDrops++
        if (downlinkFrames % statsEveryFrames == 0L) log("media pump: ${statsLine(nextInterval = true)}")
    }

    internal fun nextUplink(): ShortArray {
        val now = clock.nowMs()
        return synchronized(rxLock) { receiver.pull(now) }
    }

    /** Under txLock: a downlink frame's arrival, in the call's and the interval's spacing. */
    private fun arrived(nowMs: Long) {
        call.capture.arrival(nowMs)
        interval.capture.arrival(nowMs)
    }

    /** Under txLock: a second of downlink (50 frames) in which every frame was all zeros counts once. */
    private fun countZeroSecond(frame: ShortArray) {
        if (frame.all { it.toInt() == 0 }) zeroFramesThisSecond++
        if (++framesThisSecond < FRAMES_PER_SECOND) return
        if (zeroFramesThisSecond == FRAMES_PER_SECOND) {
            call.zeroSeconds++
            interval.zeroSeconds++
        }
        framesThisSecond = 0 // the next second starts
        zeroFramesThisSecond = 0 // and has no zero frame yet
    }

    /** Counts and times only; the encode and capture figures over the whole call (as on the stop line). */
    fun statsLine(): String = statsLine(nextInterval = false)

    /**
     * Counts and times only. With [nextInterval] (the periodic line) the encode and capture figures are the current
     * interval's, and the next interval starts; else they are the whole call's.
     */
    private fun statsLine(nextInterval: Boolean): String {
        val (tx, capture) = synchronized(txLock) {
            val span = if (nextInterval) interval.also { interval = it.next() } else call
            "${sender.logLine()} channel_drops=$channelDrops ${span.encodeFigures()}" to span.captureFigures()
        }
        val rx = synchronized(rxLock) { receiver.logLine() }
        val sendq = channel.countsLine()?.let { " | $it" } ?: ""
        return "$tx | $capture | $rx$sendq"
    }

    companion object {
        const val TAG = "SC.media"
        /** One second of downlink in 20 ms frames, for `zero_s`. */
        const val FRAMES_PER_SECOND = 1000 / MediaConstants.FRAME_MS
    }
}
