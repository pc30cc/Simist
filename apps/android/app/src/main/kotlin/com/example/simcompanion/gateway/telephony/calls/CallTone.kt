// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/app/src/main/java/app/twotell/telecom/CallTone.kt
package com.example.simcompanion.gateway.telephony.calls

import android.media.ToneGenerator

/**
 * The end tone of a call: what Android's own phone app plays for `DisconnectCause.getTone()` (Telecom's
 * InCallTonePlayer). Clients play busy and congestion themselves, so a busy or failed call does not vanish silently.
 * The test-line hook of the original (`fakeEnd`) is not taken: there is no test line in this build.
 */
object CallTone {
    /** ToneGenerator.TONE_UNKNOWN (hidden in the SDK): no tone, what `DisconnectCause(code)` carries. */
    const val NONE = -1

    fun of(tone: Int): EndTone? = when (tone) {
        ToneGenerator.TONE_SUP_BUSY, ToneGenerator.TONE_CDMA_NETWORK_BUSY, ToneGenerator.TONE_CDMA_NETWORK_BUSY_ONE_SHOT ->
            EndTone.BUSY
        ToneGenerator.TONE_SUP_CONGESTION, ToneGenerator.TONE_SUP_CONGESTION_ABBREV, ToneGenerator.TONE_SUP_ERROR,
        ToneGenerator.TONE_SUP_INTERCEPT, ToneGenerator.TONE_SUP_INTERCEPT_ABBREV, ToneGenerator.TONE_SUP_RADIO_NOTAVAIL,
        ToneGenerator.TONE_CDMA_REORDER, ToneGenerator.TONE_CDMA_ABBR_REORDER,
        ToneGenerator.TONE_CDMA_INTERCEPT, ToneGenerator.TONE_CDMA_ABBR_INTERCEPT -> EndTone.CONGESTION
        ToneGenerator.TONE_PROP_PROMPT, ToneGenerator.TONE_CDMA_CALLDROP_LITE -> EndTone.ENDED
        else -> null
    }
}
