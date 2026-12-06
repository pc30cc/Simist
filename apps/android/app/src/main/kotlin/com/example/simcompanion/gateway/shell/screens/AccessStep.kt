package com.example.simcompanion.gateway.shell.screens

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.shell.ShellActions
import com.example.simcompanion.gateway.shell.ShellFacts
import com.example.simcompanion.gateway.shell.model.GatewaySetupFlow
import com.example.simcompanion.gateway.shell.model.PermissionChecklist
import com.example.simcompanion.gateway.shell.model.ShellAvailability
import com.example.simcompanion.gateway.ui.components.IconTile
import com.example.simcompanion.gateway.ui.components.PillTone
import com.example.simcompanion.gateway.ui.components.PrimaryGradientButton
import com.example.simcompanion.gateway.ui.components.SecondaryButton
import com.example.simcompanion.gateway.ui.components.ShellCard
import com.example.simcompanion.gateway.ui.components.StatusPill
import com.example.simcompanion.gateway.ui.theme.ShellColors
import com.example.simcompanion.gateway.ui.theme.ShellSpace

/**
 * Setup 4 (optional): Phone and messages access. One row per capability with what it lets the iPhone do, each with its
 * own Allow, or "Open app settings" after a permanent denial, or "Allowed". The default phone app role is shown (held
 * or not); this screen does not ask for it (ShellAvailability.defaultPhoneAppRequest is NOT_YET: owner question, it
 * makes the development in-call screen this phone's call screen), it points to the development dial pad
 * (DialerActivity, unchanged), which has the request. "Skip" until something here is allowed, then "Next".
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
        bottom = { PrimaryGradientButton(stringResource(if (anyAllowed) R.string.shell_next else R.string.shell_skip), onNext) },
    ) {
        BodyText(stringResource(R.string.shell_access_body))
        ShellCard {
            for (item in items) PermissionRow(item, facts, actions, offerAllow = true)
        }
        ShellCard {
            Row(horizontalArrangement = Arrangement.spacedBy(ShellSpace.cardGap), verticalAlignment = Alignment.CenterVertically) {
                IconTile(R.drawable.ic_shell_call, ShellColors.TileCalls)
                Text(
                    stringResource(R.string.shell_access_dialer_title),
                    style = MaterialTheme.typography.titleMedium,
                    color = ShellColors.TextPrimary,
                    modifier = Modifier.weight(1f),
                )
            }
            BodyText(stringResource(R.string.shell_access_dialer_body))
            StatusPill(
                stringResource(if (facts.holdsDialer) R.string.shell_access_dialer_held else R.string.shell_access_dialer_not_held),
                if (facts.holdsDialer) PillTone.SUCCESS else PillTone.NEUTRAL,
            )
            if (!facts.holdsDialer && ShellAvailability.defaultPhoneAppRequest == ShellAvailability.Availability.NOT_YET) {
                SecondaryButton(stringResource(R.string.shell_access_open_dial_pad), actions.openDialPad)
            }
        }
    }
}
