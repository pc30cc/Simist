package com.example.simcompanion.core.media

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

/**
 * FrameTiming (audio r2 U5) on synthetic arrival times; the same cases as Swift's `frameTimingOnSyntheticArrivals`
 * (PipelineTimingTests), so both phones report the same figures for the same spacing.
 */
class FrameTimingTest {
    private fun timing(vararg ms: Long) = FrameTiming().apply { ms.forEach { arrival(it) } }

    @Test
    fun noGapsBeforeTheSecondArrival() {
        val t = FrameTiming()
        assertEquals(0L, t.gaps)
        assertEquals(0.0, t.meanDeviationMs)
        t.arrival(1000)
        assertEquals(1L, t.arrivals)
        assertEquals(0L, t.gaps)
        assertEquals("arrivals=1 gap_dev_ms=0.0 gap_worst_ms=0 gaps_over_50ms=0", t.logLine())
    }

    @Test
    fun syntheticSpacingWithOneHoldUp() {
        // Gaps: 20, 20, 15, 25, 77 (a hold-up), 3, 20.
        val t = timing(0, 20, 40, 55, 80, 157, 160, 180)
        assertEquals(8L, t.arrivals)
        assertEquals(7L, t.gaps)
        assertEquals(77L, t.worstGapMs)
        assertEquals(1L, t.gapsOver50Ms)
        // |gap - 20|: 0, 0, 5, 5, 57, 17, 0 = 84 over 7 gaps.
        assertEquals(12.0, t.meanDeviationMs, 1e-9)
        assertEquals("arrivals=8 gap_dev_ms=12.0 gap_worst_ms=77 gaps_over_50ms=1", t.logLine())
    }

    @Test
    fun aSixtyMsGapIsCountedOnce() {
        // 20 ms spacing, one 60 ms gap, then 20 ms spacing again.
        val t = timing(0, 20, 40, 100, 120, 140)
        assertEquals(5L, t.gaps)
        assertEquals(1L, t.gapsOver50Ms)
        assertEquals(60L, t.worstGapMs)
        // |gap - 20|: 0, 0, 40, 0, 0 = 40 over 5 gaps.
        assertEquals(8.0, t.meanDeviationMs, 1e-9)
        assertEquals("arrivals=6 gap_dev_ms=8.0 gap_worst_ms=60 gaps_over_50ms=1", t.logLine())
    }

    @Test
    fun shortAndLongGapsBothDeviate() {
        // Bursty delivery: 5 ms and 35 ms gaps average 20 ms but each deviates by 15.
        val t = timing(0, 5, 40, 45, 80)
        assertEquals(15.0, t.meanDeviationMs, 1e-9)
        assertEquals(0L, t.gapsOver50Ms)
        assertEquals(35L, t.worstGapMs)
    }

    /**
     * U5 review round 1: the pump's periodic lines carry each interval's own figures. The next interval starts empty,
     * keeps the stream's last arrival, so a hold-up across the boundary is in the interval it ends in, and the first
     * interval's figures are untouched.
     */
    @Test
    fun theNextIntervalStartsEmptyAndMeasuresFromTheLastArrival() {
        val first = timing(0, 20, 40)
        val second = first.next()
        assertEquals("arrivals=0 gap_dev_ms=0.0 gap_worst_ms=0 gaps_over_50ms=0", second.logLine())
        second.arrival(100) // 60 ms after the first interval's last arrival
        second.arrival(120)
        assertEquals(2L, second.arrivals)
        assertEquals(2L, second.gaps)
        assertEquals(60L, second.worstGapMs)
        assertEquals(1L, second.gapsOver50Ms)
        // |60 - 20| + |20 - 20| = 40 over 2 gaps.
        assertEquals(20.0, second.meanDeviationMs, 1e-9)
        assertEquals("arrivals=3 gap_dev_ms=0.0 gap_worst_ms=20 gaps_over_50ms=0", first.logLine())
        // An interval after one with no arrival still has no previous arrival.
        assertEquals(0L, FrameTiming().next().apply { arrival(5) }.gaps)
    }

    @Test
    fun exactlyFiftyIsNotOverAndAClockGoingBackIsAZeroGap() {
        val t = timing(100, 150, 140)
        assertEquals(0L, t.gapsOver50Ms)
        assertEquals(50L, t.worstGapMs)
        // |50 - 20| + |0 - 20| = 50 over 2 gaps.
        assertEquals(25.0, t.meanDeviationMs, 1e-9)
        assertTrue(t.logLine().matches(Regex("arrivals=\\d+ gap_dev_ms=\\d+\\.\\d gap_worst_ms=\\d+ gaps_over_50ms=\\d+")))
    }
}
