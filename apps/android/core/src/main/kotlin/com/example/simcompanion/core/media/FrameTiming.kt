package com.example.simcompanion.core.media

import kotlin.math.abs
import kotlin.math.roundToLong

/**
 * Arrival timing of a stream of 20 ms frames (audio r2 U5; the same figures as Swift's FrameTiming in
 * SimCompanionMedia, audio r2 U4): the gap between consecutive arrivals against the frame interval. Pure, counts only;
 * the arrival times are the caller's (monotonic ms). Not thread safe: the owner serialises [arrival].
 *
 * - [meanDeviationMs]: the mean of |gap − 20 ms| over all gaps;
 * - [worstGapMs]: the longest gap;
 * - [gapsOver50Ms]: gaps longer than 50 ms (a hold-up of more than two frames). A gap of exactly 50 ms is not one.
 *
 * A clock that goes back counts as a zero gap.
 */
class FrameTiming {
    var arrivals = 0L
        private set
    var worstGapMs = 0L
        private set
    var gapsOver50Ms = 0L
        private set
    private var last: Long? = null
    private var sumDeviationMs = 0L

    fun arrival(nowMs: Long) {
        arrivals++
        val prev = last
        last = nowMs
        if (prev == null) return
        val gap = maxOf(nowMs - prev, 0L)
        sumDeviationMs += abs(gap - FRAME_MS)
        if (gap > worstGapMs) worstGapMs = gap
        if (gap > LONG_GAP_MS) gapsOver50Ms++
    }

    /** Gaps measured (one fewer than the arrivals). */
    val gaps: Long get() = maxOf(arrivals - 1, 0L)

    val meanDeviationMs: Double get() = if (gaps == 0L) 0.0 else sumDeviationMs.toDouble() / gaps

    /** Counts only; the same keys and one-decimal format as Swift's `FrameTiming.logLine`. */
    fun logLine(): String =
        "arrivals=$arrivals gap_dev_ms=${oneDecimal(meanDeviationMs)} gap_worst_ms=$worstGapMs gaps_over_50ms=$gapsOver50Ms"

    companion object {
        const val FRAME_MS = MediaConstants.FRAME_MS.toLong()
        const val LONG_GAP_MS = 50L

        private fun oneDecimal(v: Double): String {
            val tenths = (v * 10).roundToLong()
            return "${tenths / 10}.${tenths % 10}"
        }
    }
}
