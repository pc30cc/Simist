// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/core/src/main/java/app/twotell/audio/Codecs.kt
package com.example.simcompanion.core.media

import io.github.jaredmdobson.concentus.OpusApplication
import io.github.jaredmdobson.concentus.OpusBandwidth
import io.github.jaredmdobson.concentus.OpusDecoder
import io.github.jaredmdobson.concentus.OpusEncoder
import io.github.jaredmdobson.concentus.OpusSignal

/** Encodes one 20 ms mono PCM16 frame ([MediaConstants.FRAME_SAMPLES] samples) to one Opus packet. */
interface VoiceEncoder {
    /** One packet of 1..[MediaConstants.MAX_PAYLOAD_BYTES] bytes, or null when the codec failed (counted, not sent). */
    fun encode(pcm: ShortArray): ByteArray?
    fun release() {}
}

/** Decodes Opus packets to 20 ms mono PCM16 frames; every call returns exactly one frame or null. */
interface VoiceDecoder {
    fun decode(packet: ByteArray): ShortArray?
    /** Rebuilds the frame before [nextPacket] from its in-band FEC (FRAMING.md 7.5 FEC). */
    fun decodeFec(nextPacket: ByteArray): ShortArray?
    /** Packet-loss concealment for one missing frame. */
    fun conceal(): ShortArray?
    fun release() {}
}

/**
 * Opus through Concentus (a pure-Java port of libopus): synchronous calls, so a frame leaves the moment it is encoded
 * (2tell-old measured MediaCodec adding 5–6 ms of IPC per frame and sometimes a whole frame of delay). Settings are
 * `constants.json` media.opus: VOIP, voice signal, wideband, 32 kbit/s constrained VBR, complexity 5, in-band FEC with
 * 10 % expected loss (2tell-old ran without FEC; we enable it for the jitter buffer's FEC action), no DTX.
 */
class ConcentusOpusEncoder(
    bitrate: Int = MediaConstants.BITRATE_BPS,
    complexity: Int = MediaConstants.COMPLEXITY,
) : VoiceEncoder {
    private val enc = OpusEncoder(MediaConstants.SAMPLE_RATE_HZ, MediaConstants.CHANNELS, OpusApplication.OPUS_APPLICATION_VOIP).apply {
        setBitrate(bitrate)
        setComplexity(complexity)
        setSignalType(OpusSignal.OPUS_SIGNAL_VOICE)
        setMaxBandwidth(OpusBandwidth.OPUS_BANDWIDTH_WIDEBAND)
        setUseVBR(true); setUseConstrainedVBR(true)
        setUseDTX(MediaConstants.DTX)
        setUseInbandFEC(MediaConstants.INBAND_FEC)
        setPacketLossPercent(MediaConstants.EXPECTED_PACKET_LOSS_PERCENT)
    }
    private val out = ByteArray(MediaConstants.MAX_PAYLOAD_BYTES)

    override fun encode(pcm: ShortArray): ByteArray? {
        if (pcm.size != MediaConstants.FRAME_SAMPLES) return null
        return try {
            val n = enc.encode(pcm, 0, pcm.size, out, 0, out.size)
            if (n in MediaConstants.MIN_PAYLOAD_BYTES..MediaConstants.MAX_PAYLOAD_BYTES) out.copyOf(n) else null
        } catch (e: Exception) {
            null
        }
    }
}

class ConcentusOpusDecoder : VoiceDecoder {
    private val dec = OpusDecoder(MediaConstants.SAMPLE_RATE_HZ, MediaConstants.CHANNELS)
    private val frame = MediaConstants.FRAME_SAMPLES

    override fun decode(packet: ByteArray): ShortArray? = try {
        val pcm = ShortArray(MediaConstants.MAX_DECODED_SAMPLES)
        val n = dec.decode(packet, 0, packet.size, pcm, 0, pcm.size, false)
        if (n == frame) pcm.copyOf(n) else null
    } catch (e: Exception) {
        null
    }

    override fun decodeFec(nextPacket: ByteArray): ShortArray? = try {
        val pcm = ShortArray(frame)
        val n = dec.decode(nextPacket, 0, nextPacket.size, pcm, 0, frame, true)
        if (n == frame) pcm else null
    } catch (e: Exception) {
        null
    }

    override fun conceal(): ShortArray? = try {
        val pcm = ShortArray(frame)
        val n = dec.decode(null, 0, 0, pcm, 0, frame, false)
        if (n == frame) pcm else null
    } catch (e: Exception) {
        null
    }
}
