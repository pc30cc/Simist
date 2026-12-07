package com.example.simcompanion.core.media

/**
 * MF1 media frames (packages/protocol/FRAMING.md section 7, PROPOSED): one frame per record on the `media` channel.
 * The record already comes out of the authenticated session; MF1 adds no cryptography. Values mirror
 * constants.json `media` (checked by MediaFrameVectorTest).
 */
object MediaConstants {
    const val VERSION = 1
    const val HEADER_BYTES = 12
    const val MIN_PAYLOAD_BYTES = 1
    const val MAX_PAYLOAD_BYTES = 1275
    const val TIMESTAMP_HZ = 48_000
    const val CODEC_OPUS = 1
    const val FLAG_DISCONTINUITY = 0x01
    const val RESERVED_FLAG_MASK = 0xFE
    const val MAX_SEQUENCE = 0xFFFF
    const val MAX_TIMESTAMP = 0xFFFF_FFFFL

    // Opus profile (media.opus).
    const val SAMPLE_RATE_HZ = 16_000
    const val CHANNELS = 1
    const val FRAME_MS = 20
    const val FRAME_SAMPLES = 320
    const val TICKS_PER_FRAME = 960
    const val BITRATE_BPS = 32_000
    const val COMPLEXITY = 5
    const val INBAND_FEC = true
    const val EXPECTED_PACKET_LOSS_PERCENT = 10
    const val DTX = false
    const val MAX_DECODED_SAMPLES = 1920

    // Sending (media.send, FRAMING.md 7.7).
    const val SEND_MAX_QUEUED_FRAMES = 5
    const val SEND_MAX_AGE_MS = 60L
    const val SEND_MAX_BACKLOG_FRAMES = 4
}

/** `media.streams`: the direction of a stream. */
enum class MediaStream(val wire: Int) {
    /** Gateway → companion: the far end's voice. */
    DOWNLINK(1),
    /** Companion → gateway: the iPhone user's voice. */
    UPLINK(2),
    ;

    companion object {
        fun fromWire(v: Int): MediaStream? = entries.firstOrNull { it.wire == v }
    }
}

/** `media.frame_errors`, in the decoder's check order. */
enum class MediaFrameError { TOO_SHORT, BAD_VERSION, UNKNOWN_CODEC, RESERVED_FLAGS, BAD_STREAM, WRONG_STREAM, EMPTY_PAYLOAD, PAYLOAD_TOO_LONG, LENGTH_MISMATCH }

class MediaFrameException(val error: MediaFrameError) : Exception(error.name)

/** One decoded MF1 frame. `payload` is the Opus packet; it is never logged. */
class MediaFrame(
    val codec: Int,
    val flags: Int,
    val stream: MediaStream,
    val sequence: Int,
    val timestamp: Long,
    val payload: ByteArray,
) {
    val discontinuity: Boolean get() = flags and MediaConstants.FLAG_DISCONTINUITY != 0

    /** Counts only: never the payload bytes (FRAMING.md 7.5, logs). */
    override fun toString(): String = "MediaFrame(stream=$stream, seq=$sequence, ts=$timestamp, flags=$flags, bytes=${payload.size})"

    companion object {
        private val CODECS = setOf(MediaConstants.CODEC_OPUS)

        /** FRAMING.md 7.2: refusals in this order; nothing is produced on a refusal. */
        fun encode(codec: Int, flags: Int, stream: Int, sequence: Int, timestamp: Long, payload: ByteArray): ByteArray {
            require(sequence in 0..MediaConstants.MAX_SEQUENCE) { "sequence out of range" }
            require(timestamp in 0..MediaConstants.MAX_TIMESTAMP) { "timestamp out of range" }
            if (codec !in CODECS) throw MediaFrameException(MediaFrameError.UNKNOWN_CODEC)
            if (flags and MediaConstants.RESERVED_FLAG_MASK != 0 || flags !in 0..0xFF) throw MediaFrameException(MediaFrameError.RESERVED_FLAGS)
            if (MediaStream.fromWire(stream) == null) throw MediaFrameException(MediaFrameError.BAD_STREAM)
            if (payload.size < MediaConstants.MIN_PAYLOAD_BYTES) throw MediaFrameException(MediaFrameError.EMPTY_PAYLOAD)
            if (payload.size > MediaConstants.MAX_PAYLOAD_BYTES) throw MediaFrameException(MediaFrameError.PAYLOAD_TOO_LONG)
            val out = ByteArray(MediaConstants.HEADER_BYTES + payload.size)
            out[0] = MediaConstants.VERSION.toByte()
            out[1] = codec.toByte()
            out[2] = flags.toByte()
            out[3] = stream.toByte()
            out[4] = (sequence ushr 8).toByte()
            out[5] = sequence.toByte()
            out[6] = (timestamp ushr 24).toByte()
            out[7] = (timestamp ushr 16).toByte()
            out[8] = (timestamp ushr 8).toByte()
            out[9] = timestamp.toByte()
            out[10] = (payload.size ushr 8).toByte()
            out[11] = payload.size.toByte()
            payload.copyInto(out, MediaConstants.HEADER_BYTES)
            return out
        }

        fun encode(stream: MediaStream, sequence: Int, timestamp: Long, payload: ByteArray, flags: Int = 0): ByteArray =
            encode(MediaConstants.CODEC_OPUS, flags, stream.wire, sequence, timestamp, payload)

        /** FRAMING.md 7.3: checks in this order; the first failing check is thrown. */
        fun decode(record: ByteArray, expected: MediaStream? = null): MediaFrame {
            if (record.size < MediaConstants.HEADER_BYTES) throw MediaFrameException(MediaFrameError.TOO_SHORT)
            fun u8(i: Int) = record[i].toInt() and 0xFF
            if (u8(0) != MediaConstants.VERSION) throw MediaFrameException(MediaFrameError.BAD_VERSION)
            val codec = u8(1)
            if (codec !in CODECS) throw MediaFrameException(MediaFrameError.UNKNOWN_CODEC)
            val flags = u8(2)
            if (flags and MediaConstants.RESERVED_FLAG_MASK != 0) throw MediaFrameException(MediaFrameError.RESERVED_FLAGS)
            val stream = MediaStream.fromWire(u8(3)) ?: throw MediaFrameException(MediaFrameError.BAD_STREAM)
            if (expected != null && stream != expected) throw MediaFrameException(MediaFrameError.WRONG_STREAM)
            val length = (u8(10) shl 8) or u8(11)
            if (length < MediaConstants.MIN_PAYLOAD_BYTES) throw MediaFrameException(MediaFrameError.EMPTY_PAYLOAD)
            if (length > MediaConstants.MAX_PAYLOAD_BYTES) throw MediaFrameException(MediaFrameError.PAYLOAD_TOO_LONG)
            if (record.size - MediaConstants.HEADER_BYTES != length) throw MediaFrameException(MediaFrameError.LENGTH_MISMATCH)
            val seq = (u8(4) shl 8) or u8(5)
            val ts = (u8(6).toLong() shl 24) or (u8(7).toLong() shl 16) or (u8(8).toLong() shl 8) or u8(9).toLong()
            return MediaFrame(codec, flags, stream, seq, ts, record.copyOfRange(MediaConstants.HEADER_BYTES, record.size))
        }
    }
}
