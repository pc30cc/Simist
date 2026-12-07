package com.example.simcompanion.gateway.ui.components

import androidx.compose.material3.ListItemShapes
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import com.example.simcompanion.gateway.R

/**
 * Something the shell does not offer, said honestly (UnavailableRow; COPY-RULES section 7): a list row with the info
 * symbol, a title and one reason, and at most one action below them. Never a disabled switch that looks like a setting.
 */
@Composable
fun UnavailableRow(
    title: String,
    reason: String,
    shapes: ListItemShapes,
    modifier: Modifier = Modifier,
    action: (@Composable () -> Unit)? = null,
) {
    ShellRow(
        title = title,
        shapes = shapes,
        modifier = modifier,
        icon = R.drawable.ic_shell_info,
        supporting = reason,
        below = action?.let { { it() } },
    )
}
