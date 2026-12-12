package com.example.simcompanion.gateway.callaudio

import android.Manifest
import android.os.Build
import androidx.annotation.StringRes
import com.example.simcompanion.callaudio.CallAudioRuntime
import com.example.simcompanion.callaudio.SelfAdbClient
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.shell.model.StatusTone
import com.example.simcompanion.selfadb.enable.EnableGuide
import com.example.simcompanion.selfadb.service.CallAudioCapability
import com.example.simcompanion.selfadb.service.CallAudioCard

/**
 * What the call-audio row and page show (WS-SELFADB S5-d; docs/lab/CALL-AUDIO-2-product-route.md §7, COPY-RULES
 * section 11): decided here from the route's [CallAudioRuntime.Snapshot] and the phone's two switches
 * ([EnableGuide.SetupFacts]), so the screens only draw. Pure, host-tested (CallAudioSetupPresenterTest).
 *
 * Honest by construction: the status follows [CallAudioCard] one to one (which already lets a one-way call outrank
 * "Ready" and the phone's own "not supported" outrank any connection state), "Ready" only while the helper serves, and
 * the availability pill is "In testing" whatever the status: G2-MEDIA is open (docs/GATES.md), so nothing here says call
 * audio works. The guide's steps are the user's own: every button opens a Settings page, none flips a switch
 * (ADR-0011 R9, owner D39).
 */
object CallAudioSetupPresenter {
    /** The route's status, as the row and the page's status card say it. */
    enum class Status(@StringRes val title: Int, @StringRes val body: Int, val tone: StatusTone) {
        NEEDS_SETUP(R.string.callaudio_status_needs_setup, R.string.callaudio_status_needs_setup_body, StatusTone.NEUTRAL),
        PAIRING(R.string.callaudio_status_pairing, R.string.callaudio_status_pairing_body, StatusTone.INFO),
        CONNECTING(R.string.callaudio_status_connecting, R.string.callaudio_status_connecting_body, StatusTone.INFO),
        READY(R.string.callaudio_status_ready, R.string.callaudio_status_ready_body, StatusTone.POSITIVE),
        ONE_WAY(R.string.callaudio_status_one_way, R.string.callaudio_status_one_way_body, StatusTone.ATTENTION),
        RECONNECTING(R.string.callaudio_status_reconnecting, R.string.callaudio_status_reconnecting_body, StatusTone.INFO),
        OFF_AFTER_RESTART(
            R.string.callaudio_status_off_after_restart,
            R.string.callaudio_status_off_after_restart_body,
            StatusTone.ATTENTION,
        ),
        NO_ROUTE(R.string.callaudio_status_not_supported, R.string.callaudio_status_no_route_body, StatusTone.NEUTRAL),
        ANDROID_TOO_OLD(R.string.callaudio_status_not_supported, R.string.callaudio_status_android_body, StatusTone.NEUTRAL),
    }

    fun status(card: CallAudioCard): Status = when (card) {
        CallAudioCard.NeedsSetup -> Status.NEEDS_SETUP
        CallAudioCard.Pairing -> Status.PAIRING
        CallAudioCard.Connecting -> Status.CONNECTING
        CallAudioCard.Active -> Status.READY
        CallAudioCard.DownlinkOnly -> Status.ONE_WAY
        CallAudioCard.Degraded -> Status.RECONNECTING
        CallAudioCard.DisconnectedAfterReboot -> Status.OFF_AFTER_RESTART
        is CallAudioCard.NotSupported -> when (card.reason) {
            CallAudioCapability.Reason.NO_ROUTE_OFFERED -> Status.NO_ROUTE
            CallAudioCapability.Reason.UNSUPPORTED_SDK -> Status.ANDROID_TOO_OLD
        }
    }

    /** The availability pill: "In testing" while G2-MEDIA is open, on every status (COPY-RULES section 11). */
    @StringRes
    val pill: Int = R.string.callaudio_pill_in_testing

    /**
     * A Settings page a setup step opens; the screen turns it into the [EnableGuide.SettingsTarget] intent. [beside]:
     * next to 2Tell in split screen where the phone can (the pairing step, S7 F4: the code must stay on screen while it
     * is typed into 2Tell).
     */
    enum class Action(@StringRes val label: Int, val target: EnableGuide.SettingsTarget, val beside: Boolean = false) {
        OPEN_ABOUT_PHONE(R.string.callaudio_open_about_phone, EnableGuide.SettingsTarget.DEVICE_INFO),
        OPEN_DEVELOPER_OPTIONS(R.string.callaudio_open_developer_options, EnableGuide.SettingsTarget.DEVELOPER_OPTIONS),
        OPEN_SETTINGS_BESIDE(R.string.callaudio_open_beside, EnableGuide.SettingsTarget.DEVELOPER_OPTIONS, beside = true),
    }

    /**
     * The single next thing to do while there is no pairing ([EnableGuide.step]): its words, the page its button opens
     * (null while the app works), and whether the pairing code box shows.
     */
    enum class Step(@StringRes val title: Int, @StringRes val body: Int, val action: Action?, val codeEntry: Boolean) {
        DEVELOPER_OPTIONS(R.string.callaudio_step_developer_title, R.string.callaudio_step_developer_body, Action.OPEN_ABOUT_PHONE, false),
        WIRELESS_DEBUGGING(R.string.callaudio_step_wireless_title, R.string.callaudio_step_wireless_body, Action.OPEN_DEVELOPER_OPTIONS, false),
        PAIR(R.string.callaudio_step_pair_title, R.string.callaudio_step_pair_body, Action.OPEN_SETTINGS_BESIDE, true),
        PAIRING(R.string.callaudio_step_pairing_title, R.string.callaudio_step_pairing_body, null, false),
    }

    /** The step to show, or null once paired (the route then owns connect and reconnect; the status card says how). */
    fun step(facts: EnableGuide.SetupFacts): Step? = when (EnableGuide.step(facts)) {
        EnableGuide.SetupStep.ENABLE_DEVELOPER_OPTIONS -> Step.DEVELOPER_OPTIONS
        EnableGuide.SetupStep.ENABLE_WIRELESS_DEBUGGING -> Step.WIRELESS_DEBUGGING
        EnableGuide.SetupStep.OPEN_PAIRING -> Step.PAIR
        EnableGuide.SetupStep.PAIRING -> Step.PAIRING
        EnableGuide.SetupStep.READY -> null
    }

    /** One line of the setup checklist: its words and how far it is. */
    data class ChecklistRow(@StringRes val title: Int, val status: EnableGuide.MilestoneStatus)

    fun checklist(facts: EnableGuide.SetupFacts): List<ChecklistRow> = EnableGuide.plan(facts).map { item ->
        val title = when (item.milestone) {
            EnableGuide.Milestone.DEVELOPER_OPTIONS -> R.string.callaudio_check_developer
            EnableGuide.Milestone.WIRELESS_DEBUGGING -> R.string.callaudio_check_wireless
            EnableGuide.Milestone.PAIRED -> R.string.callaudio_check_paired
        }
        ChecklistRow(title, item.status)
    }

    /** The words for a checklist row's state (never colour alone, spec section 21). */
    @StringRes
    fun checklistState(status: EnableGuide.MilestoneStatus): Int = when (status) {
        EnableGuide.MilestoneStatus.DONE -> R.string.callaudio_check_done
        EnableGuide.MilestoneStatus.CURRENT -> R.string.callaudio_check_current
        EnableGuide.MilestoneStatus.PENDING -> R.string.callaudio_check_pending
    }

    fun checklistTone(status: EnableGuide.MilestoneStatus): StatusTone = when (status) {
        EnableGuide.MilestoneStatus.DONE -> StatusTone.POSITIVE
        EnableGuide.MilestoneStatus.CURRENT -> StatusTone.ATTENTION
        EnableGuide.MilestoneStatus.PENDING -> StatusTone.NEUTRAL
    }

    /** What a pairing attempt's answer says; null for a pairing that went through (the status then moves on). */
    @StringRes
    fun pairMessage(result: SelfAdbClient.PairResult): Int? = when (result) {
        SelfAdbClient.PairResult.Paired -> null
        SelfAdbClient.PairResult.BadCode -> R.string.callaudio_pair_bad_code
        SelfAdbClient.PairResult.NoPairingService -> R.string.callaudio_pair_no_dialog
        SelfAdbClient.PairResult.WrongCode -> R.string.callaudio_pair_wrong_code
        is SelfAdbClient.PairResult.Failed -> R.string.callaudio_pair_failed
    }

    /** Android 17's permission to see services on the local network (NsdManager finds adbd's services with it). */
    const val LOCAL_NETWORK = "android.permission.ACCESS_LOCAL_NETWORK"

    /** The Android version that brought [LOCAL_NETWORK]. */
    const val LOCAL_NETWORK_SDK = 37

    /**
     * The permissions to ask for when the person starts pairing, before Settings opens (S7 F1/F2): notifications on
     * Android 13+, so the code's reply box can show over Settings, and [LOCAL_NETWORK] on Android 17+, without which
     * discovery finds no pairing or connect service (EV-SELFADB-PROBE-1). Only those not granted yet; empty on older
     * phones and once both are granted. A refusal is the person's: the page then still has its own code box.
     */
    fun permissionsToAsk(sdk: Int, granted: (String) -> Boolean): List<String> = buildList {
        if (sdk >= Build.VERSION_CODES.TIRAMISU && !granted(Manifest.permission.POST_NOTIFICATIONS)) {
            add(Manifest.permission.POST_NOTIFICATIONS)
        }
        if (sdk >= LOCAL_NETWORK_SDK && !granted(LOCAL_NETWORK)) add(LOCAL_NETWORK)
    }

    /** The six digits of a typed or dictated code (spaces and dashes dropped); null unless exactly six. */
    fun code(typed: CharSequence?): String? {
        if (typed == null || typed.any { it !in '0'..'9' && it != ' ' && it != '-' }) return null
        return typed.filter { it in '0'..'9' }.toString().takeIf { it.length == 6 }
    }

    /**
     * The switch under the status card once paired: on or off, and the line under it. While the switch is on but
     * Android has not yet let this app write the setting (it is granted over the route at the next connect), it says
     * so instead of promising a re-enable that cannot happen yet.
     */
    @StringRes
    fun autoReEnableNote(snapshot: CallAudioRuntime.Snapshot): Int = when {
        !snapshot.autoReEnable -> R.string.callaudio_auto_off_note
        snapshot.canWriteSecureSettings -> R.string.callaudio_auto_on_note
        else -> R.string.callaudio_auto_pending_note
    }
}
