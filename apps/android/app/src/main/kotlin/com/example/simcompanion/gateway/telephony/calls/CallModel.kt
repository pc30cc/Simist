package com.example.simcompanion.gateway.telephony.calls

/**
 * Observed call state (spec §16 "State model"). Transport state and cellular call state are separate: this is only
 * what Android's Telecom reports for the carrier call.
 *
 * Not produced: IDLE (no call means no record), OUTGOING_REQUESTED (that is the CALL_PLACE operation's journal state)
 * and RINGING_OUT (Telecom does not tell an outgoing call that rings at the far end from one still dialing).
 */
enum class CallState {
    RINGING_IN, DIALING, CONNECTING, ACTIVE, HELD, ENDING, ENDED, FAILED, STATE_UNKNOWN;

    val ended: Boolean get() = this == ENDED || this == FAILED
}

enum class CallDirection { INCOMING, OUTGOING, UNKNOWN }

/** How a call ended (Telecom's `DisconnectCause` code, without its free-text reason or label). */
enum class EndCause {
    UNKNOWN, ERROR, LOCAL, REMOTE, CANCELED, MISSED, REJECTED, BUSY, RESTRICTED, OTHER, CONNECTION_MANAGER_NOT_SUPPORTED,
    ANSWERED_ELSEWHERE, CALL_PULLED,
}

/** What the companion may offer for a call right now (spec §16 "Only expose actions actually supported"). */
enum class CallAction { ANSWER, REJECT, END, HOLD, UNHOLD, DTMF }

/** The end tone a client plays: what Android's own phone app would play for how the call ended. */
enum class EndTone { BUSY, CONGESTION, ENDED }

/**
 * The gateway's authoritative record of one call (spec §16 "Authoritative call record"). [callId] is opaque and issued
 * here; [revision] grows with every published change, so a late event never overwrites a newer one. The number is
 * kept for the companion's display (it is the user's own data); it is never logged.
 */
data class CallSnapshot(
    val callId: String,
    val revision: Long,
    val direction: CallDirection,
    val state: CallState,
    /** Android subscription id of the call's SIM, null when not mapped (another app's account, unknown). */
    val subscriptionId: Int?,
    val number: String?,
    val supportedActions: Set<CallAction>,
    /** Wall-clock time Telecom gives for the connection, null before the call connects. */
    val connectedAtWallMillis: Long?,
    val endCause: EndCause?,
    val endTone: EndTone?,
    /** The CALL_PLACE operation that produced this call, when it came from the companion. */
    val originatingOperationId: String?,
)

/** Receives every published call change, in revision order per call. */
fun interface CallObserver {
    fun onCall(snapshot: CallSnapshot)
}
