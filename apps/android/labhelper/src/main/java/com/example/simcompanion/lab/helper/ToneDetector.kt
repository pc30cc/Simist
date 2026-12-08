package com.example.simcompanion.lab.helper

import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sqrt

/**
 * In-memory detector for a [SynthPhrase] in a captured PCM buffer (LAB-001 H3/H4). It outputs a score in [0, 1] and
 * never keeps the audio: the caller computes a score and discards the samples. A score is the fraction of the phrase's
 * energy that lands in the expected per-segment band rather than in decoy bands, maximised over an unknown delay — so
 * it is insensitive to gain (energies are ratios), tolerant of additive noise (a ratio, not an absolute level), and
 * finds the phrase at any offset within the search window.
 *
 * The Goertzel single-bin estimator is adapted from Tether 1.3.3 (MIT, d1f97d3; same code as 2tell-old b5998b5):
 * android/helper/src/main/java/app/tether/helper/CallAudio.kt (goertzel). Everything else here is new lab code.
 */
object ToneDetector {
    data class Score(
        /** Fraction of phrase energy in the expected bands, 0..1; higher means the phrase is present. */
        val score: Double,
        /** Best alignment of the phrase start within the captured buffer, in samples (-1 if none tried). */
        val offsetSamples: Int,
        /** How many of the phrase's segments individually matched (expected band strongest). */
        val segmentsMatched: Int,
        /** The phrase's segment count, for context. */
        val segmentsTotal: Int,
    )

    /** A score at or above this is treated as "phrase present" by the lab procedure (tuned on the host test cases). */
    const val PRESENT_THRESHOLD = 0.55

    /** Goertzel magnitude of frequency [freq] over b[from, from+n). */
    fun goertzel(b: ShortArray, from: Int, n: Int, freq: Double, rate: Int): Double {
        val k = 2 * cos(2 * PI * freq / rate)
        var s1 = 0.0; var s2 = 0.0
        for (i in 0 until n) { val s0 = b[from + i] + k * s1 - s2; s2 = s1; s1 = s0 }
        return sqrt(maxOf(0.0, s1 * s1 + s2 * s2 - k * s1 * s2)) / n
    }

    /**
     * Detect [phrase] in [buf] (length [len], default whole buffer). [searchMs] bounds the delay searched for; the
     * phrase must fit within the buffer at the chosen offset.
     */
    fun detect(phrase: SynthPhrase, buf: ShortArray, len: Int = buf.size, searchMs: Int = 400): Score {
        val rate = phrase.sampleRate
        val seg = phrase.segmentSamples
        val total = phrase.totalSamples
        if (len < total) return Score(0.0, -1, 0, phrase.segments.size)
        val maxOffset = minOf(len - total, rate * searchMs / 1000)
        val step = (seg / 4).coerceAtLeast(1)
        var best = Score(0.0, -1, 0, phrase.segments.size)
        var off = 0
        while (off <= maxOffset) {
            best = maxBy(best, scoreAt(phrase, buf, off, rate, seg))
            off += step
        }
        return best
    }

    /**
     * Detect [phrase] at any start within [buf] (length [len]). For H3's capture windows: the far end plays the phrase
     * in a loop that is not aligned with the capture, so a start can fall anywhere in the window, not only in
     * [detect]'s default first 400 ms.
     */
    fun detectAnywhere(phrase: SynthPhrase, buf: ShortArray, len: Int = buf.size): Score =
        detect(phrase, buf, len, searchMs = (len.toLong() * 1000 / phrase.sampleRate).toInt())

    private fun maxBy(a: Score, b: Score): Score = if (b.score > a.score) b else a

    /**
     * Score the phrase assuming it starts at [offset]. The score combines two independent signals so that searching
     * many offsets cannot push plain noise over threshold: the **energy ratio** (in-band vs off-band energy over the
     * whole phrase) times the **matched fraction** (segments where the expected band clearly beats the strongest
     * decoy). A random alignment of noise might inflate one, but rarely both at once.
     */
    private fun scoreAt(phrase: SynthPhrase, buf: ShortArray, offset: Int, rate: Int, seg: Int): Score {
        var expectedSum = 0.0
        var decoySum = 0.0
        var matched = 0
        for ((i, f) in phrase.segments.withIndex()) {
            val from = offset + i * seg
            val expected = goertzel(buf, from, seg, f, rate)
            // The decoy bands: every palette frequency that is not this segment's. Track their average (the off-band
            // energy reference) and their maximum (the hardest competitor for the per-segment match test).
            var decoy = 0.0; var decoyN = 0; var decoyMax = 0.0
            for (d in phrase.palette) if (d != f) {
                val g = goertzel(buf, from, seg, d, rate)
                decoy += g; decoyN++; if (g > decoyMax) decoyMax = g
            }
            val decoyAvg = if (decoyN > 0) decoy / decoyN else 0.0
            expectedSum += expected
            decoySum += decoyAvg
            // A segment matches only when the expected band beats the STRONGEST decoy by a clear margin: rare by chance.
            if (expected > decoyMax * 1.3) matched++
        }
        val denom = expectedSum + decoySum
        val energyRatio = if (denom <= 0.0) 0.0 else expectedSum / denom
        val matchedFraction = matched.toDouble() / phrase.segments.size
        return Score(energyRatio * matchedFraction, offset, matched, phrase.segments.size)
    }
}
