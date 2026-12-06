package com.example.simcompanion.gateway.shell.screens

import androidx.annotation.DrawableRes
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.shell.model.GatewaySetupFlow
import com.example.simcompanion.gateway.ui.components.IconTile
import com.example.simcompanion.gateway.ui.components.PrimaryGradientButton
import com.example.simcompanion.gateway.ui.components.ShellCard
import com.example.simcompanion.gateway.ui.theme.ShellColors
import com.example.simcompanion.gateway.ui.theme.ShellSpace

/**
 * Welcome (first run of the gateway shell; a paired phone opens on Home instead): this phone's role (it stays with
 * the SIM, charged and near the iPhone), that the phones talk directly over Bluetooth with nothing going through a
 * server, what works today (pairing and the link work, messages and calls are in testing; the call audio card says
 * "Not yet" with its reason, ShellAvailability.callAudio), and that the iPhone uses only what is allowed here.
 * "Set up this phone" starts the steps.
 */
@Composable
fun WelcomeScreen(onStart: () -> Unit, onSettings: () -> Unit) {
    ShellPage(
        title = stringResource(GatewaySetupFlow.Step.WELCOME.title),
        onBack = null,
        actions = { TopBarIcon(R.drawable.ic_shell_settings, stringResource(R.string.shell_settings_title), onSettings) },
        bottom = { PrimaryGradientButton(stringResource(R.string.shell_welcome_start), onStart) },
    ) {
        PreviewNote()
        ShellCard {
            Fact(R.drawable.ic_shell_phone, ShellColors.TileSim, stringResource(R.string.shell_welcome_role))
            Fact(R.drawable.ic_shell_nearby, ShellColors.TileMessages, stringResource(R.string.shell_welcome_local))
            Fact(R.drawable.ic_shell_link, ShellColors.TilePrivacy, stringResource(R.string.shell_welcome_testing))
            Fact(R.drawable.ic_shell_check, ShellColors.TileCalls, stringResource(R.string.shell_welcome_shares))
        }
        CallAudioCard()
    }
}

@Composable
private fun Fact(@DrawableRes icon: Int, tile: Color, text: String) {
    Row(horizontalArrangement = Arrangement.spacedBy(ShellSpace.cardGap), verticalAlignment = Alignment.Top) {
        IconTile(icon, tile)
        Text(text, style = MaterialTheme.typography.bodyLarge, color = ShellColors.TextPrimary, modifier = Modifier.weight(1f))
    }
}
