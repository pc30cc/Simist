// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/core-android/src/main/java/app/twotell/audio/MediaCodecOpus.kt
package com.example.simcompanion.gateway.media

import android.media.MediaCodec
import android.media.MediaCodecList
import android.media.MediaFormat
import com.example.simcompanion.core.media.MediaConstants
import com.example.simcompanion.core.media.VoiceDecoder
import com.example.simcompanion.core.media.VoiceEncoder
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Opus through MediaCodec (Android's Codec2 software Opus), the alternative to Concentus. COMPILED ONLY: never run in
 * this workstream. 2tell-old measured 5–6 ms of IPC per frame and an occasional frame of extra delay, and MediaCodec
 * exposes neither in-band FEC nor the decoder's concealment, so the pump uses Concentus by default.
 */
object MediaCodecOpusSupport {
    fun available(): Boolean = try {
        val list = MediaCodecList(MediaCodecList.REGULAR_CODECS)
        val f = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_OPUS, MediaConstants.SAMPLE_RATE_HZ, MediaConstants.CHANNELS)
        list.findEncoderForFormat(f) != null &&
            list.findDecoderForFormat(f.apply { setByteBuffer("csd-0", ByteBuffer.wrap(opusHead())) }) != null
    } catch (e: Exception) {
        false
    }

    /** RFC 7845 identification header for the decoder's csd-0. */
    fun opusHead(): ByteArray {
        val b = ByteBuffer.allocate(19).order(ByteOrder.LITTLE_ENDIAN)
        b.put("OpusHead".toByteArray(Charsets.US_ASCII)); b.put(1); b.put(MediaConstants.CHANNELS.toByte()); b.putShort(0)
        b.putInt(MediaConstants.SAMPLE_RATE_HZ); b.putShort(0); b.put(0)
        return b.array()
    }

    internal fun le64(v: Long): ByteBuffer = ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN).putLong(v).also { it.flip() }
}

class MediaCodecOpusEncoder(bitrate: Int = MediaConstants.BITRATE_BPS) : VoiceEncoder {
    private val enc = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_OPUS)
    private val info = MediaCodec.BufferInfo()
    private var ptsUs = 0L

    init {
        val f = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_OPUS, MediaConstants.SAMPLE_RATE_HZ, MediaConstants.CHANNELS)
        f.setInteger(MediaFormat.KEY_BIT_RATE, bitrate)
        f.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, MediaConstants.FRAME_SAMPLES * 2 * 4)
        enc.configure(f, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        enc.start()
    }

    /** May return null for the first call(s) while the codec fills its pipeline; the pump counts those as failures. */
    override fun encode(pcm: ShortArray): ByteArray? {
        if (pcm.size != MediaConstants.FRAME_SAMPLES) return null
        val inIdx = enc.dequeueInputBuffer(TIMEOUT_US)
        if (inIdx >= 0) {
            val b = enc.getInputBuffer(inIdx) ?: return null
            b.clear()
            b.order(ByteOrder.LITTLE_ENDIAN).asShortBuffer().put(pcm)
            enc.queueInputBuffer(inIdx, 0, pcm.size * 2, ptsUs, 0)
            ptsUs += MediaConstants.FRAME_MS * 1000L
        }
        var packet: ByteArray? = null
        while (true) {
            val o = enc.dequeueOutputBuffer(info, 0)
            if (o < 0) break
            if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0 && info.size in MediaConstants.MIN_PAYLOAD_BYTES..MediaConstants.MAX_PAYLOAD_BYTES) {
                val b = enc.getOutputBuffer(o)
                if (b != null) {
                    val bytes = ByteArray(info.size)
                    b.position(info.offset); b.get(bytes)
                    packet = bytes
                }
            }
            enc.releaseOutputBuffer(o, false)
        }
        return packet
    }

    override fun release() {
        runCatching { enc.stop() }
        runCatching { enc.release() }
    }

    private companion object { const val TIMEOUT_US = 20_000L }
}

class MediaCodecOpusDecoder : VoiceDecoder {
    private val dec = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_AUDIO_OPUS)
    private val info = MediaCodec.BufferInfo()
    private var ptsUs = 0L
    private var outRate = MediaConstants.SAMPLE_RATE_HZ
    private var last = ShortArray(MediaConstants.FRAME_SAMPLES)
    private var concealRun = 0

    init {
        val f = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_OPUS, MediaConstants.SAMPLE_RATE_HZ, MediaConstants.CHANNELS)
        f.setByteBuffer("csd-0", ByteBuffer.wrap(MediaCodecOpusSupport.opusHead()))
        f.setByteBuffer("csd-1", MediaCodecOpusSupport.le64(0))
        f.setByteBuffer("csd-2", MediaCodecOpusSupport.le64(80_000_000))
        dec.configure(f, null, null, 0)
        dec.start()
    }

    override fun decode(packet: ByteArray): ShortArray? {
        val inIdx = dec.dequeueInputBuffer(TIMEOUT_US)
        if (inIdx >= 0) {
            dec.getInputBuffer(inIdx)?.apply { clear(); put(packet) } ?: return null
            dec.queueInputBuffer(inIdx, 0, packet.size, ptsUs, 0)
            ptsUs += MediaConstants.FRAME_MS * 1000L
        }
        var result: ShortArray? = null
        while (true) {
            val o = dec.dequeueOutputBuffer(info, 0)
            if (o == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                outRate = dec.outputFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                continue
            }
            if (o < 0) break
            if (info.size > 0 && outRate == MediaConstants.SAMPLE_RATE_HZ) {
                val sb = dec.getOutputBuffer(o)?.order(ByteOrder.LITTLE_ENDIAN)
                if (sb != null) {
                    sb.position(info.offset)
                    val s = ShortArray(info.size / 2)
                    sb.asShortBuffer().get(s)
                    if (s.size == MediaConstants.FRAME_SAMPLES) result = s
                }
            }
            dec.releaseOutputBuffer(o, false)
        }
        if (result != null) { last = result; concealRun = 0 }
        return result
    }

    /** MediaCodec has no in-band FEC access: conceal instead. */
    override fun decodeFec(nextPacket: ByteArray): ShortArray? = conceal()

    /** MediaCodec has no PLC entry point: the last frame, faded out over five frames (not libopus's concealment). */
    override fun conceal(): ShortArray {
        concealRun++
        val gain = maxOf(0.0, 1.0 - concealRun / 5.0)
        return ShortArray(last.size) { (last[it] * gain).toInt().toShort() }
    }

    override fun release() {
        runCatching { dec.stop() }
        runCatching { dec.release() }
    }

    private companion object { const val TIMEOUT_US = 20_000L }
}
