package com.example.simcompanion.gateway.ui.components

import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextAlign

/**
 * Which Material 3 button a shell action is (D37), by its weight on the page, as Android's own apps choose: FILLED for
 * the page's one main action (Next, Set up this phone, Pair an iPhone, the Home status's action), TONAL for an action
 * inside a row (Allow, Turn on Bluetooth, Open app settings), OUTLINED for a lesser page action (Refresh, Cancel),
 * TEXT for the least (Skip), DESTRUCTIVE (an outlined button in the scheme's error colour) for Forget this iPhone.
 */
enum class ShellButtonStyle { FILLED, TONAL, OUTLINED, TEXT, DESTRUCTIVE }

/**
 * A shell button (ShellButton): the Material 3 button of [style] with its label, the standard shape, size, colours and
 * ripple: 40 dp high as drawn, inside Material's 48 dp minimum touch target, which is also the button TalkBack and the
 * tests see (ShellHomeSemanticsTest, ShellPagesSemanticsTest). The label wraps at large font sizes, never cut short.
 */
@Composable
fun ShellButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    style: ShellButtonStyle = ShellButtonStyle.FILLED,
    enabled: Boolean = true,
) {
    val label: @Composable () -> Unit = { Text(text, textAlign = TextAlign.Center) }
    when (style) {
        ShellButtonStyle.FILLED -> Button(onClick = onClick, modifier = modifier, enabled = enabled) { label() }
        ShellButtonStyle.TONAL -> FilledTonalButton(onClick = onClick, modifier = modifier, enabled = enabled) { label() }
        ShellButtonStyle.OUTLINED -> OutlinedButton(onClick = onClick, modifier = modifier, enabled = enabled) { label() }
        ShellButtonStyle.TEXT -> TextButton(onClick = onClick, modifier = modifier, enabled = enabled) { label() }
        ShellButtonStyle.DESTRUCTIVE -> OutlinedButton(
            onClick = onClick,
            modifier = modifier,
            enabled = enabled,
            colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error),
        ) { label() }
    }
}
