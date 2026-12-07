package com.example.simcompanion.lab.helper

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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

    private fun trimming() = CaptureBacklogGuard(rate, trimming = true)

    @Test
    fun noTrimWhileTheWindowMinimumIsAtMostOneFrame() {
        val g = trimming()
        assertEquals(320, g.frameSamples)
        assertEquals(160, g.halfFrameSamples)
        // Three windows whose minimum is exactly one frame, though most reads are far above it.
        val window = List(49) { 2400 } + 320
        assertEquals(emptyList<Pair<Int, Int>>(), g.feed(window + window.reversed() + window.shuffled(java.util.Random(7))))
        assertEquals(3L, g.windows)
        assertEquals(0L, g.trimRequests)
    }

    @Test
    fun aStandingBacklogIsTrimmedToHalfAFrameAtTheFiftiethRead() {
        val g = trimming()
        // The minimum (800) comes first; the 50th read is higher (1000), so the instant value is not the minimum.
        val asked = g.feed(listOf(800) + List(48) { 900 + it } + 1000)
        assertEquals(listOf(50 to 800 - 160), asked)
        assertEquals(1L, g.trimRequests)
        assertEquals(640L, g.trimAsked)
        // Nothing more is asked inside the next window, until its own 50th read.
        assertEquals(listOf(50 to 1200 - 160), g.feed(List(50) { 1200 + (it % 7) * 100 }))
    }

    /**
     * U5 review round 1: measuring only is the default. The guard counts what it would ask for and never asks for a
     * drain; only an explicit `trimBacklog: true` in the START config turns trimming on.
     */
    @Test
    fun measuringOnlyIsTheDefaultAndCountsWhatItWouldTrim() {
        val g = CaptureBacklogGuard(rate)
        assertFalse(g.trimming)
        assertEquals(emptyList<Pair<Int, Int>>(), g.feed(List(50) { 800 } + List(50) { 1200 }))
        assertEquals(2L, g.trimRequests)
        assertEquals(640L + 1040L, g.trimAsked)
        assertEquals(0L, g.trims)
        assertEquals(0, g.toJson().getInt("trimming"))
        assertTrue(g.line().startsWith("backlog_guard trimming=0 "))
        assertEquals(1, trimming().toJson().getInt("trimming"))
        assertFalse(CaptureBacklogGuard.trimmingFrom(JSONObject()))
        assertFalse(CaptureBacklogGuard.trimmingFrom(JSONObject().put("trimBacklog", false)))
        assertFalse(CaptureBacklogGuard.trimmingFrom(JSONObject().put("trimBacklog", "yes")))
        assertTrue(CaptureBacklogGuard.trimmingFrom(JSONObject().put("trimBacklog", true)))
    }

    /** U5 review round 1: a trim counts only when its drain removed something; the requests are counted apart. */
    @Test
    fun onlyADrainThatRemovedSomethingCountsAsATrim() {
        val g = trimming()
        g.noteTrimmed(0)
        g.noteTrimmed(-3)
        assertEquals(0L, g.trims)
        assertEquals(0L, g.trimmed)
        g.noteTrimmed(480)
        assertEquals(1L, g.trims)
        assertEquals(480L, g.trimmed)
    }

    @Test
    fun aBurstFollowedByAnEmptyWindowDoesNotTrim() {
        val g = trimming()
        // A 200 ms burst that the reads then consume, down to empty.
        val burst = List(50) { maxOf(0, 3200 - it * 320) }
        // A burst that lands at the very end of a window: high at the 50th read, empty before it.
        val lateBurst = List(49) { 0 } + 3200
        // An empty window.
        val empty = List(50) { 0 }
        assertEquals(emptyList<Pair<Int, Int>>(), g.feed(burst + empty + lateBurst + empty))
        assertEquals(4L, g.windows)
        assertEquals(0L, g.trimRequests)
        assertEquals(3200, g.maxBacklog)
    }

    @Test
    fun aNegativeBacklogEstimateIsIgnored() {
        val g = trimming()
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
        val s = 1_000_000_000L
        // A timestamp at frame 16000 taken 100 ms ago: 17600 captured; 15000 read leaves 2600.
        assertEquals(2600, CaptureBacklogGuard.backlog(16000, s, s + 100_000_000L, rate, 15000, 4096))
        // Read ahead of the estimate: negative, which the guard ignores.
        assertEquals(-400, CaptureBacklogGuard.backlog(16000, s, s, rate, 16400, 4096))
        // A timestamp exactly one second old, either way, still counts.
        assertEquals(16000, CaptureBacklogGuard.backlog(16000, s, 2 * s, rate, 16000, 0))
        assertEquals(0, CaptureBacklogGuard.backlog(32000, 2 * s, s, rate, 16000, 0))
    }

    /**
     * U5 review round 1: a timestamp that cannot describe the buffer is unknown (the guard counts it as such), never a
     * huge backlog: zero or negative, stale or from the future by more than a second, or an estimate above two
     * AudioRecord buffers. No input overflows.
     */
    @Test
    fun aStaleZeroOrImplausibleTimestampIsUnknown() {
        val s = 1_000_000_000L
        val unknown = CaptureBacklogGuard.UNKNOWN
        // A zero timestamp accepted as success (some HALs): no huge backlog.
        assertEquals(unknown, CaptureBacklogGuard.backlog(0, 0, 50 * s, rate, 16000, 4096))
        assertEquals(unknown, CaptureBacklogGuard.backlog(-1, s, s, rate, 0, 4096))
        // Stale (more than a second old) or ahead of now by more than a second.
        assertEquals(unknown, CaptureBacklogGuard.backlog(16000, s, 2 * s + 1, rate, 16000, 0))
        assertEquals(unknown, CaptureBacklogGuard.backlog(16000, 2 * s + 1, s, rate, 16000, 0))
        // 6.7 days old at 16 kHz used to overflow `(now - ts) * rate`; any age past a second is unknown.
        assertEquals(unknown, CaptureBacklogGuard.backlog(16000, s, s + 7L * 24 * 3600 * s, rate, 16000, 4096))
        assertEquals(unknown, CaptureBacklogGuard.backlog(Long.MAX_VALUE, s, s, rate, 0, 0))
        assertEquals(unknown, CaptureBacklogGuard.backlog(0, Long.MAX_VALUE, 1, Int.MAX_VALUE, Long.MAX_VALUE, 0))
        // Above two buffers it cannot be buffered audio; up to two it can.
        assertEquals(unknown, CaptureBacklogGuard.backlog(16000 + 2 * 640 + 1, s, s, rate, 16000, 640))
        assertEquals(2 * 640, CaptureBacklogGuard.backlog(16000 + 2 * 640, s, s, rate, 16000, 640))
        // The guard counts each of them as unknown.
        val g = trimming()
        g.onRead(CaptureBacklogGuard.backlog(0, 0, 50 * s, rate, 16000, 4096))
        assertEquals(1L, g.unknown)
        assertEquals(0, g.maxBacklog)
    }

    @Test
    fun theCountsAreNumbersOnly() {
        val g = trimming()
        g.noteOpenDrained(4800)
        g.feed(listOf(800) + List(49) { 1000 } + listOf(-1))
        g.noteTrimmed(480)
        assertEquals(
            "backlog_guard trimming=1 open_drained_ms=300 reads=51 unknown=1 windows=1 trim_requests=1 trim_asked_ms=40 " +
                "trims=1 trimmed_ms=30 max_backlog_ms=62",
            g.line(),
        )
        val j = g.toJson()
        assertEquals(300L, j.getLong("openDrainedMs"))
        assertEquals(30L, j.getLong("trimmedMs"))
        assertEquals(10, j.length())
        for (k in j.keys()) assertTrue(k, j.get(k) is Number)
        assertEquals(1000, g.openDrainMax / 16)
    }
}
