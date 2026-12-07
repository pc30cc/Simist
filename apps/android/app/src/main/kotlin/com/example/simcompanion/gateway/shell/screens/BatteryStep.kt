package com.example.simcompanion.gateway.shell.screens

import androidx.compose.runtime.Composable
import androidx.compose.ui.res.stringResource
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.shell.ShellActions
import com.example.simcompanion.gateway.shell.ShellFacts
import com.example.simcompanion.gateway.shell.model.GatewaySetupFlow
import com.example.simcompanion.gateway.ui.components.ShellButton
import com.example.simcompanion.gateway.ui.components.ShellButtonStyle
import com.example.simcompanion.gateway.ui.components.ShellGroup
import com.example.simcompanion.gateway.ui.components.ShellRow

/**
 * Setup 5 (optional): Battery and background. Read-only: one list row says whether Android may pause the app to save
 * battery (PowerManager.isIgnoringBatteryOptimizations), with "Open battery settings" (the system's list,
 * ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS; the app never asks for an exemption, REQUEST_IGNORE_BATTERY_OPTIMIZATIONS
 * is not declared), then the advice to keep it charging and not swipe it away. No keepalive tricks; device-specific
 * guidance comes later.
 */
@Composable
fun BatteryStep(facts: ShellFacts, actions: ShellActions, onBack: (() -> Unit)?, onNext: () -> Unit) {
    val step = GatewaySetupFlow.Step.BATTERY
    ShellPage(
        title = stringResource(step.title),
        onBack = onBack,
        step = step.number,
        primary = { ShellButton(stringResource(R.string.shell_next), onNext) },
    ) {
        val unrestricted = facts.batteryUnrestricted == true
        ShellGroup(1) { _, shapes ->
            ShellRow(
                title = stringResource(if (unrestricted) R.string.shell_battery_unrestricted else R.string.shell_battery_restricted),
                shapes = shapes,
                icon = R.drawable.ic_shell_battery,
            ) {
                ShellButton(stringResource(R.string.shell_battery_open), actions.openBatterySettings, style = ShellButtonStyle.TONAL)
            }
        }
        BodyText(stringResource(R.string.shell_battery_advice))
    }
}
