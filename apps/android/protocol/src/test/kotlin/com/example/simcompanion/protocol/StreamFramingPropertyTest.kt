package com.example.simcompanion.protocol

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import kotlin.random.Random

/**
 * LS1 properties beyond the shared vectors (FRAMING.md 5.3): any chunking decodes like one chunk, including the limit
 * switch, and random garbage never crashes the decoder nor makes it buffer more than 4 + limit bytes. Fixed seeds.
 */
class StreamFramingPropertyTest {

    /** Decodes [chunks]; the limit switches after [handshakeRecords] records. Returns the event list. */
    private fun decode(chunks: List<ByteArray>, handshakeRecords: Int?, end: Boolean = true): List<String> {
        val d = StreamDeframer()
        val out = mutableListOf<String>()
        var n = 0
        if (handshakeRecords == 0) d.handshakeFinished()
        for (c in chunks) {
            val e = d.feed(c) { r ->
                out += r.joinToString("") { "%02x".format(it) }
                if (++n == handshakeRecords) d.handshakeFinished()
            }
            assertTrue(d.bufferedCapacity <= L2capConstants.LENGTH_PREFIX_BYTES + d.limit)
            if (e != null) out += "error:$e"
        }
        if (end) (d.end()?.let { "error:$it" } ?: "end").let { out += it }
        return out
    }

    private fun split(rnd: Random, data: ByteArray): List<ByteArray> {
        val out = mutableListOf<ByteArray>()
        var i = 0
        while (i < data.size) {
            val n = when (rnd.nextInt(4)) {
                0 -> 1
                1 -> 1 + rnd.nextInt(4)
                2 -> 0
                else -> 1 + rnd.nextInt(700)
            }
            out += data.copyOfRange(i, minOf(data.size, i + n))
            i += n
        }
        return out
    }

    @Test
    fun randomChunkingEqualsOneShot() {
        val rnd = Random(20261204)
        repeat(300) {
            val handshake = rnd.nextInt(4)
            val records = List(handshake) { rnd.nextBytes(1 + rnd.nextInt(L2capConstants.MAX_CHANNEL_HANDSHAKE_RECORD_BYTES)) } +
                List(rnd.nextInt(6)) { rnd.nextBytes(1 + rnd.nextInt(if (rnd.nextInt(20) == 0) ProtocolLimits.MAX_RECORD_BYTES else 3000)) }
            val stream = records.foldIndexed(ByteArray(0)) { i, acc, r ->
                acc + StreamFraming.encode(r, if (i < handshake) L2capConstants.MAX_CHANNEL_HANDSHAKE_RECORD_BYTES else ProtocolLimits.MAX_RECORD_BYTES)
            }
            val whole = decode(listOf(stream), handshake)
            assertEquals(records.size + 1, whole.size, "every record and a clean end")
            assertEquals(whole, decode(split(rnd, stream), handshake))
            // A cut stream ends with exactly the truncation error and only the complete records before it.
            if (stream.size > 1) {
                val cut = 1 + rnd.nextInt(stream.size - 1)
                val partial = decode(split(rnd, stream.copyOf(cut)), handshake)
                assertEquals(partial.dropLast(1), whole.take(partial.size - 1))
                assertTrue(partial.last().let { it == "end" || it.startsWith("error:TRUNCATED_") })
            }
        }
    }

    @Test
    fun garbageNeverCrashesOrOverAllocates() {
        val rnd = Random(77)
        repeat(2000) {
            val d = StreamDeframer()
            if (rnd.nextBoolean()) d.handshakeFinished()
            var failed = false
            repeat(1 + rnd.nextInt(8)) {
                val chunk = rnd.nextBytes(rnd.nextInt(64))
                val e = d.feed(chunk) { r -> assertTrue(r.size in 1..d.limit) }
                assertTrue(d.bufferedCapacity <= L2capConstants.LENGTH_PREFIX_BYTES + d.limit)
                if (failed) assertEquals(StreamFramingError.FAILED, e)
                if (e != null) failed = true
            }
        }
    }

    @Test
    fun forgedLengthReservesNothing() {
        val d = StreamDeframer()
        d.handshakeFinished()
        assertEquals(StreamFramingError.TOO_LONG, d.feed(byteArrayOf(-1, -1, -1, -1)) {})
        assertEquals(4, d.bufferedCapacity)
        val ok = StreamDeframer()
        ok.handshakeFinished()
        assertNull(ok.feed(byteArrayOf(0, 1, 4, 0)) {})
        assertEquals(4 + 0x10400, ok.bufferedCapacity, "the body is reserved only at the declared, allowed length")
    }

    @Test
    fun closingFromInsideOnRecordStopsDelivery() {
        val d = StreamDeframer()
        val got = mutableListOf<Int>()
        val two = StreamFraming.encode(byteArrayOf(1), 256) + StreamFraming.encode(byteArrayOf(2), 256)
        assertEquals(StreamFramingError.FAILED, d.feed(two) { got += it[0].toInt(); d.close() })
        assertEquals(listOf(1), got)
        assertEquals(StreamFramingError.FAILED, d.end())
    }
}
