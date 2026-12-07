package com.example.simcompanion.gateway.shell.screens

import androidx.annotation.DrawableRes
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.size
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.runtime.CompositionLocalProvider
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.shell.ShellActions
import com.example.simcompanion.gateway.shell.ShellFacts
import com.example.simcompanion.gateway.shell.model.DeviceCardPresenter
import com.example.simcompanion.gateway.shell.model.GatewaySetupFlow
import com.example.simcompanion.gateway.shell.model.GatewayStatus
import com.example.simcompanion.gateway.shell.model.PermissionChecklist
import com.example.simcompanion.gateway.shell.model.ServedFeatures
import com.example.simcompanion.gateway.shell.model.ShellAvailability
import com.example.simcompanion.gateway.ui.UnpairConfirmation
import com.example.simcompanion.gateway.ui.components.IconTile
import com.example.simcompanion.gateway.ui.components.PillTone
import com.example.simcompanion.gateway.ui.components.PrimaryGradientButton
import com.example.simcompanion.gateway.ui.components.SecondaryButton
import com.example.simcompanion.gateway.ui.components.ShellCard
import com.example.simcompanion.gateway.ui.components.StatusPill
import com.example.simcompanion.gateway.ui.components.UnavailableRow
import com.example.simcompanion.gateway.ui.components.tone
import com.example.simcompanion.gateway.ui.theme.ShellColors
import com.example.simcompanion.gateway.ui.theme.ShellSpace
import com.example.simcompanion.protocol.PairingState

/**
 * Home, the gateway shell's status board (D17-UI-PLAN.md section 9). A hero with a symbol, a word and one action at
 * most ([GatewayStatus]; "Linked to your iPhone" only for the paired LK1 session when READY), read out as a polite live
 * region; then the cards: iPhone (with Forget this iPhone), SIM cards, battery, what the iPhone can use (exactly what
 * the router serves, [ServedFeatures]) and call audio ("Not yet"). Refreshed when the screen comes back and by the
 * Refresh button; no polling, no animation, the screen is not kept on. Settings sits in the top bar.
 */
@Composable
fun HomeScreen(facts: ShellFacts, actions: ShellActions, onSettings: () -> Unit, onShowPairing: () -> Unit) {
    val status = facts.status
    ShellPage(
        title = stringResource(GatewaySetupFlow.Step.HOME.title),
        onBack = null,
        actions = { TopBarIcon(R.drawable.ic_shell_settings, stringResource(R.string.shell_settings_title), onSettings) },
    ) {
        PreviewNote()
        StatusHero(status) { action -> heroAction(action, facts, actions, onShowPairing) }
        IphoneCard(facts, actions)
        SimCard(facts, actions)
        BatteryCard(facts)
        FeaturesCard(facts, actions)
        CallAudioCard()
        SecondaryButton(stringResource(R.string.shell_refresh), actions.refresh)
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

/** The symbol and colour of each hero state; the title always says it in words too. */
internal fun heroTone(status: GatewayStatus): Pair<PillTone, Int> = when (status) {
    GatewayStatus.PERMISSIONS_NEEDED -> PillTone.WARNING to R.drawable.ic_shell_warning
    GatewayStatus.BLUETOOTH_OFF -> PillTone.WARNING to R.drawable.ic_shell_nearby
    GatewayStatus.PAIRING, GatewayStatus.PAIRING_VERIFYING -> PillTone.INFO to R.drawable.ic_shell_qr
    GatewayStatus.PAIR_AGAIN -> PillTone.WARNING to R.drawable.ic_shell_warning
    GatewayStatus.NOT_PAIRED -> PillTone.NEUTRAL to R.drawable.ic_shell_phone
    GatewayStatus.DEVELOPMENT_TEST -> PillTone.INFO to R.drawable.ic_shell_info
    GatewayStatus.LINK_OFF -> PillTone.WARNING to R.drawable.ic_shell_link
    GatewayStatus.LINK_FAILED -> PillTone.DANGER to R.drawable.ic_shell_error
    GatewayStatus.WAITING -> PillTone.INFO to R.drawable.ic_shell_hourglass
    GatewayStatus.LINKED -> PillTone.SUCCESS to R.drawable.ic_shell_check
}

/**
 * The hero: symbol, title and detail in one polite live region (TalkBack reads a change without moving focus), and the
 * state's one action as a button.
 */
@Composable
fun StatusHero(status: GatewayStatus, onAction: (GatewayStatus.Action) -> Unit) {
    val (tone, icon) = heroTone(status)
    ShellCard {
        Row(
            Modifier.semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite },
            horizontalArrangement = Arrangement.spacedBy(ShellSpace.cardGap),
            verticalAlignment = Alignment.Top,
        ) {
            Icon(painterResource(icon), contentDescription = null, tint = tone.color, modifier = Modifier.size(40.dp))
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(ShellSpace.grid)) {
                Text(stringResource(status.title), style = MaterialTheme.typography.titleLarge, color = ShellColors.TextPrimary)
                Text(stringResource(status.detail), style = MaterialTheme.typography.bodyLarge, color = ShellColors.TextSecondary)
            }
        }
        status.action?.let { action -> PrimaryGradientButton(stringResource(action.label), { onAction(action) }) }
    }
}

/** iPhone: paired or not, and Forget this iPhone behind a confirmation (UnpairConfirmation, reused unchanged). */
@Composable
private fun IphoneCard(facts: ShellFacts, actions: ShellActions) {
    ShellCard {
        CardTitle(R.drawable.ic_shell_phone, ShellColors.TilePrivacy, stringResource(R.string.shell_card_iphone))
        if (facts.pairing?.state == PairingState.PAIRED) {
            StatusPill(stringResource(R.string.shell_iphone_paired), PillTone.SUCCESS)
            ForgetIphone(actions.forgetIphone)
        } else {
            BodyText(stringResource(R.string.shell_status_not_paired_title))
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
    SecondaryButton(stringResource(R.string.shell_forget_iphone), confirmation::request, destructive = true)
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
 * SIM cards from DeviceStatus ([DeviceCardPresenter]); without phone access it asks for it instead of "No SIM card":
 * READ_PHONE_STATE only ([PermissionChecklist.SIM_CARDS]), so showing the SIM cards never also shares Place calls.
 */
@Composable
private fun SimCard(facts: ShellFacts, actions: ShellActions) {
    val device = facts.device ?: return
    ShellCard {
        CardTitle(R.drawable.ic_shell_sim, ShellColors.TileSim, stringResource(R.string.shell_card_sims))
        when (val sims = DeviceCardPresenter.sims(device)) {
            DeviceCardPresenter.Sims.NeedsPhoneAccess -> {
                val ask = PermissionChecklist.request(PermissionChecklist.SIM_CARDS, facts.permissions)
                val title = stringResource(R.string.shell_sim_needs_access)
                UnavailableRow(title, stringResource(R.string.shell_sim_access_body)) {
                    if (ask.isNotEmpty()) {
                        SecondaryButton(stringResource(R.string.shell_allow), { actions.requestPermissions(ask) })
                    } else {
                        SecondaryButton(stringResource(R.string.shell_open_app_settings), actions.openAppSettings)
                    }
                }
            }
            DeviceCardPresenter.Sims.NoSim -> BodyText(stringResource(R.string.shell_sim_none))
            is DeviceCardPresenter.Sims.Cards -> {
                BodyText(pluralStringResource(R.plurals.shell_sim_count, sims.rows.size, sims.rows.size))
                for (row in sims.rows) SimRow(row)
            }
        }
    }
}

@Composable
private fun SimRow(row: DeviceCardPresenter.SimRow) {
    Column(verticalArrangement = Arrangement.spacedBy(ShellSpace.grid)) {
        val name = when (val n = row.name) {
            is DeviceCardPresenter.SimName.Label -> n.text
            is DeviceCardPresenter.SimName.Slot -> stringResource(R.string.shell_sim_slot, n.number)
        }
        Text(name, style = MaterialTheme.typography.titleMedium, color = ShellColors.TextPrimary)
        row.carrier?.let { BodyText(it) }
        val signal = buildList {
            row.bars?.let { add(stringResource(R.string.shell_signal_bars, it, 4)) }
            add(stringResource(row.signal))
            row.service?.let { add(stringResource(it)) }
        }
        BodyText(joined(signal))
        // A technology name ("5G", "LTE"), not a word: laid out left to right in every language.
        row.network?.let { network ->
            CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) { BodyText(network) }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(ShellSpace.grid * 2)) {
            if (row.roaming) StatusPill(stringResource(R.string.shell_sim_roaming), PillTone.WARNING)
            if (row.defaultForCalls) StatusPill(stringResource(R.string.shell_sim_default_calls), PillTone.NEUTRAL)
            if (row.defaultForTexts) StatusPill(stringResource(R.string.shell_sim_default_texts), PillTone.NEUTRAL)
        }
    }
}

/** Battery: a level word and charging, never a percent. */
@Composable
private fun BatteryCard(facts: ShellFacts) {
    val device = facts.device ?: return
    val battery = DeviceCardPresenter.battery(device)
    ShellCard {
        CardTitle(R.drawable.ic_shell_battery, ShellColors.TileCalls, stringResource(R.string.shell_card_battery))
        BodyText(joined(listOfNotNull(stringResource(battery.level), battery.charging?.let { stringResource(it) })))
    }
}

/**
 * What your iPhone can use: one row per family, in the router's terms (ServedFeatures.rows): shared, needs permission
 * (Fix asks for that row's permissions, or opens app settings after a permanent denial), needs the default phone app,
 * or not offered yet (USSD, with its reason). Shared features are still in testing.
 */
@Composable
private fun FeaturesCard(facts: ShellFacts, actions: ShellActions) {
    ShellCard {
        CardTitle(R.drawable.ic_shell_link, ShellColors.TileMessages, stringResource(R.string.shell_card_features))
        for (row in ServedFeatures.rows(facts.telephonyGranted, facts.holdsDialer, facts.ussdConsent)) {
            FeatureRow(row, facts, actions)
        }
        Row(horizontalArrangement = Arrangement.spacedBy(ShellSpace.grid * 2), verticalAlignment = Alignment.CenterVertically) {
            StatusPill(stringResource(ShellAvailability.messagesAndCalls.pill), ShellAvailability.messagesAndCalls.tone())
            Text(
                stringResource(R.string.shell_feature_testing_note),
                style = MaterialTheme.typography.bodyMedium,
                color = ShellColors.TextSecondary,
                modifier = Modifier.weight(1f),
            )
        }
    }
}

@Composable
private fun FeatureRow(row: ServedFeatures.Row, facts: ShellFacts, actions: ShellActions) {
    Column(verticalArrangement = Arrangement.spacedBy(ShellSpace.grid)) {
        Row(horizontalArrangement = Arrangement.spacedBy(ShellSpace.cardGap), verticalAlignment = Alignment.CenterVertically) {
            Text(
                stringResource(row.feature.title),
                style = MaterialTheme.typography.titleMedium,
                color = ShellColors.TextPrimary,
                modifier = Modifier.weight(1f),
            )
            StatusPill(stringResource(row.state.label), featureTone(row.state))
        }
        when (row.state) {
            ServedFeatures.State.NEEDS_PERMISSION -> {
                val item = PermissionChecklist.itemFor(row.feature)
                if (item != null) {
                    val ask = PermissionChecklist.request(item, facts.permissions)
                    if (ask.isNotEmpty()) {
                        SecondaryButton(stringResource(R.string.shell_feature_fix), { actions.requestPermissions(ask) })
                    } else {
                        SecondaryButton(stringResource(R.string.shell_open_app_settings), actions.openAppSettings)
                    }
                }
            }
            ServedFeatures.State.NOT_OFFERED_YET -> BodyText(stringResource(R.string.shell_feature_ussd_reason))
            ServedFeatures.State.SHARED, ServedFeatures.State.NEEDS_DEFAULT_PHONE_APP -> Unit
        }
    }
}

private fun featureTone(state: ServedFeatures.State): PillTone = when (state) {
    ServedFeatures.State.SHARED -> PillTone.SUCCESS
    ServedFeatures.State.NEEDS_PERMISSION, ServedFeatures.State.NEEDS_DEFAULT_PHONE_APP -> PillTone.NEUTRAL
    ServedFeatures.State.NOT_OFFERED_YET -> PillTone.WARNING
}

/**
 * Call audio (required status, spec section 14): not available through the iPhone while G2-MEDIA is open; calls from
 * the iPhone use this phone's own earpiece or speaker. A short why; no toggle ([ShellAvailability.callAudio]).
 */
@Composable
internal fun CallAudioCard() {
    ShellCard {
        Row(horizontalArrangement = Arrangement.spacedBy(ShellSpace.cardGap), verticalAlignment = Alignment.CenterVertically) {
            IconTile(R.drawable.ic_shell_speaker, ShellColors.TileAlerts)
            Text(
                stringResource(R.string.shell_card_call_audio),
                style = MaterialTheme.typography.titleMedium,
                color = ShellColors.TextPrimary,
                modifier = Modifier.weight(1f),
            )
            StatusPill(stringResource(ShellAvailability.callAudio.pill), ShellAvailability.callAudio.tone())
        }
        Text(stringResource(R.string.shell_call_audio_body), style = MaterialTheme.typography.bodyLarge, color = ShellColors.TextPrimary)
        BodyText(stringResource(R.string.shell_call_audio_why))
    }
}

/**
 * Short status parts ("Signal 3 of 4", "Good", "In service") on one line, joined by the language's own separator
 * (shell_status_join: " · " in English, a full-width comma in Chinese, the Arabic comma in ar, fa and ur, each part in
 * an isolate there), never by a fixed Latin " · ".
 */
@Composable
internal fun joined(parts: List<String>): String =
    parts.reduce { line, part -> stringResource(R.string.shell_status_join, line, part) }

@Composable
private fun CardTitle(@DrawableRes icon: Int, tile: Color, title: String) {
    Row(horizontalArrangement = Arrangement.spacedBy(ShellSpace.cardGap), verticalAlignment = Alignment.CenterVertically) {
        IconTile(icon, tile)
        Text(title, style = MaterialTheme.typography.titleMedium, color = ShellColors.TextPrimary, modifier = Modifier.weight(1f))
    }
}
