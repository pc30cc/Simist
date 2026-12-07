package com.example.simcompanion.gateway.shell.screens

import androidx.compose.runtime.Composable
import androidx.compose.ui.res.stringResource
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.shell.ShellActions
import com.example.simcompanion.gateway.shell.ShellFacts
import com.example.simcompanion.gateway.ui.components.SectionHeader
import com.example.simcompanion.gateway.ui.components.ShellGroup
import com.example.simcompanion.gateway.ui.components.ShellRow

/**
 * Settings (D17-UI-PLAN.md section 9; D37: Material 3 list rows, as Android's own Settings): Language (the system's
 * per-app language page; the row names the app's own language, or "Same as the phone"), Diagnostics (the existing
 * development facts, embedded), Open-source licences, About (version; not a button), and a Developer section whose one
 * row opens the development screens (MainActivity). Nothing here changes the link, the pairing or a stored setting by
 * itself.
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
        ShellGroup(4) { i, shapes ->
            when (i) {
                0 -> ShellRow(
                    title = stringResource(R.string.shell_settings_language),
                    shapes = shapes,
                    icon = R.drawable.ic_shell_globe,
                    supporting = facts.language ?: stringResource(R.string.shell_settings_language_system),
                    onClick = actions.openLanguageSettings,
                )
                1 -> ShellRow(
                    title = stringResource(R.string.shell_settings_diagnostics),
                    shapes = shapes,
                    icon = R.drawable.ic_shell_info,
                    onClick = onDiagnostics,
                )
                2 -> ShellRow(
                    title = stringResource(R.string.shell_settings_licences),
                    shapes = shapes,
                    icon = R.drawable.ic_shell_contacts,
                    onClick = onLicences,
                )
                else -> ShellRow(
                    title = stringResource(R.string.shell_settings_about),
                    shapes = shapes,
                    icon = R.drawable.ic_shell_settings,
                    supporting = stringResource(R.string.shell_settings_version, facts.versionName, facts.versionCode),
                )
            }
        }
        SectionHeader(stringResource(R.string.shell_settings_developer))
        ShellGroup(1) { _, shapes ->
            ShellRow(
                title = stringResource(R.string.shell_settings_open_dev),
                shapes = shapes,
                icon = R.drawable.ic_shell_link,
                supporting = stringResource(R.string.shell_settings_dev_note),
                onClick = actions.openDevelopmentScreens,
            )
        }
    }
}
