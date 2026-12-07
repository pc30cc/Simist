package com.example.simcompanion.core.media

import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

/**
 * FRAMING.md 7.7: the sender's bounded, age-limited queue (drop before sealing, DISCONTINUITY carry). Synthetic
 * records only. Mirrors MediaSendQueueTests.swift.
 */
class MediaSendQueueTest {
    private fun record(seq: Int, flags: Int = 0): ByteArray =
        MediaFrame.encode(MediaStream.UPLINK, seq, seq * MediaConstants.TICKS_PER_FRAME.toLong(), byteArrayOf(seq.toByte(), 0x5A), flags)

    private fun seqs(records: List<ByteArray>) = records.map { MediaFrame.decode(it).sequence }

    private fun MediaSendQueue.drainAll(now: Long, backlog: () -> Int = { 0 }, out: MutableList<ByteArray>) =
        drain(now, backlog) { out += it; true }

    @Test
    fun constantsAreTheDefaults() {
        val q = MediaSendQueue()
        assertEquals(5, q.maxQueuedFrames)
        assertEquals(60L, q.maxAgeMs)
        assertEquals(4, q.maxBacklogFrames)
    }

    @Test
    fun ageBoundaryAt60And61Ms() {
        val q = MediaSendQueue()
        val out = mutableListOf<ByteArray>()
        q.offer(record(1), 1000)
        q.drainAll(1060, out = out)
        assertEquals(listOf(1), seqs(out), "exactly max_age_ms old is still sent")
        q.offer(record(2), 2000)
        q.drainAll(2061, out = out)
        assertEquals(listOf(1), seqs(out), "one ms older is dropped")
        assertEquals(1L, q.snapshot.droppedLate)
        assertEquals(1L, q.snapshot.sent)
    }

    @Test
    fun aFullBacklogMakesRecordsWaitThenTheyAgeOut() {
        val q = MediaSendQueue()
        val out = mutableListOf<ByteArray>()
        var backlog = 4
        for (i in 0 until 3) q.offer(record(i), 1000L + i * 20)
        q.drainAll(1040, { backlog }, out)
        assertTrue(out.isEmpty())
        assertEquals(3, q.queued)
        assertEquals(1L, q.snapshot.waits)
        q.drainAll(1061, { backlog }, out)
        assertTrue(out.isEmpty())
        assertEquals(2, q.queued)
        assertEquals(1L, q.snapshot.droppedLate, "the oldest aged out while waiting")
        backlog = 3
        q.drain(1080, { backlog }) { out += it; backlog++; true }
        assertEquals(listOf(1), seqs(out), "one leaves, then the backlog is full again")
        assertEquals(1, q.queued)
        assertEquals(4, q.snapshot.maxBacklogSeen)
    }

    @Test
    fun overflowDropsTheOldestAndOrderIsKept() {
        val q = MediaSendQueue()
        for (i in 0 until 8) assertTrue(q.offer(record(i), 1000))
        assertEquals(5, q.queued)
        assertEquals(3L, q.snapshot.droppedOverflow)
        val out = mutableListOf<ByteArray>()
        q.drainAll(1000, out = out)
        assertEquals(listOf(3, 4, 5, 6, 7), seqs(out))
        assertEquals(0, q.queued)
        assertEquals(5L, q.snapshot.sent)
    }

    @Test
    fun aDroppedDiscontinuityPassesToTheNextRecordSent() {
        val q = MediaSendQueue()
        val second = record(1)
        q.offer(record(0, MediaConstants.FLAG_DISCONTINUITY), 0)
        q.offer(second, 50)
        val out = mutableListOf<ByteArray>()
        q.drainAll(100, out = out)
        assertEquals(1, out.size)
        val f = MediaFrame.decode(out[0], MediaStream.UPLINK)
        assertTrue(f.discontinuity, "the flag moved to the next record sent")
        assertEquals(1, f.sequence, "that record keeps its own numbers")
        assertEquals(MediaConstants.TICKS_PER_FRAME.toLong(), f.timestamp)
        assertArrayEquals(byteArrayOf(1, 0x5A), f.payload)
        assertEquals(0, second[2].toInt(), "the offered array itself is not changed")
        assertEquals(1L, q.snapshot.carriedDiscontinuity)
        q.offer(record(2), 100)
        q.drainAll(100, out = out)
        assertFalse(MediaFrame.decode(out[1]).discontinuity, "once carried, later records go out unflagged")
    }

    @Test
    fun aDiscontinuityDroppedOnOverflowIsCarriedToo() {
        val q = MediaSendQueue(maxQueuedFrames = 2)
        q.offer(record(0, MediaConstants.FLAG_DISCONTINUITY), 0)
        q.offer(record(1), 0)
        q.offer(record(2), 0)
        val out = mutableListOf<ByteArray>()
        q.drainAll(0, out = out)
        assertEquals(listOf(1, 2), seqs(out))
        assertTrue(MediaFrame.decode(out[0]).discontinuity)
        assertFalse(MediaFrame.decode(out[1]).discontinuity)
    }

    @Test
    fun nothingIsSentAfterClose() {
        val q = MediaSendQueue()
        q.offer(record(1), 0)
        q.close()
        val out = mutableListOf<ByteArray>()
        q.drainAll(0, out = out)
        assertTrue(out.isEmpty())
        assertEquals(0, q.queued)
        assertFalse(q.offer(record(2), 0))
        q.drainAll(0, out = out)
        assertTrue(out.isEmpty())
    }

    @Test
    fun aRefusedSendStopsTheDrain() {
        val q = MediaSendQueue()
        for (i in 0 until 3) q.offer(record(i), 0)
        var calls = 0
        q.drain(0, { 0 }) { calls++; false }
        assertEquals(1, calls)
        assertEquals(1L, q.snapshot.refused)
        assertEquals(0L, q.snapshot.sent)
        assertEquals(2, q.queued)
    }

    @Test
    fun logLineCarriesCountsOnly() {
        val q = MediaSendQueue()
        q.offer(MediaFrame.encode(MediaStream.UPLINK, 7, 0, byteArrayOf(0xC0.toByte(), 0xFF.toByte(), 0xEE.toByte(), 0x42), 0), 0)
        q.drain(100, { 0 }) { true }
        val line = q.logLine()
        assertTrue(line.startsWith("sendq "))
        assertFalse(line.contains("c0ff", ignoreCase = true))
        assertTrue(Regex("""sendq( [a-z_]+=\d+)+""").matches(line), line)
    }
}
