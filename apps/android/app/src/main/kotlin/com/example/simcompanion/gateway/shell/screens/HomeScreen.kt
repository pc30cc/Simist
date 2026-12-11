package com.example.simcompanion.gateway.shell.screens

import androidx.annotation.DrawableRes
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.ListItemShapes
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.media.CallAudioSetupUi
import com.example.simcompanion.gateway.shell.ShellActions
import com.example.simcompanion.gateway.shell.ShellFacts
import com.example.simcompanion.gateway.shell.model.DeviceCardPresenter
import com.example.simcompanion.gateway.shell.model.GatewaySetupFlow
import com.example.simcompanion.gateway.shell.model.GatewayStatus
import com.example.simcompanion.gateway.shell.model.PermissionChecklist
import com.example.simcompanion.gateway.shell.model.ServedFeatures
import com.example.simcompanion.gateway.shell.model.ShellAvailability
import com.example.simcompanion.gateway.shell.model.StatusTone
import com.example.simcompanion.gateway.ui.UnpairConfirmation
import com.example.simcompanion.gateway.ui.components.SectionHeader
import com.example.simcompanion.gateway.ui.components.ShellButton
import com.example.simcompanion.gateway.ui.components.ShellButtonStyle
import com.example.simcompanion.gateway.ui.components.ShellGroup
import com.example.simcompanion.gateway.ui.components.ShellRow
import com.example.simcompanion.gateway.ui.components.StatusLabel
import com.example.simcompanion.gateway.ui.components.UnavailableRow
import com.example.simcompanion.gateway.ui.components.colors
import com.example.simcompanion.protocol.PairingState

/**
 * Home, the gateway shell's status board (D17-UI-PLAN.md section 9; D37: a standard Material 3 page). A status card on
 * top with a symbol, a word and one action at most ([GatewayStatus]; "Linked to your iPhone" only for the paired LK1
 * session when READY), read out as a polite live region; then grouped list rows: the iPhone (with Forget this iPhone)
 * and the battery, the SIM cards, what the iPhone can use (exactly what the router serves, [ServedFeatures]) and call
 * audio ("Not yet"), and Refresh. Refreshed when the screen comes back and by Refresh; no polling, no animation, the
 * screen is not kept on. Settings sits in the top bar.
 */
@Composable
fun HomeScreen(
    facts: ShellFacts,
    actions: ShellActions,
    onSettings: () -> Unit,
    onShowPairing: () -> Unit,
    onCallAudio: () -> Unit = {},
) {
    val status = facts.status
    ShellPage(
        title = stringResource(GatewaySetupFlow.Step.HOME.title),
        onBack = null,
        actions = { TopBarIcon(R.drawable.ic_shell_settings, stringResource(R.string.shell_settings_title), onSettings) },
    ) {
        PreviewNote()
        StatusHero(status) { action -> heroAction(action, facts, actions, onShowPairing) }
        PhoneGroup(facts, actions)
        SimSection(facts, actions)
        FeaturesSection(facts, actions)
        CallAudioSection(facts.callAudio, onCallAudio)
        ShellButton(stringResource(R.string.shell_refresh), actions.refresh, style = ShellButtonStyle.OUTLINED)
    }
}

/** What each hero action does: the link controller, the pairing, a system page, or the Pair step. */
internal fun heroAction(action: GatewayStatus.Action, facts: ShellFacts, actions: ShellActions, onShowPairing: () -> Unit) {
    when (action) {
        GatewayStatus.Action.ALLOW_NEARBY -> {
            val ask = PermissionChecklist.request(PermissionChecklist.Item.NEARBY, facts.permissions)
            if (ask.isEmpty()) actions.openAppSettings() else actions.requestPermissions(ask)
        }
        GatewayStatus.Action.TURN_ON_BLUETOOTH -> actions.turnOnBluetooth()
        GatewayStatus.Action.SHOW_CODE -> onShowPairing()
        GatewayStatus.Action.PAIR -> {
            actions.pair()
            onShowPairing()
        }
        GatewayStatus.Action.OPEN_DEVELOPMENT_SCREENS -> actions.openDevelopmentScreens()
        GatewayStatus.Action.TURN_ON_LINK -> actions.turnOnLink()
        GatewayStatus.Action.RESTART_LINK -> actions.restartLink()
    }
}

/** The symbol of each status; the title always says it in words too, and [StatusTone.of] gives its colours. */
@DrawableRes
internal fun heroIcon(status: GatewayStatus): Int = when (status) {
    GatewayStatus.PERMISSIONS_NEEDED, GatewayStatus.PAIR_AGAIN -> R.drawable.ic_shell_warning
    GatewayStatus.BLUETOOTH_OFF -> R.drawable.ic_shell_nearby
    GatewayStatus.PAIRING, GatewayStatus.PAIRING_VERIFYING -> R.drawable.ic_shell_qr
    GatewayStatus.NOT_PAIRED -> R.drawable.ic_shell_phone
    GatewayStatus.DEVELOPMENT_TEST -> R.drawable.ic_shell_info
    GatewayStatus.LINK_OFF -> R.drawable.ic_shell_link
    GatewayStatus.LINK_FAILED -> R.drawable.ic_shell_error
    GatewayStatus.WAITING -> R.drawable.ic_shell_hourglass
    GatewayStatus.LINKED -> R.drawable.ic_shell_check
}

/**
 * The status card (a Material 3 filled card in the tone's container colours, as Android's own apps put a status on
 * top): symbol, title and detail in one polite live region (TalkBack reads a change without moving focus), and the
 * state's one action as a filled button.
 */
@Composable
fun StatusHero(status: GatewayStatus, onAction: (GatewayStatus.Action) -> Unit) {
    val tone = StatusTone.of(status).colors(MaterialTheme.colorScheme)
    Card(
        modifier = Modifier.fillMaxWidth(),
        colors = CardDefaults.cardColors(containerColor = tone.container, contentColor = tone.onContainer),
    ) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
            Row(
                Modifier.semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite },
                horizontalArrangement = Arrangement.spacedBy(16.dp),
                verticalAlignment = Alignment.Top,
            ) {
                Icon(painterResource(heroIcon(status)), contentDescription = null, modifier = Modifier.size(40.dp))
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(stringResource(status.title), style = MaterialTheme.typography.titleLarge)
                    Text(stringResource(status.detail), style = MaterialTheme.typography.bodyLarge)
                }
            }
            status.action?.let { action -> ShellButton(stringResource(action.label), { onAction(action) }) }
        }
    }
}

/**
 * This phone's side: the iPhone (paired or not, and Forget this iPhone behind a confirmation, UnpairConfirmation
 * reused unchanged) and, once DeviceStatus is read, the battery (a level word and charging, never a percent).
 */
@Composable
private fun PhoneGroup(facts: ShellFacts, actions: ShellActions) {
    val device = facts.device
    val paired = facts.pairing?.state == PairingState.PAIRED
    ShellGroup(if (device != null) 2 else 1) { i, shapes ->
        if (i == 0) {
            ShellRow(
                title = stringResource(R.string.shell_card_iphone),
                shapes = shapes,
                icon = R.drawable.ic_shell_phone,
                supporting = stringResource(if (paired) R.string.shell_iphone_paired else R.string.shell_status_not_paired_title),
                below = if (paired) {
                    { ForgetIphone(actions.forgetIphone) }
                } else {
                    null
                },
            )
        } else if (device != null) {
            val battery = DeviceCardPresenter.battery(device)
            ShellRow(
                title = stringResource(R.string.shell_card_battery),
                shapes = shapes,
                icon = R.drawable.ic_shell_battery,
                supporting = joined(listOfNotNull(stringResource(battery.level), battery.charging?.let { stringResource(it) })),
            )
        }
    }
}

/**
 * Forget this iPhone: a destructive confirmation with a keep option that says the iPhone must forget this phone too.
 * Its state is the development card's own [UnpairConfirmation], remembered inside the paired branch, so the dialog goes
 * when the pairing leaves PAIRED some other way; a second tap on Forget before it closes does nothing.
 */
@Composable
private fun ForgetIphone(forget: () -> Unit) {
    val confirmation = remember { UnpairConfirmation() }
    ShellButton(stringResource(R.string.shell_forget_iphone), confirmation::request, style = ShellButtonStyle.DESTRUCTIVE)
    if (confirmation.showing) {
        AlertDialog(
            onDismissRequest = confirmation::dismiss,
            title = { Text(stringResource(R.string.shell_forget_title)) },
            text = { Text(stringResource(R.string.shell_forget_body)) },
            confirmButton = {
                TextButton(
                    onClick = { confirmation.confirm(forget) },
                    colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error),
                ) { Text(stringResource(R.string.shell_forget_confirm)) }
            },
            dismissButton = { TextButton(onClick = confirmation::dismiss) { Text(stringResource(R.string.shell_forget_keep)) } },
        )
    }
}

/**
 * SIM cards from DeviceStatus ([DeviceCardPresenter]), one row each; without phone access it asks for it instead of
 * "No SIM card": READ_PHONE_STATE only ([PermissionChecklist.SIM_CARDS]), so showing the SIM cards never also shares
 * Place calls.
 */
@Composable
private fun SimSection(facts: ShellFacts, actions: ShellActions) {
    val device = facts.device ?: return
    SectionHeader(stringResource(R.string.shell_card_sims))
    when (val sims = DeviceCardPresenter.sims(device)) {
        DeviceCardPresenter.Sims.NeedsPhoneAccess -> {
            val ask = PermissionChecklist.request(PermissionChecklist.SIM_CARDS, facts.permissions)
            val title = stringResource(R.string.shell_sim_needs_access)
            ShellGroup(1) { _, shapes ->
                UnavailableRow(title, stringResource(R.string.shell_sim_access_body), shapes) {
                    if (ask.isNotEmpty()) {
                        ShellButton(stringResource(R.string.shell_allow), { actions.requestPermissions(ask) }, style = ShellButtonStyle.TONAL)
                    } else {
                        ShellButton(stringResource(R.string.shell_open_app_settings), actions.openAppSettings, style = ShellButtonStyle.TONAL)
                    }
                }
            }
        }
        DeviceCardPresenter.Sims.NoSim -> ShellGroup(1) { _, shapes ->
            ShellRow(stringResource(R.string.shell_sim_none), shapes, icon = R.drawable.ic_shell_sim)
        }
        is DeviceCardPresenter.Sims.Cards -> {
            BodyText(
                pluralStringResource(R.plurals.shell_sim_count, sims.rows.size, sims.rows.size),
                Modifier.padding(horizontal = 16.dp),
            )
            ShellGroup(sims.rows.size) { i, shapes -> SimRow(sims.rows[i], shapes) }
        }
    }
}

@Composable
private fun SimRow(row: DeviceCardPresenter.SimRow, shapes: ListItemShapes) {
    val name = when (val n = row.name) {
        is DeviceCardPresenter.SimName.Label -> n.text
        is DeviceCardPresenter.SimName.Slot -> stringResource(R.string.shell_sim_slot, n.number)
    }
    val signal = buildList {
        row.bars?.let { add(stringResource(R.string.shell_signal_bars, it, 4)) }
        add(stringResource(row.signal))
        row.service?.let { add(stringResource(it)) }
    }
    val line = joined(signal)
    ShellRow(title = name, shapes = shapes, icon = R.drawable.ic_shell_sim, supporting = row.carrier) {
        Text(line, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        // A technology name ("5G", "LTE"), not a word: laid out left to right in every language.
        row.network?.let { network ->
            CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
                Text(network, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        if (row.roaming) StatusLabel(stringResource(R.string.shell_sim_roaming), StatusTone.ATTENTION)
        if (row.defaultForCalls) StatusLabel(stringResource(R.string.shell_sim_default_calls), StatusTone.NEUTRAL)
        if (row.defaultForTexts) StatusLabel(stringResource(R.string.shell_sim_default_texts), StatusTone.NEUTRAL)
    }
}

/**
 * What your iPhone can use: one row per family, in the router's terms (ServedFeatures.rows): shared, needs permission
 * (Fix asks for that row's permissions, or opens app settings after a permanent denial), needs the default phone app,
 * or not offered yet (USSD, with its reason). Shared features are still in testing, said under the group.
 */
@Composable
private fun FeaturesSection(facts: ShellFacts, actions: ShellActions) {
    SectionHeader(stringResource(R.string.shell_card_features))
    val rows = ServedFeatures.rows(facts.telephonyGranted, facts.holdsDialer, facts.ussdConsent)
    ShellGroup(rows.size) { i, shapes -> FeatureRow(rows[i], facts, actions, shapes) }
    Column(Modifier.padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        StatusLabel(stringResource(ShellAvailability.messagesAndCalls.pill), StatusTone.of(ShellAvailability.messagesAndCalls))
        Text(
            stringResource(R.string.shell_feature_testing_note),
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

@Composable
private fun FeatureRow(row: ServedFeatures.Row, facts: ShellFacts, actions: ShellActions, shapes: ListItemShapes) {
    ShellRow(title = stringResource(row.feature.title), shapes = shapes) {
        StatusLabel(stringResource(row.state.label), StatusTone.of(row.state))
        when (row.state) {
            ServedFeatures.State.NEEDS_PERMISSION -> {
                val item = PermissionChecklist.itemFor(row.feature)
                if (item != null) {
                    val ask = PermissionChecklist.request(item, facts.permissions)
                    if (ask.isNotEmpty()) {
                        ShellButton(stringResource(R.string.shell_feature_fix), { actions.requestPermissions(ask) }, style = ShellButtonStyle.TONAL)
                    } else {
                        ShellButton(stringResource(R.string.shell_open_app_settings), actions.openAppSettings, style = ShellButtonStyle.TONAL)
                    }
                }
            }
            ServedFeatures.State.NOT_OFFERED_YET -> Text(
                stringResource(R.string.shell_feature_ussd_reason),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            ServedFeatures.State.SHARED, ServedFeatures.State.NEEDS_DEFAULT_PHONE_APP -> Unit
        }
    }
}

/**
 * Call audio (required status, spec section 14). In a build without the route ([ui] null): not available through the
 * iPhone while G2-MEDIA is open; calls from the iPhone use this phone's own earpiece or speaker. One list row: the
 * title, "Not yet", what happens instead and a short why; no switch ([ShellAvailability.callAudio]). In a build that
 * carries the route (WS-SELFADB S5-d), the route's own row ([CallAudioSetupUi.HomeRow]), which opens its page.
 */
@Composable
internal fun CallAudioSection(ui: CallAudioSetupUi? = null, onOpen: () -> Unit = {}) {
    if (ui != null) return ui.HomeRow(onOpen)
    ShellGroup(1) { _, shapes ->
        ShellRow(title = stringResource(R.string.shell_card_call_audio), shapes = shapes, icon = R.drawable.ic_shell_speaker) {
            StatusLabel(stringResource(ShellAvailability.callAudio.pill), StatusTone.of(ShellAvailability.callAudio))
            Text(
                stringResource(R.string.shell_call_audio_body),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurface,
            )
            Text(
                stringResource(R.string.shell_call_audio_why),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

/**
 * Short status parts ("Signal 3 of 4", "Good", "In service") on one line, joined by the language's own separator
 * (shell_status_join: " · " in English and Turkish, the Arabic comma in ar and fa, each part in an isolate there),
 * never by a fixed Latin " · ".
 */
@Composable
internal fun joined(parts: List<String>): String =
    parts.reduce { line, part -> stringResource(R.string.shell_status_join, line, part) }
