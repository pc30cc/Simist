package com.example.simcompanion.lab.helper

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Test

class SynthPhraseTest {
    /**
     * The default codeword, as scripts/mac/lab-phrase-wav.py (CODEWORD) writes it for line C to play: a change here
     * must change that script too, or line C plays a phrase the helper no longer looks for.
     */
    @Test
    fun theDefaultCodewordIsPinnedForTheMacPhraseTool() {
        val p = SynthPhrase()
        assertArrayEquals(
            doubleArrayOf(1720.0, 790.0, 620.0, 2400.0, 1200.0, 2050.0, 790.0, 2400.0, 790.0, 980.0, 620.0, 790.0),
            p.segments, 0.0,
        )
        assertEquals(16000, p.sampleRate)
        assertEquals(120, p.segmentMs)
        assertEquals(12 * 1920, p.totalSamples)
    }
}
