// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/app/src/main/java/app/twotell/telecom/CallScreen.kt
package com.example.simcompanion.gateway.telephony.calls

/**
 * What the gateway's own in-call screen and call notification show, as pure rules over [CallSnapshot]s. Kept from the
 * original's device findings: with two calls the screen never shows the held or ended one while another is going, a
 * waiting call is shown with the active one beside it, and an MMI code's short call gets no call screen. The audio
 * route and proximity rules are not taken: call audio is outside this workstream (ADR-0006, LAB-001).
 */
object CallScreenRules {
    private fun rank(state: CallState) = when (state) {
        CallState.RINGING_IN -> 0
        CallState.ACTIVE -> 1
        CallState.DIALING, CallState.CONNECTING -> 2
        CallState.HELD -> 3
        else -> 9
    }

    /** Calls the screen is about: not ended, not an outgoing MMI code's short-lived call. */
    fun live(calls: List<CallSnapshot>): List<CallSnapshot> = calls.filter {
        !it.state.ended && it.state != CallState.ENDING &&
            !(it.direction == CallDirection.OUTGOING && DialPolicy.isMmi(it.number.orEmpty()))
    }

    /** The call shown first: a ringing one, then the active one, one being dialed, a held one; never an ended one. */
    fun main(calls: List<CallSnapshot>): CallSnapshot? = live(calls).minWithOrNull(compareBy({ rank(it.state) }, { it.callId }))

    /** The other call beside [main] (held, or the active one under a waiting call), if any. */
    fun other(calls: List<CallSnapshot>, main: CallSnapshot?): CallSnapshot? =
        live(calls).filter { it.callId != main?.callId }.minWithOrNull(compareBy({ rank(it.state) }, { it.callId }))

    enum class Answer { ANSWER, HOLD_AND_ANSWER, END_AND_ANSWER }

    /**
     * How a ringing [main] can be answered: plainly, or (call waiting) with the active call held where it can be, or
     * ended first. A held call stays held: answering puts nothing else on hold.
     */
    fun answers(main: CallSnapshot, other: CallSnapshot?): List<Answer> = when {
        main.state != CallState.RINGING_IN -> emptyList()
        other == null || other.state != CallState.ACTIVE -> listOf(Answer.ANSWER)
        CallAction.HOLD in other.supportedActions -> listOf(Answer.HOLD_AND_ANSWER, Answer.END_AND_ANSWER)
        else -> listOf(Answer.END_AND_ANSWER)
    }

    /** Swap: one call active, the other held. */
    fun canSwap(main: CallSnapshot, other: CallSnapshot?): Boolean =
        main.state == CallState.ACTIVE && other?.state == CallState.HELD
}

/** The gateway's own call notification. */
object CallNotice {
    /**
     * Whether the notification may use `Notification.CallStyle`: only with a full-screen intent. The in-call service is
     * not a foreground service, and Android refuses a CallStyle notification without one of the two by throwing, which
     * in the original ended the whole app. (minSdk 33: the original's API-31 check always holds.)
     */
    fun usesCallStyle(fullScreen: Boolean): Boolean = fullScreen
}
