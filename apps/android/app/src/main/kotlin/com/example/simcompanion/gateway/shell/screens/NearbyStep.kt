package com.example.simcompanion.gateway.shell.screens

import androidx.annotation.DrawableRes
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.shell.ShellActions
import com.example.simcompanion.gateway.shell.ShellFacts
import com.example.simcompanion.gateway.shell.model.GatewaySetupFlow
import com.example.simcompanion.gateway.shell.model.PermissionChecklist
import com.example.simcompanion.gateway.ui.components.IconTile
import com.example.simcompanion.gateway.ui.components.PillTone
import com.example.simcompanion.gateway.ui.components.PrimaryGradientButton
import com.example.simcompanion.gateway.ui.components.SecondaryButton
import com.example.simcompanion.gateway.ui.components.ShellCard
import com.example.simcompanion.gateway.ui.components.StatusPill
import com.example.simcompanion.gateway.ui.theme.ShellColors
import com.example.simcompanion.gateway.ui.theme.ShellSpace

/**
 * Setup 1: Nearby devices and notifications. Why the link needs them, one row each (Nearby devices is required,
 * notifications optional), and one request for every permission of the step that may still be asked
 * ([PermissionChecklist.request]). After a permanent denial a row offers "Open app settings" and is never requested
 * again. Next once Nearby devices is allowed.
 */
@Composable
fun NearbyStep(facts: ShellFacts, actions: ShellActions, onBack: (() -> Unit)?, onNext: () -> Unit) {
    val step = GatewaySetupFlow.Step.NEARBY
    val ask = PermissionChecklist.request(PermissionChecklist.Step.NEARBY, facts.permissions)
    ShellPage(
        title = stringResource(step.title),
        onBack = onBack,
        step = step.number,
        bottom = {
            if (ask.isNotEmpty()) {
                SecondaryButton(stringResource(R.string.shell_allow), { actions.requestPermissions(ask) }, Modifier.fillMaxWidth())
            }
            PrimaryGradientButton(stringResource(R.string.shell_next), onNext, enabled = GatewaySetupFlow.canContinue(step, facts.setup))
        },
    ) {
        BodyText(stringResource(R.string.shell_nearby_body))
        ShellCard {
            for (item in PermissionChecklist.items(PermissionChecklist.Step.NEARBY)) {
                PermissionRow(item, facts, actions, offerAllow = false)
            }
        }
    }
}

/**
 * One permission row: its glyph, title and what it allows, and its state: "Allowed" (a symbol and the word), an Allow
 * button for this row alone ([offerAllow]; the Access step), or after a permanent denial the hint and "Open app
 * settings".
 */
@Composable
internal fun PermissionRow(item: PermissionChecklist.Item, facts: ShellFacts, actions: ShellActions, offerAllow: Boolean) {
    val state = PermissionChecklist.state(item, facts.permissions)
    Row(horizontalArrangement = Arrangement.spacedBy(ShellSpace.cardGap), verticalAlignment = Alignment.Top) {
        IconTile(glyphOf(item), tileOf(item))
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(ShellSpace.grid)) {
            Text(stringResource(item.title), style = MaterialTheme.typography.titleMedium, color = ShellColors.TextPrimary)
            Text(stringResource(item.body), style = MaterialTheme.typography.bodyMedium, color = ShellColors.TextSecondary)
            when (state) {
                PermissionChecklist.RowState.GRANTED -> StatusPill(stringResource(R.string.shell_allowed), PillTone.SUCCESS)
                PermissionChecklist.RowState.ASK -> if (offerAllow) {
                    SecondaryButton(stringResource(R.string.shell_allow), {
                        actions.requestPermissions(PermissionChecklist.request(item, facts.permissions))
                    })
                }
                PermissionChecklist.RowState.OPEN_SETTINGS -> {
                    Text(
                        stringResource(R.string.shell_permission_settings_hint),
                        style = MaterialTheme.typography.bodyMedium,
                        color = ShellColors.StatusWarning,
                    )
                    SecondaryButton(stringResource(R.string.shell_open_app_settings), actions.openAppSettings)
                }
            }
        }
    }
}

@DrawableRes
private fun glyphOf(item: PermissionChecklist.Item): Int = when (item) {
    PermissionChecklist.Item.NEARBY -> R.drawable.ic_shell_nearby
    PermissionChecklist.Item.NOTIFICATIONS -> R.drawable.ic_shell_info
    PermissionChecklist.Item.MESSAGES, PermissionChecklist.Item.SEND_TEXTS -> R.drawable.ic_shell_message
    PermissionChecklist.Item.CALL_HISTORY -> R.drawable.ic_shell_history
    PermissionChecklist.Item.CONTACTS -> R.drawable.ic_shell_contacts
    PermissionChecklist.Item.PLACE_CALLS -> R.drawable.ic_shell_call
}

private fun tileOf(item: PermissionChecklist.Item): Color = when (item) {
    PermissionChecklist.Item.NEARBY -> ShellColors.TilePrivacy
    PermissionChecklist.Item.NOTIFICATIONS -> ShellColors.TileAlerts
    PermissionChecklist.Item.MESSAGES, PermissionChecklist.Item.SEND_TEXTS -> ShellColors.TileMessages
    PermissionChecklist.Item.CALL_HISTORY, PermissionChecklist.Item.PLACE_CALLS -> ShellColors.TileCalls
    PermissionChecklist.Item.CONTACTS -> ShellColors.TileContacts
}

