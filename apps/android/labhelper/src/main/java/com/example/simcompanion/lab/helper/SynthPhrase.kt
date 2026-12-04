package com.example.simcompanion.lab.helper

import kotlin.math.PI
import kotlin.math.sin

/**
 * A synthetic "test phrase": a fixed sequence of short tone bursts at distinct frequencies, derived from a seed. It
 * stands in for a spoken phrase in LAB-001 H3/H4 so that **no real audio is ever used** — the consenting third line (C)
 * plays this, and the helper/app look for it with [ToneDetector], computing a score in memory and discarding the
 * samples (LAB-001: no audio is stored or sent anywhere but the authenticated link).
 *
 * The pattern (several bands, hopping across segments) is chosen so that ordinary room noise, speech or a single
 * steady tone scores low, while the detector stays robust to gain, additive noise and an unknown delay.
 */
class SynthPhrase(
    val sampleRate: Int = 16000,
    val segmentMs: Int = 120,
    seed: Long = DEFAULT_SEED,
    val amplitude: Double = 6000.0,
) {
    /** The frequency palette the phrase hops across (Hz); inside a voice-band both ends can carry. */
    val palette = doubleArrayOf(620.0, 790.0, 980.0, 1200.0, 1450.0, 1720.0, 2050.0, 2400.0)

    /** The per-segment frequencies (the codeword), deterministic from [seed]. */
    val segments: DoubleArray

    val segmentSamples: Int get() = sampleRate * segmentMs / 1000
    val totalSamples: Int get() = segmentSamples * segments.size

    init {
        // A small LCG, so the phrase is identical on every platform and in every test.
        var s = seed and 0xffffffffffffL
        val n = 12
        var prev = -1
        segments = DoubleArray(n) {
            var idx: Int
            do {
                s = (s * 0x5DEECE66DL + 0xBL) and 0xffffffffffffL
                idx = ((s ushr 16) % palette.size).toInt()
            } while (idx == prev) // never repeat a frequency back-to-back: keep the phrase "moving"
            prev = idx
            palette[idx]
        }
    }

    /** The phrase as 16-bit mono PCM, with short raised-cosine fades at each segment edge to avoid clicks. */
    fun pcm(): ShortArray {
        val seg = segmentSamples
        val out = ShortArray(totalSamples)
        val fade = (seg * 0.1).toInt().coerceAtLeast(1)
        for ((i, f) in segments.withIndex()) {
            for (j in 0 until seg) {
                var a = amplitude
                if (j < fade) a *= j.toDouble() / fade
                if (j >= seg - fade) a *= (seg - 1 - j).toDouble() / fade
                out[i * seg + j] = (a * sin(2 * PI * f * j / sampleRate)).toInt().toShort()
            }
        }
        return out
    }

    companion object {
        const val DEFAULT_SEED = 0x5134C0DEL
    }
}
