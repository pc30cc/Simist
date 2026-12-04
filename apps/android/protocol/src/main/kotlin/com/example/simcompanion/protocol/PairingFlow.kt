package com.example.simcompanion.protocol

/**
 * One phone's pairing state (spec §11; ADR-0007 decision 8, revision 2). The spec's VERIFYING_PEER step is the
 * handshake's key confirmation, which runs inside the session started in PENDING_LOCAL_CONSENT; since revision 2 no
 * phone waits in a separate state for a person to compare codes (DECISIONS D15, 2026-12-04).
 */
enum class PairingState { UNPAIRED, PENDING_LOCAL_CONSENT, PAIRED, EXPIRED_PAIRING_ATTEMPT, REPAIR_REQUIRED, REVOKED }

sealed interface PairingEvent {
    /** The user started pairing on this phone: the gateway opened its window, the companion scanned a payload. */
    data object Begin : PairingEvent

    /** The window or the scanned payload expired or closed on failures. */
    data object AttemptExpired : PairingEvent

    data object Cancel : PairingEvent

    /**
     * A PAIRING session finished key confirmation (LINK.md 5.2): the peer proved the QR's PSK and its static key, this
     * phone opened the peer's first transport record, and the session is READY. The peer is stored now.
     */
    data object KeyConfirmed : PairingEvent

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
 * The pairing state machine (ADR-0007 decision 8, revision 2): `UNPAIRED → PENDING_LOCAL_CONSENT → PAIRED`, with
 * EXPIRED_PAIRING_ATTEMPT, REPAIR_REQUIRED and REVOKED. Trust is persisted only when a PAIRING session finished key
 * confirmation ([PairingEvent.KeyConfirmed]); nothing a person taps and no debug switch stores a peer. A paired phone
 * must be unpaired before it pairs again. An event that does not apply to the current state is refused ([on] returns
 * null) and changes nothing. Not thread-safe: the app drives it from one thread.
 */
class PairingFlow(initial: PairingState = PairingState.UNPAIRED) {
    data class Transition(val from: PairingState, val to: PairingState, val actions: List<PairingAction>)

    var state: PairingState = initial
        private set

    fun on(event: PairingEvent): Transition? {
        val from = state
        val (to, actions) = next(from, event) ?: return null
        state = to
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
            else -> null
        }
        PairingEvent.Cancel -> when (s) {
            PairingState.PENDING_LOCAL_CONSENT -> PairingState.UNPAIRED to listOf(PairingAction.ERASE_ATTEMPT)
            else -> null
        }
        PairingEvent.KeyConfirmed -> when (s) {
            PairingState.PENDING_LOCAL_CONSENT -> PairingState.PAIRED to listOf(PairingAction.ERASE_ATTEMPT, PairingAction.PERSIST_PEER)
            else -> null
        }
        PairingEvent.Unpair -> when (s) {
            PairingState.PAIRED, PairingState.REPAIR_REQUIRED ->
                PairingState.REVOKED to listOf(PairingAction.FORGET_PEER, PairingAction.CLOSE_SESSION)
            else -> null
        }
        PairingEvent.TrustUnreadable -> when (s) {
            PairingState.UNPAIRED, PairingState.PAIRED -> PairingState.REPAIR_REQUIRED to listOf(PairingAction.CLEAR_TRUST)
            else -> null
        }
    }
}
