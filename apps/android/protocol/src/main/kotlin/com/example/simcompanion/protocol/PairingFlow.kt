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

    /**
     * The paired peer unpaired and said so with Revoke, sealed in an authenticated session of this pairing in READY or
     * DEGRADED (ADR-0007 decision 10 amendment, PROPOSED; LinkDriver.Listener.onPeerRevoked). Only the companion applies
     * it, and only after its own check that the session is its stored pairing's (PeerRevokeGate); no unauthenticated
     * signal (a drop, a timeout, a record before authentication) ever leads here. The pin is forgotten and the session
     * closed; nothing else is deleted.
     */
    data object PeerRevoked : PairingEvent
}

/** What the app must do for a transition, in this order. */
enum class PairingAction {
    /**
     * Tell the peer with Revoke, sealed in the current session, before it closes: sent only in READY or DEGRADED of an
     * authenticated session (LinkDriver.sendRevokeIfOpen), otherwise nothing is sent. First in the list, so that it goes
     * out before CLOSE_SESSION's Close (ADR-0007 decision 10 amendment, PROPOSED).
     */
    SEND_REVOKE,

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
 * must be unpaired before it pairs again. Unpair while PAIRED tells the peer first ([PairingAction.SEND_REVOKE]); the
 * peer's Revoke ([PairingEvent.PeerRevoked]) forgets the pin and closes the session, only from PAIRED, and never clears
 * the stored record (ADR-0007 decision 10 amendment, PROPOSED). An event that does not apply to the current state is
 * refused ([on] returns null) and changes nothing. Not thread-safe: the app drives it from one thread.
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
            PairingState.PAIRED ->
                PairingState.REVOKED to listOf(PairingAction.SEND_REVOKE, PairingAction.FORGET_PEER, PairingAction.CLOSE_SESSION)
            // Keys lost: no session of this pairing can be authenticated, so there is nobody to tell.
            PairingState.REPAIR_REQUIRED -> PairingState.REVOKED to listOf(PairingAction.FORGET_PEER, PairingAction.CLOSE_SESSION)
            else -> null
        }
        PairingEvent.PeerRevoked -> when (s) {
            // The peer's Revoke: no SEND_REVOKE back, no CLEAR_TRUST (this phone's own key and its record stay).
            PairingState.PAIRED -> PairingState.REVOKED to listOf(PairingAction.FORGET_PEER, PairingAction.CLOSE_SESSION) // peer's Revoke
            else -> null
        }
        PairingEvent.TrustUnreadable -> when (s) {
            PairingState.UNPAIRED, PairingState.PAIRED -> PairingState.REPAIR_REQUIRED to listOf(PairingAction.CLEAR_TRUST)
            else -> null
        }
    }
}
