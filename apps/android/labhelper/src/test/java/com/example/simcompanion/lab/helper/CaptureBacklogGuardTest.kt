package com.example.simcompanion.lab.helper

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The downlink capture's standing-delay guard (audio r2 U5) on synthetic backlog estimates (samples at 16 kHz: one
 * frame = 320, half a frame = 160). No AudioRecord, no audio.
 */
class CaptureBacklogGuardTest {
    private val rate = 16000

    /** Feeds [backlogs] one read each and returns every non-zero drain the guard asked for, with its read number. */
    private fun CaptureBacklogGuard.feed(backlogs: List<Int>): List<Pair<Int, Int>> =
        backlogs.mapIndexedNotNull { i, b -> onRead(b).takeIf { it > 0 }?.let { (i + 1) to it } }

    @Test
    fun noTrimWhileTheWindowMinimumIsAtMostOneFrame() {
        val g = CaptureBacklogGuard(rate)
        assertEquals(320, g.frameSamples)
        assertEquals(160, g.halfFrameSamples)
        // Three windows whose minimum is exactly one frame, though most reads are far above it.
        val window = List(49) { 2400 } + 320
        assertEquals(emptyList<Pair<Int, Int>>(), g.feed(window + window.reversed() + window.shuffled(java.util.Random(7))))
        assertEquals(3L, g.windows)
        assertEquals(0L, g.trims)
    }

    @Test
    fun aStandingBacklogIsTrimmedToHalfAFrameAtTheFiftiethRead() {
        val g = CaptureBacklogGuard(rate)
        // The minimum (800) comes first; the 50th read is higher (1000), so the instant value is not the minimum.
        val asked = g.feed(listOf(800) + List(48) { 900 + it } + 1000)
        assertEquals(listOf(50 to 800 - 160), asked)
        assertEquals(1L, g.trims)
        assertEquals(640L, g.trimAsked)
        // Nothing more is asked inside the next window, until its own 50th read.
        assertEquals(listOf(50 to 1200 - 160), g.feed(List(50) { 1200 + (it % 7) * 100 }))
    }

    @Test
    fun aBurstFollowedByAnEmptyWindowDoesNotTrim() {
        val g = CaptureBacklogGuard(rate)
        // A 200 ms burst that the reads then consume, down to empty.
        val burst = List(50) { maxOf(0, 3200 - it * 320) }
        // A burst that lands at the very end of a window: high at the 50th read, empty before it.
        val lateBurst = List(49) { 0 } + 3200
        // An empty window.
        val empty = List(50) { 0 }
        assertEquals(emptyList<Pair<Int, Int>>(), g.feed(burst + empty + lateBurst + empty))
        assertEquals(4L, g.windows)
        assertEquals(0L, g.trims)
        assertEquals(3200, g.maxBacklog)
    }

    @Test
    fun aNegativeBacklogEstimateIsIgnored() {
        val g = CaptureBacklogGuard(rate)
        // 49 good reads at 800, then reads with no timestamp: they neither end the window nor lower its minimum.
        assertEquals(emptyList<Pair<Int, Int>>(), g.feed(List(49) { 800 } + List(10) { -1 } + listOf(-5000)))
        assertEquals(0L, g.windows)
        assertEquals(11L, g.unknown)
        assertEquals(listOf(1 to 640), g.feed(listOf(800)))
        assertEquals(1L, g.windows)
        assertEquals(61L, g.reads)
    }

    @Test
    fun theDrainReadsOnlyWhatIsBufferedAndNeverMoreThanAsked() {
        // Plenty buffered: exactly 1500 samples are discarded, in reads of at most 1024.
        val asks = mutableListOf<Int>()
        assertEquals(1500, CaptureBacklogGuard.drain(1500) { buf, n -> asks += n; assertTrue(n <= buf.size); n })
        assertEquals(listOf(1024, 476), asks)
        // Only 300 buffered: the drain stops at the first empty read.
        var buffered = 300
        assertEquals(300, CaptureBacklogGuard.drain(16000) { _, n -> minOf(n, buffered).also { buffered -= it } })
        // An error code stops it too; nothing asked, nothing read.
        assertEquals(0, CaptureBacklogGuard.drain(640) { _, _ -> -3 })
        assertEquals(0, CaptureBacklogGuard.drain(0) { _, _ -> error("not called") })
    }

    @Test
    fun theBacklogComesFromTheTimestampAndTheSamplesRead() {
        // A timestamp at frame 16000 taken 100 ms ago: 17600 captured; 15000 read leaves 2600.
        assertEquals(2600, CaptureBacklogGuard.backlog(16000, 1_000_000_000L, 1_100_000_000L, rate, 15000))
        // Read ahead of the estimate: negative, which the guard ignores.
        assertEquals(-400, CaptureBacklogGuard.backlog(16000, 1_000_000_000L, 1_000_000_000L, rate, 16400))
    }

    @Test
    fun theCountsAreNumbersOnly() {
        val g = CaptureBacklogGuard(rate)
        g.noteOpenDrained(4800)
        g.feed(listOf(800) + List(49) { 1000 } + listOf(-1))
        g.noteTrimmed(480)
        assertEquals(
            "backlog_guard open_drained_ms=300 reads=51 unknown=1 windows=1 trims=1 trim_asked_ms=40 trimmed_ms=30 " +
                "max_backlog_ms=62",
            g.line(),
        )
        val j = g.toJson()
        assertEquals(300L, j.getLong("openDrainedMs"))
        assertEquals(30L, j.getLong("trimmedMs"))
        for (k in j.keys()) assertTrue(k, j.get(k) is Number)
        assertEquals(1000, g.openDrainMax / 16)
    }
}
