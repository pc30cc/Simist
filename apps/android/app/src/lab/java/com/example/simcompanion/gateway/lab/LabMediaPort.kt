package com.example.simcompanion.gateway.lab

import com.example.simcompanion.core.media.MediaConstants
import com.example.simcompanion.gateway.media.CallAudioPort

/**
 * Glue between WS-M and WS-A (coordinator, 2026-12-04): the lab helper's [LabCallAudioPort] (frames pushed in both
 * directions) as the media pump's [CallAudioPort] (downlink pushed, uplink pulled at the audio device's pace).
 *
 * The helper captures the call downlink in real time, so every 20 ms downlink frame it delivers is also the clock for
 * one uplink frame: right after a downlink frame goes to the pump, the pump is asked for the next uplink frame and that
 * frame is offered to the helper for injection. Frames of another size are re-chunked into
 * [MediaConstants.FRAME_SAMPLES]-sample frames first. A port at another sample rate is refused.
 *
 * A failure the helper reports after [start] (its START opened no capture, or its connection ended:
 * [LabCallAudioPort.onFailed]) reaches the sink once as [CallAudioPort.Sink.onPortFailed] (audio r2 U2); nothing
 * reaches the sink after [stop].
 *
 * Lab flavor only (LAB-001, ADR-0006 R9): it lives in `src/lab`, so the development and production builds never carry
 * it (`scripts/check-lab-isolation.sh`). Frames pass through memory only; nothing is stored or logged but counts.
 */
class LabMediaPort(
    private val lab: LabCallAudioPort,
    private val captureMethod: String = "auto",
    private val injectMethod: String = "auto",
) : CallAudioPort {
    private val lock = Any()
    private var sink: CallAudioPort.Sink? = null
    private val pending = ShortArray(MediaConstants.FRAME_SAMPLES)
    private var filled = 0
    private var failed = false

    /** Downlink frames handed to the pump, and uplink frames offered to the helper (counts only). */
    @Volatile var downlinkFrames = 0L
        private set
    @Volatile var uplinkFrames = 0L
        private set

    override fun start(sink: CallAudioPort.Sink): Boolean {
        if (lab.sampleRate != MediaConstants.SAMPLE_RATE_HZ) return false
        if (lab.state != LabCallAudioPort.State.CONNECTED && lab.state != LabCallAudioPort.State.BRIDGING) return false
        synchronized(lock) {
            this.sink = sink
            filled = 0
            failed = false
        }
        lab.onDownlink = { frame -> onCaptured(frame) }
        lab.onFailed = { reason -> onLabFailed(reason) }
        lab.start(captureMethod, injectMethod)
        return true
    }

    override fun stop() {
        // Under the lock: a callback already running finishes first, and every later one finds no sink.
        synchronized(lock) {
            sink = null
            filled = 0
        }
        lab.onDownlink = null
        lab.onFailed = null
        lab.stop()
    }

    /** Under the lock like [onCaptured]: once per start, and never after [stop] returned. */
    internal fun onLabFailed(reason: String) = synchronized(lock) {
        val s = sink ?: return
        if (failed) return
        failed = true
        s.onPortFailed(reason)
    }

    internal fun onCaptured(samples: ShortArray) = synchronized(lock) {
        val s = sink ?: return
        var at = 0
        while (at < samples.size) {
            val n = minOf(samples.size - at, pending.size - filled)
            System.arraycopy(samples, at, pending, filled, n)
            filled += n
            at += n
            if (filled == pending.size) {
                s.onDownlink(pending.copyOf())
                downlinkFrames++
                lab.offerUplink(s.nextUplink())
                uplinkFrames++
                filled = 0
            }
        }
    }
}
