package com.example.simcompanion.gateway.shell.screens

import androidx.compose.runtime.Composable
import androidx.compose.ui.res.stringResource
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.media.CallAudioSetupUi
import com.example.simcompanion.gateway.shell.model.GatewaySetupFlow
import com.example.simcompanion.gateway.ui.components.ShellButton
import com.example.simcompanion.gateway.ui.components.ShellGroup
import com.example.simcompanion.gateway.ui.components.ShellRow

/**
 * Welcome (first run of the gateway shell; a paired phone opens on Home instead): this phone's role (it stays with
 * the SIM, charged and near the iPhone), that the phones talk directly over Bluetooth with nothing going through a
 * server, what works today (pairing and the link work, messages and calls are in testing; the call audio row says
 * "Not yet" with its reason, ShellAvailability.callAudio, or, in a build that carries the route, the route's own row
 * [callAudio], which opens its page), and that the iPhone uses only what is allowed here, as one
 * group of list rows. "Set up this phone" at the bottom starts the steps; Settings sits in the top bar.
 */
@Composable
fun WelcomeScreen(
    onStart: () -> Unit,
    onSettings: () -> Unit,
    callAudio: CallAudioSetupUi? = null,
    onCallAudio: () -> Unit = {},
) {
    ShellPage(
        title = stringResource(GatewaySetupFlow.Step.WELCOME.title),
        onBack = null,
        actions = { TopBarIcon(R.drawable.ic_shell_settings, stringResource(R.string.shell_settings_title), onSettings) },
        primary = { ShellButton(stringResource(R.string.shell_welcome_start), onStart) },
    ) {
        PreviewNote()
        val facts = listOf(
            R.drawable.ic_shell_phone to R.string.shell_welcome_role,
            R.drawable.ic_shell_nearby to R.string.shell_welcome_local,
            R.drawable.ic_shell_link to R.string.shell_welcome_testing,
            R.drawable.ic_shell_check to R.string.shell_welcome_shares,
        )
        ShellGroup(facts.size) { i, shapes ->
            ShellRow(stringResource(facts[i].second), shapes, icon = facts[i].first)
        }
        CallAudioSection(callAudio, onCallAudio)
    }
}
