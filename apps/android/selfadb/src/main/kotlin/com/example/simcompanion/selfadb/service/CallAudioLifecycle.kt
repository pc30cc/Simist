package com.example.simcompanion.selfadb.service

/**
 * The gateway's call-audio lifecycle (WS-SELFADB S3, docs/lab/CALL-AUDIO-2-product-route.md §4 item 6 and §7) as a
 * pure state machine: [reduce] takes the current [Model] and one [Event] and returns the next model plus the
 * [Effect]s the Android service must carry out. Nothing here touches Android, the network or a clock: each wait is a
 * [Effect.StartTimer] with a token, and a [Event.Timer] whose token is not the current one is ignored.
 *
 * Honesty rule (§7): [CallAudioState.ACTIVE] is entered **only** on [Event.HelperReady] while a connect is under way,
 * i.e. after the helper itself answered with a valid HELLO over our own adb connection.
 *
 * Re-enable rule (owner decision 2026-12-08, §5): the app never performs the **first** enablement. It turns Wireless
 * debugging back on only when the user's automatic switch is on (the default), the app holds WRITE_SECURE_SETTINGS
 * (granted once by the user during setup), our key is paired, and the **system** turned debugging off — after a
 * restart, or because the phone left Wi-Fi (Android then turns Wireless debugging off itself). When the user turns it
 * off in Settings while Wi-Fi stays up, the app leaves it off ([CallAudioState.NEEDS_SETUP]). Which of the two
 * happened is decided by Wi-Fi: the settings change and the Wi-Fi loss reach the app in either order, so an "off"
 * with Wi-Fi still up waits [OFF_GRACE_MILLIS] for a Wi-Fi loss before it counts as the user's.
 */
object CallAudioLifecycle {
    /** Backoff for reconnecting after a loss: 1 s, 2 s, 4 s … capped at 60 s. */
    const val RETRY_BASE_MILLIS = 1_000L
    const val RETRY_MAX_MILLIS = 60_000L
    /** How long to wait for Wireless debugging to come up after the app re-enabled it. */
    const val REENABLE_TIMEOUT_MILLIS = 20_000L
    /** How long a connect attempt (discovery + TLS + helper HELLO) may take before it counts as failed. */
    const val CONNECT_TIMEOUT_MILLIS = 30_000L
    /** How long an "off" with Wi-Fi up waits for the matching Wi-Fi loss before it counts as the user's. */
    const val OFF_GRACE_MILLIS = 5_000L

    fun retryDelay(attempt: Int): Long {
        require(attempt >= 1)
        val shift = minOf(attempt - 1, 16)
        return minOf(RETRY_BASE_MILLIS shl shift, RETRY_MAX_MILLIS)
    }

    /** Who turned Wireless debugging off, as far as the app can tell. */
    enum class OffCause { NONE, UNDECIDED, SYSTEM, USER }

    /** What the service is waiting for (each with its timer, except [NONE]). */
    enum class Pending { NONE, GRACE, REENABLE, CONNECT, BACKOFF }

    data class Model(
        val state: CallAudioState = CallAudioState.NEEDS_SETUP,
        /** Our adb key is paired with this phone's adbd (the stored pairing record exists). */
        val paired: Boolean = false,
        /** The Wireless debugging setting as last observed. */
        val debuggingOn: Boolean = false,
        val wifiConnected: Boolean = false,
        /** The user's switch (Settings → call audio → "turn back on automatically"); on by default. */
        val autoReEnable: Boolean = true,
        /** The app holds WRITE_SECURE_SETTINGS (granted during setup). */
        val canWriteSecureSettings: Boolean = false,
        val offCause: OffCause = OffCause.NONE,
        /** Started after a phone restart and not yet linked since. */
        val afterBoot: Boolean = false,
        /** A re-enable was tried and debugging did not come up; not tried again until the facts change. */
        val reEnableGaveUp: Boolean = false,
        val pending: Pending = Pending.NONE,
        val attempt: Int = 0,
        /** The token of the current timer; a timer event with another token is stale. */
        val timer: Int = 0,
        /** The helper said this phone has no call-audio route; sticky until the next [Event.Started]. */
        val unsupported: Boolean = false,
    )

    sealed interface Event {
        /** The service started (app start, or BOOT_COMPLETED with [afterBoot]). */
        data class Started(
            val paired: Boolean,
            val debuggingOn: Boolean,
            val wifiConnected: Boolean,
            val autoReEnable: Boolean,
            val canWriteSecureSettings: Boolean,
            val afterBoot: Boolean,
        ) : Event

        data class DebuggingChanged(val on: Boolean) : Event
        data class WifiChanged(val connected: Boolean) : Event
        data class AutoReEnableChanged(val on: Boolean) : Event
        data object PairingStarted : Event
        data object PairingSucceeded : Event
        data object PairingFailed : Event
        /** The user unpaired in the app, or adbd no longer knows our key (connect said "not authorized"). */
        data object PairingLost : Event
        /** The helper answered with a valid HELLO (the only way into [CallAudioState.ACTIVE]). */
        data object HelperReady : Event
        /** The helper said this phone has no call-audio route (FAULT UNSUPPORTED_SDK). */
        data object HelperUnsupported : Event
        /** A connect attempt failed (no endpoint found, TLS/adb error, helper not answering) — transient. */
        data object ConnectFailed : Event
        /** A working link dropped (adb stream closed, helper died, ping unanswered). */
        data object Lost : Event
        /** The settings write to re-enable debugging failed (the permission is gone). */
        data object ReEnableFailed : Event
        /** WRITE_SECURE_SETTINGS was granted over our own adb during setup (after [Started] read it as missing). */
        data object SecureSettingsGranted : Event
        data class Timer(val token: Int) : Event
    }

    sealed interface Effect {
        /** Find adbd's `_adb-tls-connect._tcp` port on this phone, connect with our key, start the helper. */
        data object Connect : Effect
        /** `adb_wifi_enabled = 1` through WRITE_SECURE_SETTINGS. */
        data object ReEnableDebugging : Effect
        data class StartTimer(val token: Int, val delayMillis: Long) : Effect
        /** Close the helper link and the adb connection (if any). */
        data object Disconnect : Effect
        /** Delete our pairing record. */
        data object ForgetPairing : Effect
    }

    fun reduce(m: Model, e: Event): Pair<Model, List<Effect>> = when (e) {
        is Event.Started -> settle(
            m.copy(
                state = CallAudioState.NEEDS_SETUP, paired = e.paired, debuggingOn = e.debuggingOn, wifiConnected = e.wifiConnected,
                autoReEnable = e.autoReEnable, canWriteSecureSettings = e.canWriteSecureSettings, afterBoot = e.afterBoot,
                // Off at a plain start: nobody can tell who did it, so it counts as the user's (never auto-enabled).
                offCause = when { e.debuggingOn -> OffCause.NONE; e.afterBoot -> OffCause.SYSTEM; else -> OffCause.USER },
                reEnableGaveUp = false, pending = Pending.NONE, attempt = 0, unsupported = false,
            ),
            listOf(Effect.Disconnect),
        )

        is Event.DebuggingChanged -> when {
            e.on == m.debuggingOn -> m to emptyList()
            e.on -> settle(
                m.copy(
                    debuggingOn = true, offCause = OffCause.NONE, reEnableGaveUp = false,
                    pending = if (m.pending == Pending.REENABLE || m.pending == Pending.GRACE) Pending.NONE else m.pending,
                ),
            )
            // Nothing linked to lose: no pairing yet, an unsupported phone, or the pairing flow (it fails on its own).
            !m.paired || m.unsupported || m.state == CallAudioState.PAIRING ->
                settle(m.copy(debuggingOn = false, offCause = OffCause.USER, pending = Pending.NONE))
            m.afterBoot || !m.wifiConnected -> settle(m.copy(debuggingOn = false, offCause = OffCause.SYSTEM, pending = Pending.NONE), listOf(Effect.Disconnect))
            else -> {
                // Wi-Fi still up: wait briefly for the Wi-Fi loss that would make it the system's doing.
                val next = m.copy(debuggingOn = false, offCause = OffCause.UNDECIDED, pending = Pending.GRACE, timer = m.timer + 1)
                next.copy(state = CallAudioState.DEGRADED) to listOf(Effect.Disconnect, Effect.StartTimer(next.timer, OFF_GRACE_MILLIS))
            }
        }

        is Event.WifiChanged -> when {
            e.connected == m.wifiConnected -> m to emptyList()
            e.connected -> settle(m.copy(wifiConnected = true, reEnableGaveUp = false))
            else -> {
                val wasLinked = m.pending == Pending.CONNECT || m.state == CallAudioState.ACTIVE
                // An "off" still waiting for its cause was the system's: the Wi-Fi loss came second. If debugging is
                // still on, the "off" that Android sends next arrives with Wi-Fi down and is classified the same way.
                val cause = if (m.offCause == OffCause.UNDECIDED) OffCause.SYSTEM else m.offCause
                settle(m.copy(wifiConnected = false, offCause = cause, pending = Pending.NONE), if (wasLinked) listOf(Effect.Disconnect) else emptyList())
            }
        }

        is Event.AutoReEnableChanged -> settle(m.copy(autoReEnable = e.on, reEnableGaveUp = false))

        Event.PairingStarted -> if (m.unsupported) {
            m to emptyList()
        } else {
            m.copy(state = CallAudioState.PAIRING, pending = Pending.NONE, timer = m.timer + 1) to listOf(Effect.Disconnect)
        }

        Event.PairingSucceeded -> evaluate(leavePairing(m).copy(paired = true, attempt = 0))
        Event.PairingFailed -> evaluate(leavePairing(m))
        Event.PairingLost -> evaluate(leavePairing(m).copy(paired = false, attempt = 0, pending = Pending.NONE), listOf(Effect.ForgetPairing, Effect.Disconnect))

        Event.HelperReady -> if (m.pending == Pending.CONNECT) {
            m.copy(state = CallAudioState.ACTIVE, pending = Pending.NONE, attempt = 0, afterBoot = false, timer = m.timer + 1) to emptyList()
        } else {
            // A late answer to an attempt the model already gave up on: drop that link.
            m to listOf(Effect.Disconnect)
        }

        Event.HelperUnsupported -> m.copy(state = CallAudioState.NOT_SUPPORTED, unsupported = true, pending = Pending.NONE, timer = m.timer + 1) to
            listOf(Effect.Disconnect)

        Event.ConnectFailed -> if (m.pending == Pending.CONNECT) backoff(m) else m to emptyList()
        Event.Lost -> if (m.state == CallAudioState.ACTIVE) backoff(m) else m to emptyList()

        Event.SecureSettingsGranted -> settle(m.copy(canWriteSecureSettings = true, reEnableGaveUp = false))

        Event.ReEnableFailed -> {
            val next = m.copy(canWriteSecureSettings = false, pending = if (m.pending == Pending.REENABLE) Pending.NONE else m.pending)
            settle(next)
        }

        is Event.Timer -> if (e.token != m.timer) m to emptyList() else onTimer(m)
    }

    private fun onTimer(m: Model): Pair<Model, List<Effect>> = when (m.pending) {
        Pending.GRACE -> settle(m.copy(offCause = OffCause.USER, pending = Pending.NONE))
        Pending.REENABLE -> settle(m.copy(reEnableGaveUp = true, pending = Pending.NONE))
        Pending.CONNECT -> backoff(m)
        Pending.BACKOFF -> settle(m.copy(pending = Pending.NONE))
        Pending.NONE -> m to emptyList()
    }

    private fun leavePairing(m: Model): Model = if (m.state == CallAudioState.PAIRING) m.copy(state = CallAudioState.NEEDS_SETUP) else m

    private fun backoff(m: Model): Pair<Model, List<Effect>> {
        val attempt = m.attempt + 1
        val next = m.copy(state = CallAudioState.DEGRADED, pending = Pending.BACKOFF, attempt = attempt, timer = m.timer + 1)
        return next to listOf(Effect.Disconnect, Effect.StartTimer(next.timer, retryDelay(attempt)))
    }

    /** Facts changed: re-decide, unless the user is in the middle of pairing (that flow ends with its own event). */
    private fun settle(m: Model, pre: List<Effect> = emptyList()): Pair<Model, List<Effect>> =
        if (m.state == CallAudioState.PAIRING) m to pre else evaluate(m, pre)

    /**
     * Decides the state from the facts in [m] and starts the next wait (a re-enable or a connect) when the facts allow
     * one and none of that kind is under way. A pending GRACE or BACKOFF is left to run.
     */
    private fun evaluate(m: Model, pre: List<Effect> = emptyList()): Pair<Model, List<Effect>> {
        fun at(state: CallAudioState) = stay(m.copy(pending = Pending.NONE), state, pre)
        if (m.unsupported) return at(CallAudioState.NOT_SUPPORTED)
        if (!m.paired) return at(CallAudioState.NEEDS_SETUP)
        if (m.pending == Pending.GRACE) return stay(m, CallAudioState.DEGRADED, pre)
        if (!m.debuggingOn) {
            if (m.offCause != OffCause.SYSTEM) return at(CallAudioState.NEEDS_SETUP)
            val restOn = if (m.afterBoot) CallAudioState.DISCONNECTED_AFTER_REBOOT else CallAudioState.NEEDS_SETUP
            if (!m.wifiConnected) return at(if (m.afterBoot) CallAudioState.DISCONNECTED_AFTER_REBOOT else CallAudioState.DEGRADED)
            if (!(m.autoReEnable && m.canWriteSecureSettings) || m.reEnableGaveUp) return at(restOn)
            if (m.pending == Pending.REENABLE) return stay(m, CallAudioState.CONNECTING, pre)
            val next = m.copy(pending = Pending.REENABLE, timer = m.timer + 1)
            return next.copy(state = CallAudioState.CONNECTING) to pre + listOf(Effect.ReEnableDebugging, Effect.StartTimer(next.timer, REENABLE_TIMEOUT_MILLIS))
        }
        if (!m.wifiConnected) return at(CallAudioState.DEGRADED)
        if (m.state == CallAudioState.ACTIVE && m.pending == Pending.NONE) return m to pre
        if (m.pending == Pending.CONNECT) return stay(m, CallAudioState.CONNECTING, pre)
        if (m.pending == Pending.BACKOFF) return stay(m, CallAudioState.DEGRADED, pre)
        val next = m.copy(pending = Pending.CONNECT, timer = m.timer + 1)
        return next.copy(state = CallAudioState.CONNECTING) to pre + listOf(Effect.Connect, Effect.StartTimer(next.timer, CONNECT_TIMEOUT_MILLIS))
    }

    /** Moves to [state]; a running wait keeps its timer, otherwise any old timer goes stale. */
    private fun stay(m: Model, state: CallAudioState, pre: List<Effect>): Pair<Model, List<Effect>> =
        (if (m.pending == Pending.NONE) m.copy(state = state, timer = m.timer + 1) else m.copy(state = state)) to pre
}

/** The home "call audio" card's states (CALL-AUDIO-2 §7); each has honest copy. */
enum class CallAudioState {
    NEEDS_SETUP,
    PAIRING,
    CONNECTING,
    ACTIVE,
    DEGRADED,
    DISCONNECTED_AFTER_REBOOT,
    NOT_SUPPORTED,
}
