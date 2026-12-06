package com.example.simcompanion.gateway.shell.screens

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.res.stringResource
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.shell.ShellActions
import com.example.simcompanion.gateway.shell.ShellFacts
import com.example.simcompanion.gateway.ui.components.SecondaryButton
import com.example.simcompanion.gateway.ui.components.ShellCard
import com.example.simcompanion.gateway.ui.components.ShellRow
import com.example.simcompanion.gateway.ui.theme.ShellColors

/**
 * Settings (D17-UI-PLAN.md section 9): Language (the system's per-app language page; the row names the app's own
 * language, or "Same as the phone"), Diagnostics (the existing development facts, embedded), Open-source licences,
 * About (version) and a Developer section whose one button opens the development screens (MainActivity). Nothing here
 * changes the link, the pairing or a stored setting by itself.
 */
@Composable
fun SettingsScreen(
    facts: ShellFacts,
    actions: ShellActions,
    onBack: () -> Unit,
    onLicences: () -> Unit,
    onDiagnostics: () -> Unit,
) {
    ShellPage(title = stringResource(R.string.shell_settings_title), onBack = onBack) {
        ShellCard {
            ShellRow(
                R.drawable.ic_shell_globe, ShellColors.TileMessages, stringResource(R.string.shell_settings_language),
                value = facts.language ?: stringResource(R.string.shell_settings_language_system),
                onClick = actions.openLanguageSettings,
            )
            ShellRow(
                R.drawable.ic_shell_info, ShellColors.TileHelp, stringResource(R.string.shell_settings_diagnostics),
                onClick = onDiagnostics,
            )
            ShellRow(
                R.drawable.ic_shell_contacts, ShellColors.TileContacts, stringResource(R.string.shell_settings_licences),
                onClick = onLicences,
            )
            ShellRow(
                R.drawable.ic_shell_settings, ShellColors.TileSettings, stringResource(R.string.shell_settings_about),
                value = stringResource(R.string.shell_settings_version, facts.versionName, facts.versionCode),
            )
        }
        ShellCard {
            Text(
                stringResource(R.string.shell_settings_developer),
                style = MaterialTheme.typography.titleMedium,
                color = ShellColors.TextPrimary,
            )
            BodyText(stringResource(R.string.shell_settings_dev_note))
            SecondaryButton(stringResource(R.string.shell_settings_open_dev), actions.openDevelopmentScreens)
        }
    }
}
