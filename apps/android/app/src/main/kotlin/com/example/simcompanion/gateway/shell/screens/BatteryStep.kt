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
import com.example.simcompanion.gateway.ui.components.IconTile
import com.example.simcompanion.gateway.ui.components.PrimaryGradientButton
import com.example.simcompanion.gateway.ui.components.SecondaryButton
import com.example.simcompanion.gateway.ui.components.ShellCard
import com.example.simcompanion.gateway.ui.theme.ShellColors
import com.example.simcompanion.gateway.ui.theme.ShellSpace

/**
 * Setup 5 (optional): Battery and background. Read-only: whether Android may pause the app to save battery
 * (PowerManager.isIgnoringBatteryOptimizations), "Open battery settings" (the system's list,
 * ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS; the app never asks for an exemption, REQUEST_IGNORE_BATTERY_OPTIMIZATIONS
 * is not declared) and the advice to keep it charging and not swipe it away. No keepalive tricks; device-specific
 * guidance comes later.
 */
@Composable
fun BatteryStep(facts: ShellFacts, actions: ShellActions, onBack: (() -> Unit)?, onNext: () -> Unit) {
    val step = GatewaySetupFlow.Step.BATTERY
    ShellPage(
        title = stringResource(step.title),
        onBack = onBack,
        step = step.number,
        bottom = { PrimaryGradientButton(stringResource(R.string.shell_next), onNext) },
    ) {
        ShellCard {
            val unrestricted = facts.batteryUnrestricted == true
            Row(horizontalArrangement = Arrangement.spacedBy(ShellSpace.cardGap), verticalAlignment = Alignment.Top) {
                IconTile(R.drawable.ic_shell_battery, if (unrestricted) ShellColors.TileCalls else ShellColors.TileContacts)
                Text(
                    stringResource(if (unrestricted) R.string.shell_battery_unrestricted else R.string.shell_battery_restricted),
                    style = MaterialTheme.typography.bodyLarge,
                    color = ShellColors.TextPrimary,
                    modifier = Modifier.weight(1f),
                )
            }
            SecondaryButton(stringResource(R.string.shell_battery_open), actions.openBatterySettings)
        }
        BodyText(stringResource(R.string.shell_battery_advice))
    }
}
