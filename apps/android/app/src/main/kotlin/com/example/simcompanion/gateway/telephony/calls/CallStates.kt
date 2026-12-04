// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/app/src/main/java/app/twotell/telecom/Calls.kt
package com.example.simcompanion.gateway.telephony.calls

import android.telecom.Call
import android.telecom.DisconnectCause

/**
 * Pure mapping from Telecom's integers to the call model (the original's `stateName`, `info` and capability reads,
 * on our states). minSdk 33: `Call.Details.getState` and `getCallDirection` always exist, so the original's
 * pre-Android-12 and pre-Android-10 branches are gone.
 */
object CallStates {
    // Call.STATE_AUDIO_PROCESSING (12) and STATE_SIMULATED_RINGING (13) are public since API 30.
    fun of(platformState: Int, disconnectCode: Int?): CallState = when (platformState) {
        Call.STATE_RINGING, Call.STATE_SIMULATED_RINGING -> CallState.RINGING_IN
        Call.STATE_DIALING, Call.STATE_PULLING_CALL -> CallState.DIALING
        Call.STATE_NEW, Call.STATE_CONNECTING, Call.STATE_SELECT_PHONE_ACCOUNT, Call.STATE_AUDIO_PROCESSING ->
            CallState.CONNECTING
        Call.STATE_ACTIVE -> CallState.ACTIVE
        Call.STATE_HOLDING -> CallState.HELD
        Call.STATE_DISCONNECTING -> CallState.ENDING
        Call.STATE_DISCONNECTED -> if (disconnectCode == DisconnectCause.ERROR) CallState.FAILED else CallState.ENDED
        else -> CallState.STATE_UNKNOWN
    }

    fun direction(platformDirection: Int): CallDirection = when (platformDirection) {
        Call.Details.DIRECTION_INCOMING -> CallDirection.INCOMING
        Call.Details.DIRECTION_OUTGOING -> CallDirection.OUTGOING
        else -> CallDirection.UNKNOWN
    }

    fun endCause(code: Int?): EndCause? = when (code) {
        null -> null
        DisconnectCause.UNKNOWN -> EndCause.UNKNOWN
        DisconnectCause.ERROR -> EndCause.ERROR
        DisconnectCause.LOCAL -> EndCause.LOCAL
        DisconnectCause.REMOTE -> EndCause.REMOTE
        DisconnectCause.CANCELED -> EndCause.CANCELED
        DisconnectCause.MISSED -> EndCause.MISSED
        DisconnectCause.REJECTED -> EndCause.REJECTED
        DisconnectCause.BUSY -> EndCause.BUSY
        DisconnectCause.RESTRICTED -> EndCause.RESTRICTED
        DisconnectCause.OTHER -> EndCause.OTHER
        DisconnectCause.CONNECTION_MANAGER_NOT_SUPPORTED -> EndCause.CONNECTION_MANAGER_NOT_SUPPORTED
        DisconnectCause.ANSWERED_ELSEWHERE -> EndCause.ANSWERED_ELSEWHERE
        DisconnectCause.CALL_PULLED -> EndCause.CALL_PULLED
        else -> EndCause.OTHER
    }

    /** Actions offered for a call in [state]; HOLD needs Telecom's CAPABILITY_HOLD ([canHold]). */
    fun actions(state: CallState, canHold: Boolean): Set<CallAction> = when (state) {
        CallState.RINGING_IN -> setOf(CallAction.ANSWER, CallAction.REJECT, CallAction.END)
        CallState.DIALING, CallState.CONNECTING -> setOf(CallAction.END)
        CallState.ACTIVE -> buildSet {
            add(CallAction.END); add(CallAction.DTMF)
            if (canHold) add(CallAction.HOLD)
        }
        CallState.HELD -> setOf(CallAction.END, CallAction.UNHOLD)
        CallState.ENDING, CallState.ENDED, CallState.FAILED -> emptySet()
        CallState.STATE_UNKNOWN -> setOf(CallAction.END)
    }
}
