package com.example.simcompanion.gateway.shell.screens

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.shell.ShellLanguage
import com.example.simcompanion.gateway.ui.theme.ShellSpace

/**
 * The app's language (owner, 2026-12-08): Material's single-choice dialog, as Android's own Settings asks for one of a
 * few values, with "Same as the phone" and the four languages, each named in its own language with no region
 * ([ShellLanguage]: «فارسی» alone). Choosing a row closes the dialog and sets that language; the current one only closes
 * it. Cancel changes nothing.
 */
@Composable
fun LanguageDialog(current: ShellLanguage?, onChoose: (ShellLanguage?) -> Unit, onDismiss: () -> Unit) {
    val options: List<ShellLanguage?> = listOf(null) + ShellLanguage.entries
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.shell_settings_language)) },
        text = {
            Column(Modifier.selectableGroup()) {
                for (option in options) {
                    val selected = option == current
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .heightIn(min = ShellSpace.touchMin)
                            .selectable(
                                selected = selected,
                                role = Role.RadioButton,
                                onClick = { if (selected) onDismiss() else onChoose(option) },
                            ),
                        horizontalArrangement = Arrangement.spacedBy(16.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        RadioButton(selected = selected, onClick = null)
                        Text(
                            option?.endonym ?: stringResource(R.string.shell_settings_language_system),
                            style = MaterialTheme.typography.bodyLarge,
                        )
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.shell_cancel)) } },
    )
}
