package com.example.simcompanion.gateway.shell.screens

import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.shell.ShellActions
import com.example.simcompanion.gateway.shell.ShellFacts
import com.example.simcompanion.gateway.shell.model.GatewaySetupFlow
import com.example.simcompanion.gateway.ui.components.ShellButton
import com.example.simcompanion.gateway.ui.components.ShellButtonStyle
import com.example.simcompanion.gateway.ui.components.ShellGroup
import com.example.simcompanion.gateway.ui.components.ShellRow

/**
 * Setup 2: Bluetooth on. One list row says whether Bluetooth is on; when the adapter is off, "Turn on Bluetooth" asks
 * the system (ACTION_REQUEST_ENABLE, which needs Nearby devices, allowed in step 1). The state follows the adapter live
 * (ShellActivity listens to ACTION_STATE_CHANGED) and the row is read out politely. Skipped going forward when
 * Bluetooth is already on.
 */
@Composable
fun BluetoothStep(facts: ShellFacts, actions: ShellActions, onBack: (() -> Unit)?, onNext: () -> Unit) {
    val step = GatewaySetupFlow.Step.BLUETOOTH
    ShellPage(
        title = stringResource(step.title),
        onBack = onBack,
        step = step.number,
        primary = {
            ShellButton(stringResource(R.string.shell_next), onNext, enabled = GatewaySetupFlow.canContinue(step, facts.setup))
        },
    ) {
        ShellGroup(1) { _, shapes ->
            ShellRow(
                title = stringResource(if (facts.bluetoothOn) R.string.shell_bluetooth_on_body else R.string.shell_bluetooth_off_body),
                shapes = shapes,
                modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                icon = R.drawable.ic_shell_nearby,
                below = if (facts.bluetoothOn) {
                    null
                } else if (facts.nearbyGranted) {
                    { ShellButton(stringResource(R.string.shell_bluetooth_turn_on), actions.turnOnBluetooth, style = ShellButtonStyle.TONAL) }
                } else {
                    { BodyText(stringResource(R.string.shell_pair_needs_nearby)) }
                },
            )
        }
    }
}
