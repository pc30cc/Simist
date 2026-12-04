package com.example.simcompanion.protocol

/**
 * LK1 link lifecycle state machine (packages/protocol/LINK.md; master spec section 10).
 *
 * Pure and deterministic. It owns no clock, transport, crypto or storage: the driver performs
 * all I/O, arms the timer for the current timed state (durations in [LinkPolicy]), and feeds
 * results back as [LinkEvent]s. The machine returns the next state, the actions the driver must
 * take, and the user-facing indication.
 *
 * Asynchronous results carry the session epoch under which the driver started the work. The
 * epoch increments whenever a fresh connection attempt begins (entering CONNECTING, or a
 * successful reconnect re-entering AUTHENTICATING). An event whose epoch no longer matches is
 * ignored as stale, so a superseded connection's late callbacks cannot mutate the new session
 * (spec section 10: "A previous session's tasks must not mutate the new session").
 */
enum class LinkState {
    DISCONNECTED,
    DISCOVERING,
    CONNECTING,
    AUTHENTICATING,
    NEGOTIATING,
    READY,
    DEGRADED,
    RECONNECTING,
    REVOKED,
}

/** The timed phase a state represents; the driver arms `link.timeouts_ms[phase]` on entry. */
enum class LinkPhase { DISCOVERY, CONNECT, AUTHENTICATE, NEGOTIATE }

sealed interface LinkEvent {
    // User- or app-driven. Always evaluated against the current epoch (pass eventEpoch = null).
    data object StartDiscovery : LinkEvent
    data object Stop : LinkEvent
    data object Revoked : LinkEvent

    // Transport- or handshake-driven. The driver tags each with the epoch it was started under.
    data object PeerFound : LinkEvent
    data object Connected : LinkEvent
    data object Authenticated : LinkEvent
    data object Negotiated : LinkEvent
    data object QualityDropped : LinkEvent
    data object QualityRecovered : LinkEvent
    data object LinkLost : LinkEvent
    data object ReconnectSucceeded : LinkEvent
    data object ReconnectExhausted : LinkEvent

    /** The timer armed for the current state fired. */
    data object Timeout : LinkEvent

    /** A definitive (non-transient) failure of a phase. */
    data class Failed(val phase: LinkPhase) : LinkEvent
}

/** Side effects the driver must carry out, in order, for a transition. */
enum class LinkAction {
    START_SCAN,
    STOP_SCAN,
    OPEN_CONNECTION,
    BEGIN_HANDSHAKE,
    BEGIN_NEGOTIATION,
    ENTER_READY,
    SCHEDULE_RECONNECT,
    CLEANUP,
    ERASE_TRUST,
}

/** The user-visible status after a transition (UI maps it; the machine knows no UI). */
enum class LinkIndication { SEARCHING, CONNECTING, CONNECTED, DEGRADED, RECONNECTING, DISCONNECTED, REVOKED }

enum class LinkRejection { ILLEGAL_TRANSITION, STALE_EPOCH, TERMINAL }

class LinkStateMachine(initial: LinkState = LinkState.DISCONNECTED) {
    var state: LinkState = initial
        private set
    var epoch: Long = 0L
        private set

    data class Outcome(
        val accepted: Boolean,
        val from: LinkState,
        val to: LinkState,
        val actions: List<LinkAction> = emptyList(),
        val indication: LinkIndication? = null,
        val rejection: LinkRejection? = null,
    )

    private fun reject(reason: LinkRejection) = Outcome(false, state, state, rejection = reason)

    private fun go(
        to: LinkState,
        actions: List<LinkAction>,
        indication: LinkIndication?,
        bumpEpoch: Boolean = false,
    ): Outcome {
        val from = state
        if (bumpEpoch) epoch++
        state = to
        return Outcome(true, from, to, actions, indication)
    }

    /** Resources to release when leaving [s] on Stop/Revoke/teardown. */
    private fun cleanupFor(s: LinkState): List<LinkAction> = buildList {
        if (s == LinkState.DISCOVERING) add(LinkAction.STOP_SCAN)
        add(LinkAction.CLEANUP)
    }

    /**
     * Apply [event]. [eventEpoch] is the epoch the driver recorded when it began the async work
     * that produced the event; pass null for user-driven events. A non-null epoch that no longer
     * equals [epoch] is ignored as stale and nothing changes.
     */
    fun accept(event: LinkEvent, eventEpoch: Long? = null): Outcome {
        if (eventEpoch != null && eventEpoch != epoch) return reject(LinkRejection.STALE_EPOCH)

        // Global transitions valid from any state (except where noted).
        when (event) {
            is LinkEvent.Revoked ->
                return if (state == LinkState.REVOKED) {
                    reject(LinkRejection.ILLEGAL_TRANSITION)
                } else {
                    go(LinkState.REVOKED, cleanupFor(state) + LinkAction.ERASE_TRUST, LinkIndication.REVOKED, bumpEpoch = true)
                }
            is LinkEvent.Stop ->
                return when (state) {
                    LinkState.DISCONNECTED -> reject(LinkRejection.ILLEGAL_TRANSITION)
                    else -> go(LinkState.DISCONNECTED, cleanupFor(state), LinkIndication.DISCONNECTED, bumpEpoch = true)
                }
            else -> {}
        }

        return when (state) {
            LinkState.DISCONNECTED -> when (event) {
                is LinkEvent.StartDiscovery ->
                    go(LinkState.DISCOVERING, listOf(LinkAction.START_SCAN), LinkIndication.SEARCHING)
                else -> reject(LinkRejection.ILLEGAL_TRANSITION)
            }

            LinkState.DISCOVERING -> when (event) {
                is LinkEvent.PeerFound ->
                    go(LinkState.CONNECTING, listOf(LinkAction.STOP_SCAN, LinkAction.OPEN_CONNECTION), LinkIndication.CONNECTING, bumpEpoch = true)
                is LinkEvent.Timeout ->
                    go(LinkState.DISCONNECTED, listOf(LinkAction.STOP_SCAN, LinkAction.CLEANUP), LinkIndication.DISCONNECTED)
                else -> reject(LinkRejection.ILLEGAL_TRANSITION)
            }

            LinkState.CONNECTING -> when (event) {
                is LinkEvent.Connected ->
                    go(LinkState.AUTHENTICATING, listOf(LinkAction.BEGIN_HANDSHAKE), LinkIndication.CONNECTING)
                is LinkEvent.Timeout, is LinkEvent.LinkLost ->
                    go(LinkState.RECONNECTING, listOf(LinkAction.SCHEDULE_RECONNECT), LinkIndication.RECONNECTING)
                is LinkEvent.Failed ->
                    if (event.phase == LinkPhase.CONNECT) {
                        go(LinkState.RECONNECTING, listOf(LinkAction.SCHEDULE_RECONNECT), LinkIndication.RECONNECTING)
                    } else {
                        reject(LinkRejection.ILLEGAL_TRANSITION)
                    }
                else -> reject(LinkRejection.ILLEGAL_TRANSITION)
            }

            LinkState.AUTHENTICATING -> when (event) {
                is LinkEvent.Authenticated ->
                    go(LinkState.NEGOTIATING, listOf(LinkAction.BEGIN_NEGOTIATION), LinkIndication.CONNECTING)
                // A crypto/peer failure is definitive: discard state, do not retry with the same state.
                is LinkEvent.Failed ->
                    if (event.phase == LinkPhase.AUTHENTICATE) {
                        go(LinkState.DISCONNECTED, listOf(LinkAction.CLEANUP), LinkIndication.DISCONNECTED)
                    } else {
                        reject(LinkRejection.ILLEGAL_TRANSITION)
                    }
                // A timeout or dropped link is transient: reconnect and re-authenticate fresh.
                is LinkEvent.Timeout, is LinkEvent.LinkLost ->
                    go(LinkState.RECONNECTING, listOf(LinkAction.SCHEDULE_RECONNECT), LinkIndication.RECONNECTING)
                else -> reject(LinkRejection.ILLEGAL_TRANSITION)
            }

            LinkState.NEGOTIATING -> when (event) {
                is LinkEvent.Negotiated ->
                    go(LinkState.READY, listOf(LinkAction.ENTER_READY), LinkIndication.CONNECTED)
                // Version incompatibility (NV1 rejection) is definitive.
                is LinkEvent.Failed ->
                    if (event.phase == LinkPhase.NEGOTIATE) {
                        go(LinkState.DISCONNECTED, listOf(LinkAction.CLEANUP), LinkIndication.DISCONNECTED)
                    } else {
                        reject(LinkRejection.ILLEGAL_TRANSITION)
                    }
                is LinkEvent.Timeout, is LinkEvent.LinkLost ->
                    go(LinkState.RECONNECTING, listOf(LinkAction.SCHEDULE_RECONNECT), LinkIndication.RECONNECTING)
                else -> reject(LinkRejection.ILLEGAL_TRANSITION)
            }

            LinkState.READY -> when (event) {
                is LinkEvent.QualityDropped ->
                    go(LinkState.DEGRADED, emptyList(), LinkIndication.DEGRADED)
                is LinkEvent.LinkLost ->
                    go(LinkState.RECONNECTING, listOf(LinkAction.SCHEDULE_RECONNECT), LinkIndication.RECONNECTING)
                else -> reject(LinkRejection.ILLEGAL_TRANSITION)
            }

            LinkState.DEGRADED -> when (event) {
                is LinkEvent.QualityRecovered ->
                    go(LinkState.READY, emptyList(), LinkIndication.CONNECTED)
                // The degraded-grace timer expired: force a clean reconnect.
                is LinkEvent.Timeout, is LinkEvent.LinkLost ->
                    go(LinkState.RECONNECTING, listOf(LinkAction.SCHEDULE_RECONNECT), LinkIndication.RECONNECTING)
                else -> reject(LinkRejection.ILLEGAL_TRANSITION)
            }

            LinkState.RECONNECTING -> when (event) {
                // Transport re-established: always start a fresh authenticated session.
                is LinkEvent.ReconnectSucceeded ->
                    go(LinkState.AUTHENTICATING, listOf(LinkAction.BEGIN_HANDSHAKE), LinkIndication.CONNECTING, bumpEpoch = true)
                is LinkEvent.ReconnectExhausted ->
                    go(LinkState.DISCONNECTED, listOf(LinkAction.CLEANUP), LinkIndication.DISCONNECTED)
                else -> reject(LinkRejection.ILLEGAL_TRANSITION)
            }

            // Terminal: only Stop (handled above) leaves REVOKED, by returning to DISCONNECTED for re-pairing.
            LinkState.REVOKED -> reject(LinkRejection.TERMINAL)
        }
    }
}
