package com.example.simcompanion.core.media

import kotlin.math.PI
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * Synthetic test signal "synthetic-v1" (the same formula in Swift's SyntheticSignal.swift): three tones under a slow
 * amplitude envelope, 16 kHz mono. Test data only; never call audio, and never evidence for G2-MEDIA.
 */
object SyntheticSignal {
    const val NAME = "synthetic-v1"

    fun sample(n: Int): Short {
        val t = n / MediaConstants.SAMPLE_RATE_HZ.toDouble()
        val env = 0.6 + 0.4 * sin(2 * PI * 3 * t)
        val s = env * (0.35 * sin(2 * PI * 220 * t) + 0.2 * sin(2 * PI * 660 * t + 0.3) + 0.1 * sin(2 * PI * 1430 * t + 1.1))
        return (s * 30000).roundToInt().coerceIn(-32768, 32767).toShort()
    }

    fun frame(index: Int): ShortArray = ShortArray(MediaConstants.FRAME_SAMPLES) { sample(index * MediaConstants.FRAME_SAMPLES + it) }

    fun samples(frames: Int): ShortArray = ShortArray(frames * MediaConstants.FRAME_SAMPLES) { sample(it) }
}

object Correlation {
    /**
     * Best normalised cross-correlation of [decoded] against [reference] for a codec delay of 0..[maxLag] samples,
     * over reference[from until to]. 1.0 = identical shape; independent of gain.
     */
    fun score(reference: ShortArray, decoded: ShortArray, from: Int, to: Int, maxLag: Int = 640): Double {
        var best = -1.0
        for (lag in 0..maxLag) {
            if (to + lag > decoded.size) break
            var xy = 0.0; var xx = 0.0; var yy = 0.0
            for (i in from until to) {
                val x = reference[i].toDouble(); val y = decoded[i + lag].toDouble()
                xy += x * y; xx += x * x; yy += y * y
            }
            if (xx > 0 && yy > 0) best = maxOf(best, xy / sqrt(xx * yy))
        }
        return best
    }
}
