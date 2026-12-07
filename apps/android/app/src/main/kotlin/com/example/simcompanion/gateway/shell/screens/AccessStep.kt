package com.example.simcompanion.gateway.shell.screens

import androidx.compose.runtime.Composable
import androidx.compose.ui.res.stringResource
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.shell.ShellActions
import com.example.simcompanion.gateway.shell.ShellFacts
import com.example.simcompanion.gateway.shell.model.GatewaySetupFlow
import com.example.simcompanion.gateway.shell.model.PermissionChecklist
import com.example.simcompanion.gateway.shell.model.ShellAvailability
import com.example.simcompanion.gateway.shell.model.StatusTone
import com.example.simcompanion.gateway.ui.components.ShellButton
import com.example.simcompanion.gateway.ui.components.ShellButtonStyle
import com.example.simcompanion.gateway.ui.components.ShellGroup
import com.example.simcompanion.gateway.ui.components.ShellRow
import com.example.simcompanion.gateway.ui.components.StatusLabel

/**
 * Setup 4 (optional): Phone and messages access. One list row per capability with what it lets the iPhone do, each
 * with its own Allow, or "Open app settings" after a permanent denial, or "Allowed". The default phone app role is
 * shown (held or not) in its own row; this screen does not ask for it (ShellAvailability.defaultPhoneAppRequest is
 * NOT_YET: owner question, it makes the development in-call screen this phone's call screen), it points to the
 * development dial pad (DialerActivity, unchanged), which has the request. "Skip" (a text button, as Android's setup
 * skips) until something here is allowed, then "Next".
 */
@Composable
fun AccessStep(facts: ShellFacts, actions: ShellActions, onBack: (() -> Unit)?, onNext: () -> Unit) {
    val step = GatewaySetupFlow.Step.ACCESS
    val items = PermissionChecklist.items(PermissionChecklist.Step.ACCESS)
    val anyAllowed = items.any { PermissionChecklist.state(it, facts.permissions) == PermissionChecklist.RowState.GRANTED }
    ShellPage(
        title = stringResource(step.title),
        onBack = onBack,
        step = step.number,
        primary = {
            if (anyAllowed) {
                ShellButton(stringResource(R.string.shell_next), onNext)
            } else {
                ShellButton(stringResource(R.string.shell_skip), onNext, style = ShellButtonStyle.TEXT)
            }
        },
    ) {
        BodyText(stringResource(R.string.shell_access_body))
        ShellGroup(items.size) { i, shapes -> PermissionRow(items[i], facts, actions, offerAllow = true, shapes = shapes) }
        ShellGroup(1) { _, shapes ->
            ShellRow(
                title = stringResource(R.string.shell_access_dialer_title),
                shapes = shapes,
                icon = R.drawable.ic_shell_call,
                supporting = stringResource(R.string.shell_access_dialer_body),
            ) {
                StatusLabel(
                    stringResource(if (facts.holdsDialer) R.string.shell_access_dialer_held else R.string.shell_access_dialer_not_held),
                    if (facts.holdsDialer) StatusTone.POSITIVE else StatusTone.NEUTRAL,
                )
                if (!facts.holdsDialer && ShellAvailability.defaultPhoneAppRequest == ShellAvailability.Availability.NOT_YET) {
                    ShellButton(stringResource(R.string.shell_access_open_dial_pad), actions.openDialPad, style = ShellButtonStyle.TONAL)
                }
            }
        }
    }
}
