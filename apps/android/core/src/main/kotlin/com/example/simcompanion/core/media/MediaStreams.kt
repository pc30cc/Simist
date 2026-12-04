package com.example.simcompanion.core.media

/**
 * Sending side of one media stream: 20 ms PCM frames in, MF1 records out (FRAMING.md 7.2). The first frame after
 * construction or [restart] carries DISCONTINUITY. Sequence and timestamp advance for every frame offered, also when
 * the encoder fails, so the receiver conceals the gap instead of mistiming the next frame. Not thread safe.
 */
class MediaSender(
    private val stream: MediaStream,
    private val encoder: VoiceEncoder,
    initialSequence: Int = 0,
    initialTimestamp: Long = 0,
) {
    private var sequence = initialSequence and MediaConstants.MAX_SEQUENCE
    private var timestamp = initialTimestamp and MediaConstants.MAX_TIMESTAMP
    private var discontinuity = true
    var sent = 0L; private set
    var encodeFailures = 0L; private set
    var badFrames = 0L; private set

    /** One MF1 record for [pcm] ([MediaConstants.FRAME_SAMPLES] samples), or null (counted). */
    fun frame(pcm: ShortArray): ByteArray? {
        if (pcm.size != MediaConstants.FRAME_SAMPLES) { badFrames++; return null }
        val seq = sequence
        val ts = timestamp
        sequence = (sequence + 1) and MediaConstants.MAX_SEQUENCE
        timestamp = (timestamp + MediaConstants.TICKS_PER_FRAME) and MediaConstants.MAX_TIMESTAMP
        val packet = encoder.encode(pcm)
        if (packet == null) { encodeFailures++; return null }
        val flags = if (discontinuity) MediaConstants.FLAG_DISCONTINUITY else 0
        discontinuity = false
        sent++
        return MediaFrame.encode(stream, seq, ts, packet, flags)
    }

    /** The next frame starts a new stream for the receiver (after a pause or a channel change). */
    fun restart() { discontinuity = true }

    fun logLine(): String = "tx stream=$stream sent=$sent encode_fail=$encodeFailures bad_frames=$badFrames next_seq=$sequence"
}

/**
 * Receiving side of one media stream: MF1 records in (any thread the owner serialises), one 20 ms PCM frame out per
 * playout tick. Invalid records are counted per [MediaFrameError] and dropped; they never end the channel.
 */
class MediaReceiver(
    private val expected: MediaStream,
    private val decoder: VoiceDecoder,
    config: JitterConfig = JitterConfig(),
) {
    private val jitter = JitterBuffer<MediaFrame>(config)
    private val frameErrors = IntArray(MediaFrameError.entries.size)
    var decodeFailures = 0L; private set
    var lastAction: PullAction = PullAction.BUFFERING; private set

    fun onRecord(record: ByteArray, nowMs: Long): PushResult? {
        val frame = try {
            MediaFrame.decode(record, expected)
        } catch (e: MediaFrameException) {
            frameErrors[e.error.ordinal]++
            return null
        }
        return jitter.push(frame.sequence, frame.timestamp, frame.flags, frame, nowMs)
    }

    /** Exactly [MediaConstants.FRAME_SAMPLES] samples; silence while buffering or when the decoder fails. */
    fun pull(nowMs: Long): ShortArray {
        val d = jitter.pull(nowMs)
        lastAction = d.action
        val pcm = when (d.action) {
            PullAction.BUFFERING -> null
            PullAction.PLAY -> decoder.decode(d.frame!!.payload)
            PullAction.FEC -> decoder.decodeFec(d.frame!!.payload) ?: decoder.conceal()
            PullAction.PLC, PullAction.STRETCH -> decoder.conceal()
        }
        if (pcm == null && d.action != PullAction.BUFFERING) decodeFailures++
        return pcm?.takeIf { it.size == MediaConstants.FRAME_SAMPLES } ?: ShortArray(MediaConstants.FRAME_SAMPLES)
    }

    fun stats(): JitterStats = jitter.stats()
    fun frameErrorCount(e: MediaFrameError): Int = frameErrors[e.ordinal]

    /** Counts only (FRAMING.md 7.5): never samples or payload bytes. */
    fun logLine(): String {
        val errs = MediaFrameError.entries.filter { frameErrors[it.ordinal] > 0 }.joinToString(",") { "${it.name}=${frameErrors[it.ordinal]}" }
        return "rx stream=$expected ${jitter.stats().logLine()} decode_fail=$decodeFailures frame_errors=[${errs}]"
    }

    fun reset() = jitter.clear()
}
