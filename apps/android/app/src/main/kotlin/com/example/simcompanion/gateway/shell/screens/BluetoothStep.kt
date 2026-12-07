package com.example.simcompanion.gateway.shell.screens

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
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
 * Setup 2: Bluetooth on. When the adapter is off, "Turn on Bluetooth" asks the system (ACTION_REQUEST_ENABLE, which
 * needs Nearby devices, allowed in step 1). The state follows the adapter live (ShellActivity listens to
 * ACTION_STATE_CHANGED) and is read out politely. Skipped going forward when Bluetooth is already on.
 */
@Composable
fun BluetoothStep(facts: ShellFacts, actions: ShellActions, onBack: (() -> Unit)?, onNext: () -> Unit) {
    val step = GatewaySetupFlow.Step.BLUETOOTH
    ShellPage(
        title = stringResource(step.title),
        onBack = onBack,
        step = step.number,
        bottom = { PrimaryGradientButton(stringResource(R.string.shell_next), onNext, enabled = GatewaySetupFlow.canContinue(step, facts.setup)) },
    ) {
        ShellCard {
            Row(horizontalArrangement = Arrangement.spacedBy(ShellSpace.cardGap), verticalAlignment = Alignment.CenterVertically) {
                IconTile(R.drawable.ic_shell_nearby, if (facts.bluetoothOn) ShellColors.TileCalls else ShellColors.TileAlerts)
                Text(
                    stringResource(if (facts.bluetoothOn) R.string.shell_bluetooth_on_body else R.string.shell_bluetooth_off_body),
                    style = MaterialTheme.typography.bodyLarge,
                    color = ShellColors.TextPrimary,
                    modifier = Modifier.weight(1f).semantics { liveRegion = LiveRegionMode.Polite },
                )
            }
            if (!facts.bluetoothOn) {
                if (facts.nearbyGranted) {
                    SecondaryButton(stringResource(R.string.shell_bluetooth_turn_on), actions.turnOnBluetooth)
                } else {
                    BodyText(stringResource(R.string.shell_pair_needs_nearby))
                }
            }
        }
    }
}
