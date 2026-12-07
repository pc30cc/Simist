package com.example.simcompanion.core.media

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.DynamicTest
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.TestFactory
import org.junit.jupiter.api.assertThrows
import java.io.File

internal fun hex(s: String): ByteArray = ByteArray(s.length / 2) { s.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
internal fun ByteArray.hex(): String = joinToString("") { "%02x".format(it) }
internal val mediaVectors: JsonObject by lazy {
    Json.parseToJsonElement(File(System.getProperty("simcompanion.vectorsRoot"), "media/media-v1.json").readText()).jsonObject
}
internal val mediaConstants: JsonObject by lazy {
    Json.parseToJsonElement(File(System.getProperty("simcompanion.protocolRoot"), "constants.json").readText())
        .jsonObject["media"]!!.jsonObject
}

/** MF1 encode/decode vectors (packages/test-vectors/media/media-v1.json, Python reference) and constants parity. */
class MediaFrameVectorTest {
    private fun JsonObject.str(k: String) = this[k]!!.jsonPrimitive.content
    private fun JsonObject.num(k: String) = this[k]!!.jsonPrimitive.int

    @Test
    fun constantsMatchConstantsJson() {
        val m = mediaConstants
        assertEquals("MF1", m.str("frame_format"))
        assertEquals("big", m.str("byte_order"))
        assertEquals(m.num("version"), MediaConstants.VERSION)
        assertEquals(m.num("header_bytes"), MediaConstants.HEADER_BYTES)
        assertEquals(m.num("min_payload_bytes"), MediaConstants.MIN_PAYLOAD_BYTES)
        assertEquals(m.num("max_payload_bytes"), MediaConstants.MAX_PAYLOAD_BYTES)
        assertEquals(m.num("timestamp_hz"), MediaConstants.TIMESTAMP_HZ)
        assertEquals(mapOf("opus" to MediaConstants.CODEC_OPUS), m["codecs"]!!.jsonObject.mapValues { it.value.jsonPrimitive.int })
        assertEquals(MediaStream.entries.associate { it.name.lowercase() to it.wire }, m["streams"]!!.jsonObject.mapValues { it.value.jsonPrimitive.int })
        assertEquals(m.num("flag_discontinuity"), MediaConstants.FLAG_DISCONTINUITY)
        assertEquals(m.num("reserved_flag_mask"), MediaConstants.RESERVED_FLAG_MASK)
        assertEquals(MediaFrameError.entries.map { it.name }, m["frame_errors"]!!.jsonArray.map { it.jsonPrimitive.content })
        assertEquals(PushResult.entries.map { it.name }, m["push_results"]!!.jsonArray.map { it.jsonPrimitive.content })
        assertEquals(PullAction.entries.map { it.name }, m["pull_actions"]!!.jsonArray.map { it.jsonPrimitive.content })
        val o = m["opus"]!!.jsonObject
        assertEquals(o.num("sample_rate_hz"), MediaConstants.SAMPLE_RATE_HZ)
        assertEquals(o.num("channels"), MediaConstants.CHANNELS)
        assertEquals(o.num("frame_ms"), MediaConstants.FRAME_MS)
        assertEquals(o.num("frame_samples"), MediaConstants.FRAME_SAMPLES)
        assertEquals(o.num("timestamp_ticks_per_frame"), MediaConstants.TICKS_PER_FRAME)
        assertEquals("VOIP", o.str("application"))
        assertEquals(o.num("bitrate_bps"), MediaConstants.BITRATE_BPS)
        assertEquals(o.num("complexity"), MediaConstants.COMPLEXITY)
        assertEquals(o["inband_fec"]!!.jsonPrimitive.boolean, MediaConstants.INBAND_FEC)
        assertEquals(o.num("expected_packet_loss_percent"), MediaConstants.EXPECTED_PACKET_LOSS_PERCENT)
        assertEquals(o["dtx"]!!.jsonPrimitive.boolean, MediaConstants.DTX)
        assertEquals(o.num("max_decoded_samples"), MediaConstants.MAX_DECODED_SAMPLES)
        val j = m["jitter"]!!.jsonObject
        val c = JitterConfig()
        assertEquals(j.num("initial_target_frames"), c.initialTargetFrames)
        assertEquals(j.num("min_target_frames"), c.minTargetFrames)
        assertEquals(j.num("max_target_frames"), c.maxTargetFrames)
        assertEquals(j.num("capacity_frames"), c.capacityFrames)
        assertEquals(j.num("max_conceal_frames"), c.maxConcealFrames)
        assertEquals(j.num("drift_slack_frames"), c.driftSlackFrames)
        assertEquals(j.num("drift_window_pulls"), c.driftWindowPulls)
        assertEquals(j.num("shrink_after_pulls"), c.shrinkAfterPulls)
        val send = m["send"]!!.jsonObject
        assertEquals(setOf("\$comment", "max_queued_frames", "max_age_ms", "max_backlog_frames"), send.keys)
        assertEquals(send.num("max_queued_frames"), MediaConstants.SEND_MAX_QUEUED_FRAMES)
        assertEquals(send["max_age_ms"]!!.jsonPrimitive.long, MediaConstants.SEND_MAX_AGE_MS)
        assertEquals(send.num("max_backlog_frames"), MediaConstants.SEND_MAX_BACKLOG_FRAMES)
        // The vector file was generated from these same constants.
        assertEquals(m, mediaVectors["constants"]!!.jsonObject["media"])
    }

    @TestFactory
    fun encodeVectors(): List<DynamicTest> = mediaVectors["encode"]!!.jsonArray.map { it.jsonObject }.map { c ->
        DynamicTest.dynamicTest(c.str("id")) {
            val run = {
                MediaFrame.encode(c.num("codec"), c.num("flags"), c.num("stream"), c.num("seq"), c["ts"]!!.jsonPrimitive.long, hex(c.str("payload")))
            }
            if (c.containsKey("error")) {
                assertEquals(c.str("error"), assertThrows<MediaFrameException> { run() }.error.name)
            } else {
                assertEquals(c.str("record"), run().hex())
            }
        }
    }

    @TestFactory
    fun decodeVectors(): List<DynamicTest> = mediaVectors["decode"]!!.jsonArray.map { it.jsonObject }.map { c ->
        DynamicTest.dynamicTest(c.str("id")) {
            val expected = c["expected_stream"].takeUnless { it == null || it is JsonNull }?.jsonPrimitive?.int?.let { MediaStream.fromWire(it)!! }
            val record = hex(c.str("record"))
            if (c.containsKey("error")) {
                assertEquals(c.str("error"), assertThrows<MediaFrameException> { MediaFrame.decode(record, expected) }.error.name)
            } else {
                val f = MediaFrame.decode(record, expected)
                val e = c["frame"]!!.jsonObject
                assertEquals(e.num("codec"), f.codec)
                assertEquals(e.num("flags"), f.flags)
                assertEquals(e.num("stream"), f.stream.wire)
                assertEquals(e.num("seq"), f.sequence)
                assertEquals(e["ts"]!!.jsonPrimitive.long, f.timestamp)
                assertArrayEquals(hex(e.str("payload")), f.payload)
                // Round trip: a valid frame re-encodes to the same record (MF1 has one encoding).
                assertArrayEquals(record, MediaFrame.encode(f.codec, f.flags, f.stream.wire, f.sequence, f.timestamp, f.payload))
            }
        }
    }

    @Test
    fun argumentChecks() {
        assertThrows<IllegalArgumentException> { MediaFrame.encode(MediaStream.UPLINK, 65536, 0, byteArrayOf(1)) }
        assertThrows<IllegalArgumentException> { MediaFrame.encode(MediaStream.UPLINK, -1, 0, byteArrayOf(1)) }
        assertThrows<IllegalArgumentException> { MediaFrame.encode(MediaStream.UPLINK, 0, 1L shl 32, byteArrayOf(1)) }
        assertThrows<IllegalArgumentException> { MediaFrame.encode(MediaStream.UPLINK, 0, -1, byteArrayOf(1)) }
    }

    @Test
    fun toStringNeverShowsPayload() {
        val f = MediaFrame.decode(MediaFrame.encode(MediaStream.DOWNLINK, 7, 960, byteArrayOf(0x5A, 0x5A, 0x5A)))
        assertTrue("5a" !in f.toString().lowercase() && "90" !in f.toString(), f.toString())
    }

    /** Every truncation and every single-byte header change of a valid record is refused or decodes to a valid frame. */
    @Test
    fun mutatedRecordsNeverThrowOtherExceptions() {
        val good = MediaFrame.encode(MediaStream.DOWNLINK, 0x1234, 0x89ABCDEF, ByteArray(40) { (it * 7).toByte() })
        for (len in 0..good.size + 2) {
            val r = good.copyOf(len)
            runCatching { MediaFrame.decode(r) }.exceptionOrNull()?.let { assertTrue(it is MediaFrameException, it.toString()) }
        }
        for (i in 0 until MediaConstants.HEADER_BYTES) for (v in 0..255) {
            val r = good.copyOf(); r[i] = v.toByte()
            runCatching { MediaFrame.decode(r) }.exceptionOrNull()?.let { assertTrue(it is MediaFrameException, it.toString()) }
        }
    }
}
