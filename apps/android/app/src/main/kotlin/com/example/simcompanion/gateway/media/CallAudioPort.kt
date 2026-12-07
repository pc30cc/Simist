package com.example.simcompanion.gateway.media

/**
 * The call's audio on the gateway, as 16-bit PCM in the media.opus format: 16 kHz mono, 20 ms frames of
 * [com.example.simcompanion.core.media.MediaConstants.FRAME_SAMPLES] samples (FRAMING.md 7.4).
 *
 * Implemented only in lab builds, by `LabMediaPort` over the lab helper bridge (WS-M: the shell-uid helper that
 * captures the call downlink and injects the uplink, ADR-0006 / LAB-001). Nothing in this package implements it for a
 * real call; a port that delivers another rate or frame size must convert before calling in.
 */
interface CallAudioPort {
    /** What the pump gives the port while the call runs. Both are called on the port's own audio thread(s). */
    interface Sink {
        /** One 20 ms downlink frame (the far end's voice), in capture order. */
        fun onDownlink(frame: ShortArray)

        /**
         * The next 20 ms uplink frame (the iPhone user's voice) for injection, asked once per frame by the port at its
         * device's pace, so the injection clock drives playout. Silence while the jitter buffer is buffering.
         */
        fun nextUplink(): ShortArray

        /**
         * The port failed after [start] returned true (the lab helper's START opened no capture, or its connection
         * ended): no audio will come. The pump stops and the controller releases the channel (audio r2 U2). [reason]
         * is a fixed phrase, never audio, numbers or names.
         */
        fun onPortFailed(reason: String)
    }

    /** Starts the call audio. Returns false when the port cannot run (helper absent, call not active). */
    fun start(sink: Sink): Boolean

    /** Stops calling [Sink]; after it returns no further callback arrives. */
    fun stop()
}

/**
 * The `MEDIA` channel (ADR-0008, purpose 2) as the pump sees it: one MF1 record per call. The coordinator binds it to
 * the authenticated L2CAP channel (LS1 records) or to LF1 channel `media`; the pump does not know which.
 */
fun interface MediaRecordChannel {
    /** Queues one record; false when the channel is closed or its queue is full (the frame is dropped and counted). */
    fun send(record: ByteArray): Boolean

    /**
     * The counters of the channel's send path for the pump's stats line (audio r2 U5: the controller's MediaSendQueue,
     * FRAMING.md 7.7), or null when it has none. Counts only, never payload bytes.
     */
    fun countsLine(): String? = null
}

/** Monotonic milliseconds (injected; `SystemClock.elapsedRealtime()` on the phone). */
fun interface MediaClock {
    fun nowMs(): Long
}
