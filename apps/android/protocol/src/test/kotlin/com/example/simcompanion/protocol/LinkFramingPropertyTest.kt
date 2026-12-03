package com.example.simcompanion.protocol

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.assertThrows
import kotlin.random.Random

/**
 * Property/fuzz-style checks complementary to the shared vectors. Seeds are fixed so failures
 * reproduce; synthetic bytes only.
 */
class LinkFramingPropertyTest {

    @Test
    fun randomRecordsRoundTripAcrossUnitSizes() {
        val rnd = Random(20261203)
        val r = LinkReassembler()
        val seq = IntArray(4)
        repeat(400) {
            val channel = LinkFraming.Channel.entries[rnd.nextInt(3)]
            val len = 1 + rnd.nextInt(if (rnd.nextInt(10) == 0) ProtocolLimits.MAX_RECORD_BYTES else 2048)
            val record = rnd.nextBytes(len)
            val unitSize = LinkFraming.MIN_UNIT_BYTES + rnd.nextInt(600)
            val units = LinkFraming.encode(channel, seq[channel.wire], record, unitSize)
            units.forEach { assertTrue(it.size <= unitSize) }
            val events = units.map { r.accept(it) }
            events.dropLast(1).forEach { assertEquals(ReassemblyEvent.Pending, it) }
            assertEquals(ReassemblyEvent.Record(channel, seq[channel.wire], record), events.last())
            seq[channel.wire] = (seq[channel.wire] + 1) and 0xFFFF
        }
        assertEquals(0, r.reservedByteCount)
    }

    @Test
    fun sequenceWrapsFrom65535ToZero() {
        val r = LinkReassembler()
        repeat(65_538) { i ->
            val s = i and 0xFFFF
            val ev = r.accept(LinkFraming.encode(LinkFraming.Channel.CONTROL, s, byteArrayOf(i.toByte()), 11).single())
            assertTrue(ev is ReassemblyEvent.Record && ev.recordSeq == s, "record $i -> $ev")
        }
    }

    @Test
    fun arbitraryInputNeverThrowsAndStaysWithinBudget() {
        val rnd = Random(7)
        repeat(3_000) {
            val r = LinkReassembler(maxReassemblyBytes = 4096)
            repeat(1 + rnd.nextInt(20)) {
                val unit = if (rnd.nextBoolean()) {
                    rnd.nextBytes(rnd.nextInt(40))
                } else {
                    // Plausible header with random fields to reach deeper checks.
                    val b = rnd.nextBytes(6 + rnd.nextInt(40))
                    b[0] = (0x10 or rnd.nextInt(4)).toByte()
                    b[1] = (1 + rnd.nextInt(3)).toByte()
                    b
                }
                r.accept(unit) // must not throw
                assertTrue(r.reservedByteCount <= 4096)
                assertTrue(r.incompleteCount <= ProtocolLimits.MAX_CONCURRENT_INCOMPLETE_RECORDS)
            }
        }
    }

    @Test
    fun encoderRejectsCallerErrors() {
        assertThrows<IllegalArgumentException> { LinkFraming.encode(LinkFraming.Channel.CONTROL, 0, ByteArray(0), 20) }
        assertThrows<IllegalArgumentException> { LinkFraming.encode(LinkFraming.Channel.CONTROL, 0, ByteArray(1), 10) }
        assertThrows<IllegalArgumentException> { LinkFraming.encode(LinkFraming.Channel.CONTROL, 65_536, ByteArray(1), 20) }
        assertThrows<IllegalArgumentException> {
            LinkFraming.encode(LinkFraming.Channel.CONTROL, 0, ByteArray(ProtocolLimits.MAX_RECORD_BYTES + 1), 512)
        }
    }
}
