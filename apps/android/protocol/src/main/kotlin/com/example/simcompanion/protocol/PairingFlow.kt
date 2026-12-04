package com.example.simcompanion.protocol

/** One phone's pairing state (spec §11; ADR-0007 decision 8, PROPOSED). */
enum class PairingState { UNPAIRED, PENDING_LOCAL_CONSENT, VERIFYING_PEER, PAIRED, EXPIRED_PAIRING_ATTEMPT, REPAIR_REQUIRED, REVOKED }

sealed interface PairingEvent {
    /** The user started pairing on this phone: the gateway opened its window, the companion scanned a payload. */
    data object Begin : PairingEvent

    /** The window or the scanned payload expired or closed on failures, or the user did not confirm in time. */
    data object AttemptExpired : PairingEvent

    data object Cancel : PairingEvent

    /** A PAIRING session finished key confirmation; [code] is shown for the user to compare (PAIRING.md section 6). */
    data class KeyConfirmed(val code: String) : PairingEvent

    /** The user saw the same code on both phones. */
    data object UserConfirmed : PairingEvent

    /** The user saw different codes. */
    data object UserRejected : PairingEvent

    data object Unpair : PairingEvent

    /** The stored trust is there but does not open or decode. */
    data object TrustUnreadable : PairingEvent
}

/** What the app must do for a transition, in this order. */
enum class PairingAction {
    /** Erase the window's or the scanned payload's PSK. */
    ERASE_ATTEMPT,

    /** Drop the session's pinned peer key (in memory) and the stored one. */
    FORGET_PEER,

    /** Close the link session. */
    CLOSE_SESSION,

    /** Store the pinned peer key with this phone's static key (TrustStore / Keychain). */
    PERSIST_PEER,

    /** Delete the stored record; the next pairing makes a new static key. */
    CLEAR_TRUST,
}

/**
 * The pairing state machine (ADR-0007 decision 8): `UNPAIRED → PENDING_LOCAL_CONSENT → VERIFYING_PEER → PAIRED`, with
 * EXPIRED_PAIRING_ATTEMPT, REPAIR_REQUIRED and REVOKED. Trust is persisted only when the user confirms the code
 * (decision 7). A paired phone must be unpaired before it pairs again. An event that does not apply to the current
 * state is refused ([on] returns null) and changes nothing. Not thread-safe: the app drives it from one thread.
 */
class PairingFlow(initial: PairingState = PairingState.UNPAIRED) {
    data class Transition(val from: PairingState, val to: PairingState, val actions: List<PairingAction>)

    var state: PairingState = initial
        private set

    /** The confirmation code while VERIFYING_PEER, else null. */
    var code: String? = null
        private set

    fun on(event: PairingEvent): Transition? {
        val from = state
        val (to, actions) = next(from, event) ?: return null
        state = to
        code = if (to == PairingState.VERIFYING_PEER) (event as PairingEvent.KeyConfirmed).code else null
        return Transition(from, to, actions)
    }

    private fun next(s: PairingState, e: PairingEvent): Pair<PairingState, List<PairingAction>>? = when (e) {
        PairingEvent.Begin -> when (s) {
            PairingState.UNPAIRED, PairingState.EXPIRED_PAIRING_ATTEMPT, PairingState.REVOKED, PairingState.REPAIR_REQUIRED ->
                PairingState.PENDING_LOCAL_CONSENT to emptyList()
            else -> null
        }
        PairingEvent.AttemptExpired -> when (s) {
            PairingState.PENDING_LOCAL_CONSENT -> PairingState.EXPIRED_PAIRING_ATTEMPT to listOf(PairingAction.ERASE_ATTEMPT)
            PairingState.VERIFYING_PEER ->
                PairingState.EXPIRED_PAIRING_ATTEMPT to listOf(PairingAction.FORGET_PEER, PairingAction.CLOSE_SESSION)
            else -> null
        }
        PairingEvent.Cancel -> when (s) {
            PairingState.PENDING_LOCAL_CONSENT -> PairingState.UNPAIRED to listOf(PairingAction.ERASE_ATTEMPT)
            PairingState.VERIFYING_PEER -> PairingState.UNPAIRED to listOf(PairingAction.FORGET_PEER, PairingAction.CLOSE_SESSION)
            else -> null
        }
        is PairingEvent.KeyConfirmed -> when {
            s == PairingState.PENDING_LOCAL_CONSENT && CODE.matches(e.code) -> PairingState.VERIFYING_PEER to emptyList()
            else -> null
        }
        PairingEvent.UserConfirmed -> when (s) {
            PairingState.VERIFYING_PEER -> PairingState.PAIRED to listOf(PairingAction.PERSIST_PEER)
            else -> null
        }
        PairingEvent.UserRejected -> when (s) {
            PairingState.VERIFYING_PEER -> PairingState.UNPAIRED to listOf(PairingAction.FORGET_PEER, PairingAction.CLOSE_SESSION)
            else -> null
        }
        PairingEvent.Unpair -> when (s) {
            PairingState.PAIRED, PairingState.VERIFYING_PEER, PairingState.REPAIR_REQUIRED ->
                PairingState.REVOKED to listOf(PairingAction.FORGET_PEER, PairingAction.CLOSE_SESSION)
            else -> null
        }
        PairingEvent.TrustUnreadable -> when (s) {
            PairingState.UNPAIRED, PairingState.PAIRED -> PairingState.REPAIR_REQUIRED to listOf(PairingAction.CLEAR_TRUST)
            else -> null
        }
    }

    private companion object {
        val CODE = Regex("[0-9]{${PairingConstants.CONFIRMATION_CODE_DIGITS}}")
    }
}
