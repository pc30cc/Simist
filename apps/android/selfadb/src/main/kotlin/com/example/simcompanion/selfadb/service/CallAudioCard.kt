package com.example.simcompanion.selfadb.service

/**
 * The honest status model (WS-SELFADB component 7, docs/lab/CALL-AUDIO-2 §7): the one thing the home "call audio" card
 * renders. It composes the two machines that already exist — the connection [CallAudioState] from [CallAudioLifecycle]
 * (is the path up right now?) and the per-phone [CallAudioCapability] (what can this phone do, decided from evidence,
 * owner D41) — into a single card, so the UI never re-derives that precedence and cannot over-claim.
 *
 * Precedence, honest by construction:
 *  - A phone the evidence says cannot do call audio ([CallAudioCapability.Unsupported]) shows [NotSupported] whatever
 *    the connection is doing; its [CallAudioCapability.Reason] drives the copy (no route offered vs Android too old).
 *  - While connected and serving ([CallAudioState.ACTIVE]) but a real call has only ever opened one way
 *    ([CallAudioCapability.DownlinkOnly]), the card is [DownlinkOnly], never [Active]: the user is told their voice is
 *    not confirmed to reach the call.
 *  - Otherwise the card follows the connection state one-to-one.
 *
 * Pure (no Android, no strings): the app maps the card to the §7 Persian copy; this only decides which card.
 */
sealed interface CallAudioCard {
    data object NeedsSetup : CallAudioCard
    data object Pairing : CallAudioCard
    data object Connecting : CallAudioCard
    data object Active : CallAudioCard
    data object DownlinkOnly : CallAudioCard
    data object Degraded : CallAudioCard
    data object DisconnectedAfterReboot : CallAudioCard
    data class NotSupported(val reason: CallAudioCapability.Reason) : CallAudioCard

    companion object {
        fun of(state: CallAudioState, capability: CallAudioCapability): CallAudioCard {
            // The phone's own verdict that it cannot do call audio is authoritative over any connection state.
            if (capability is CallAudioCapability.Unsupported) return NotSupported(capability.reason)
            return when (state) {
                CallAudioState.NEEDS_SETUP -> NeedsSetup
                CallAudioState.PAIRING -> Pairing
                CallAudioState.CONNECTING -> Connecting
                CallAudioState.DEGRADED -> Degraded
                CallAudioState.DISCONNECTED_AFTER_REBOOT -> DisconnectedAfterReboot
                // The lifecycle's only route into NOT_SUPPORTED is the helper's UNSUPPORTED_SDK fault.
                CallAudioState.NOT_SUPPORTED -> NotSupported(CallAudioCapability.Reason.UNSUPPORTED_SDK)
                // Serving: show two-way only while a one-way call has not been the best we have seen on this phone.
                CallAudioState.ACTIVE -> if (capability is CallAudioCapability.DownlinkOnly) DownlinkOnly else Active
            }
        }
    }
}
