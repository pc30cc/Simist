package com.example.simcompanion.gateway.shell.screens

import androidx.annotation.DrawableRes
import androidx.compose.material3.ListItemShapes
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.res.stringResource
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.shell.ShellActions
import com.example.simcompanion.gateway.shell.ShellFacts
import com.example.simcompanion.gateway.shell.model.GatewaySetupFlow
import com.example.simcompanion.gateway.shell.model.PermissionChecklist
import com.example.simcompanion.gateway.shell.model.StatusTone
import com.example.simcompanion.gateway.ui.components.ShellButton
import com.example.simcompanion.gateway.ui.components.ShellButtonStyle
import com.example.simcompanion.gateway.ui.components.ShellGroup
import com.example.simcompanion.gateway.ui.components.ShellRow
import com.example.simcompanion.gateway.ui.components.StatusLabel
import com.example.simcompanion.gateway.ui.components.colors

/**
 * Setup 1: Nearby devices and notifications. Why the link needs them, one list row each (Nearby devices is required,
 * notifications optional), and one Allow at the bottom for every permission of the step that may still be asked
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
        secondary = if (ask.isNotEmpty()) {
            { ShellButton(stringResource(R.string.shell_allow), { actions.requestPermissions(ask) }, style = ShellButtonStyle.TONAL) }
        } else {
            null
        },
        primary = {
            ShellButton(stringResource(R.string.shell_next), onNext, enabled = GatewaySetupFlow.canContinue(step, facts.setup))
        },
    ) {
        BodyText(stringResource(R.string.shell_nearby_body))
        val items = PermissionChecklist.items(PermissionChecklist.Step.NEARBY)
        ShellGroup(items.size) { i, shapes -> PermissionRow(items[i], facts, actions, offerAllow = false, shapes = shapes) }
    }
}

/**
 * One permission row: its glyph, title and what it allows, and below them its state: "Allowed" (a symbol and the
 * word), an Allow button for this row alone ([offerAllow]; the Access step), or after a permanent denial the hint and
 * "Open app settings".
 */
@Composable
internal fun PermissionRow(
    item: PermissionChecklist.Item,
    facts: ShellFacts,
    actions: ShellActions,
    offerAllow: Boolean,
    shapes: ListItemShapes,
) {
    val state = PermissionChecklist.state(item, facts.permissions)
    ShellRow(
        title = stringResource(item.title),
        shapes = shapes,
        icon = glyphOf(item),
        supporting = stringResource(item.body),
        below = when (state) {
            PermissionChecklist.RowState.GRANTED -> {
                { StatusLabel(stringResource(R.string.shell_allowed), StatusTone.of(state)) }
            }
            PermissionChecklist.RowState.ASK -> if (offerAllow) {
                {
                    ShellButton(
                        stringResource(R.string.shell_allow),
                        { actions.requestPermissions(PermissionChecklist.request(item, facts.permissions)) },
                        style = ShellButtonStyle.TONAL,
                    )
                }
            } else {
                null
            }
            PermissionChecklist.RowState.OPEN_SETTINGS -> {
                {
                    Text(
                        stringResource(R.string.shell_permission_settings_hint),
                        style = MaterialTheme.typography.bodyMedium,
                        color = StatusTone.of(state).colors(MaterialTheme.colorScheme).accent,
                    )
                    ShellButton(stringResource(R.string.shell_open_app_settings), actions.openAppSettings, style = ShellButtonStyle.TONAL)
                }
            }
        },
    )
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
