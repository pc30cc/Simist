package com.example.simcompanion.gateway.shell.screens

import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.res.stringResource
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.shell.ShellActions
import com.example.simcompanion.gateway.shell.ShellFacts
import com.example.simcompanion.gateway.ui.components.SectionHeader
import com.example.simcompanion.gateway.ui.components.ShellGroup
import com.example.simcompanion.gateway.ui.components.ShellRow

/**
 * Settings (D17-UI-PLAN.md section 9; D37: Material 3 list rows, as Android's own Settings): Language (the app's own
 * list, [LanguageDialog]: the four languages with no region, owner 2026-12-08; the row names the app's own language, or
 * "Same as the phone"), Diagnostics (the existing development facts, embedded), Legal notices (the third-party notices;
 * no "open-source" wording, owner 2026-12-08), About (version; not a button), and, in a build with the development
 * screens only ([ShellFacts.developmentScreens]: not a product build, WS-SELFADB S6), a Developer section whose one row
 * opens them (MainActivity). Only a language chosen in the dialog changes anything (the app's
 * language); nothing here changes the link or the pairing.
 */
@Composable
fun SettingsScreen(
    facts: ShellFacts,
    actions: ShellActions,
    onBack: () -> Unit,
    onLicences: () -> Unit,
    onDiagnostics: () -> Unit,
) {
    var choosingLanguage by rememberSaveable { mutableStateOf(false) }
    if (choosingLanguage) {
        LanguageDialog(
            current = facts.languageChoice,
            onChoose = {
                choosingLanguage = false
                actions.chooseLanguage(it)
            },
            onDismiss = { choosingLanguage = false },
        )
    }
    ShellPage(title = stringResource(R.string.shell_settings_title), onBack = onBack) {
        ShellGroup(4) { i, shapes ->
            when (i) {
                0 -> ShellRow(
                    title = stringResource(R.string.shell_settings_language),
                    shapes = shapes,
                    icon = R.drawable.ic_shell_globe,
                    supporting = facts.language ?: stringResource(R.string.shell_settings_language_system),
                    onClick = { choosingLanguage = true },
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
        if (facts.developmentScreens) {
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
}
