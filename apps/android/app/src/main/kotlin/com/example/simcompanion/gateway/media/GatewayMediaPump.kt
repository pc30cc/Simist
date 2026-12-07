package com.example.simcompanion.gateway.media

import com.example.simcompanion.core.media.ConcentusOpusDecoder
import com.example.simcompanion.core.media.ConcentusOpusEncoder
import com.example.simcompanion.core.media.JitterConfig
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
 * Not wired to a transport or to a call: the coordinator creates the pump when a call's MEDIA channel is bound, feeds
 * [onMediaRecord] from that channel and calls [stop] when the call or the channel ends. Concentus by default (the 2tell
 * finding: synchronous, no MediaCodec IPC latency); [MediaCodecOpusEncoder]/[MediaCodecOpusDecoder] are alternatives.
 *
 * Logs ([log]) carry counts, sequence numbers, loss/late percentages and buffer depth only, never samples or payloads.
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
) {
    enum class State { IDLE, RUNNING, STOPPED }

    private val txLock = Any()
    private val rxLock = Any()
    private val sender = MediaSender(MediaStream.DOWNLINK, encoder)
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
            sender.frame(frame)
        }
        if (record != null && !channel.send(record)) channelDrops++
        if (downlinkFrames % statsEveryFrames == 0L) log("media pump: ${statsLine()}")
    }

    internal fun nextUplink(): ShortArray {
        val now = clock.nowMs()
        return synchronized(rxLock) { receiver.pull(now) }
    }

    /** Counts only. */
    fun statsLine(): String {
        val tx = synchronized(txLock) { sender.logLine() }
        val rx = synchronized(rxLock) { receiver.logLine() }
        return "$tx channel_drops=$channelDrops | $rx"
    }

    companion object {
        const val TAG = "SC.media"
    }
}
