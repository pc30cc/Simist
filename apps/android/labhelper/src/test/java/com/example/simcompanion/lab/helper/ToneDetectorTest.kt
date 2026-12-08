package com.example.simcompanion.lab.helper

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.random.Random

/**
 * Host tests for the synthetic phrase generator and the in-memory detector (LAB-001 H3/H4). The detector must find the
 * phrase under gain changes, additive noise and an unknown delay, and must score plain noise / a steady tone / the
 * wrong phrase low. No Android, no audio files: pure arithmetic on PCM arrays, all synthetic.
 */
class ToneDetectorTest {
    private val phrase = SynthPhrase()

    private fun embed(signal: ShortArray, offset: Int, totalLen: Int, noise: Double, gain: Double, seed: Int): ShortArray {
        val rng = Random(seed)
        val out = ShortArray(totalLen)
        for (i in out.indices) out[i] = (rng.nextDouble(-1.0, 1.0) * noise).toInt().toShort()
        for (i in signal.indices) {
            val at = offset + i
            if (at < totalLen) out[at] = (out[at] + signal[i] * gain).toInt().coerceIn(-32768, 32767).toShort()
        }
        return out
    }

    @Test fun cleanPhraseScoresHigh() {
        val pcm = phrase.pcm()
        val s = ToneDetector.detect(phrase, pcm, pcm.size)
        assertTrue("clean score ${s.score}", s.score > 0.9)
        assertEquals(phrase.segments.size, s.segmentsMatched)
    }

    @Test fun pureNoiseScoresLow() {
        val rng = Random(1)
        val pcm = ShortArray(phrase.totalSamples + phrase.sampleRate) { (rng.nextDouble(-1.0, 1.0) * 5000).toInt().toShort() }
        val s = ToneDetector.detect(phrase, pcm, pcm.size)
        assertTrue("noise score ${s.score}", s.score < ToneDetector.PRESENT_THRESHOLD)
    }

    @Test fun steadyToneScoresLow() {
        // A single 1 kHz tone is not the hopping phrase.
        val n = phrase.totalSamples + phrase.sampleRate
        val pcm = ShortArray(n) { (6000 * kotlin.math.sin(2 * Math.PI * 1000 * it / phrase.sampleRate)).toInt().toShort() }
        val s = ToneDetector.detect(phrase, pcm, pcm.size)
        assertTrue("steady tone score ${s.score}", s.score < ToneDetector.PRESENT_THRESHOLD)
    }

    @Test fun robustToDelay() {
        val pcm = phrase.pcm()
        val offset = phrase.sampleRate * 137 / 1000 // 137 ms in
        val buf = embed(pcm, offset, offset + pcm.size + phrase.sampleRate, noise = 800.0, gain = 1.0, seed = 7)
        val s = ToneDetector.detect(phrase, buf, buf.size, searchMs = 400)
        assertTrue("delayed score ${s.score}", s.score >= ToneDetector.PRESENT_THRESHOLD)
        assertTrue("offset ${s.offsetSamples} near $offset", kotlin.math.abs(s.offsetSamples - offset) <= phrase.segmentSamples)
    }

    @Test fun robustToLowAndHighGain() {
        val pcm = phrase.pcm()
        for (gain in doubleArrayOf(0.15, 0.4, 2.5)) {
            val buf = embed(pcm, 240, pcm.size + phrase.sampleRate, noise = 600.0, gain = gain, seed = 11)
            val s = ToneDetector.detect(phrase, buf, buf.size)
            assertTrue("gain=$gain score ${s.score}", s.score >= ToneDetector.PRESENT_THRESHOLD)
        }
    }

    @Test fun robustToModerateNoise() {
        val pcm = phrase.pcm()
        val buf = embed(pcm, 300, pcm.size + phrase.sampleRate, noise = 2500.0, gain = 1.0, seed = 3)
        val s = ToneDetector.detect(phrase, buf, buf.size)
        assertTrue("noisy score ${s.score}", s.score >= ToneDetector.PRESENT_THRESHOLD)
    }

    @Test fun wrongPhraseScoresLower() {
        val other = SynthPhrase(seed = 0xABCDEF)
        val buf = other.pcm()
        val s = ToneDetector.detect(phrase, buf, buf.size)
        assertTrue("wrong-phrase score ${s.score} should be below a clean match", s.score < 0.85)
    }

    // H3's capture window (selftest: 6 s at 16 kHz) with the far end looping the phrase: a start can be anywhere in it.
    private val window = phrase.sampleRate * 6

    @Test fun aPhraseStartingLateInTheCaptureIsFoundOnlyWhenTheWholeWindowIsSearched() {
        val offset = phrase.sampleRate * 3200 / 1000 // 3.2 s in
        val buf = embed(phrase.pcm(), offset, window, noise = 800.0, gain = 0.4, seed = 21)
        val anywhere = ToneDetector.detectAnywhere(phrase, buf, buf.size)
        assertTrue("late phrase score ${anywhere.score}", anywhere.score >= ToneDetector.PRESENT_THRESHOLD)
        assertTrue("offset ${anywhere.offsetSamples} near $offset", kotlin.math.abs(anywhere.offsetSamples - offset) <= phrase.segmentSamples)
        val firstMs = ToneDetector.detect(phrase, buf, buf.size)
        assertTrue("default 400 ms search misses it: ${firstMs.score}", firstMs.score < ToneDetector.PRESENT_THRESHOLD)
    }

    @Test fun aLoopedPhraseIsFoundWhereverTheWindowStarts() {
        val pcm = phrase.pcm()
        val period = pcm.size + phrase.sampleRate * 300 / 1000 // the phrase, then 300 ms of silence, repeated
        for (start in intArrayOf(0, 5000, 11000, 19000, 26000)) {
            val buf = ShortArray(window)
            var at = -start
            while (at < window) {
                for (i in pcm.indices) { val j = at + i; if (j in 0 until window) buf[j] = (pcm[i] * 0.3).toInt().toShort() }
                at += period
            }
            val s = ToneDetector.detectAnywhere(phrase, buf, buf.size)
            assertTrue("start=$start score ${s.score}", s.score >= ToneDetector.PRESENT_THRESHOLD)
        }
    }

    @Test fun searchingTheWholeWindowKeepsNoiseAToneAndTheWrongPhraseBelowThreshold() {
        val noise = embed(ShortArray(0), 0, window, noise = 3000.0, gain = 1.0, seed = 5)
        assertTrue("noise", ToneDetector.detectAnywhere(phrase, noise, noise.size).score < ToneDetector.PRESENT_THRESHOLD)
        val tone = ShortArray(window) { (5000 * kotlin.math.sin(2 * kotlin.math.PI * 980.0 * it / phrase.sampleRate)).toInt().toShort() }
        assertTrue("tone", ToneDetector.detectAnywhere(phrase, tone, tone.size).score < ToneDetector.PRESENT_THRESHOLD)
        val other = SynthPhrase(seed = 0xABCDEF).pcm()
        val wrong = embed(other, phrase.sampleRate * 2, window, noise = 300.0, gain = 1.0, seed = 9)
        assertTrue("wrong phrase", ToneDetector.detectAnywhere(phrase, wrong, wrong.size).score < ToneDetector.PRESENT_THRESHOLD)
    }

    @Test fun phraseIsDeterministicAndHops() {
        val a = SynthPhrase().segments
        val b = SynthPhrase().segments
        assertTrue(a.contentEquals(b))
        for (i in 1 until a.size) assertTrue("no back-to-back repeat at $i", a[i] != a[i - 1])
    }
}
