package com.example.simcompanion.gateway.ui.components

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.dp
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.ui.theme.ShellColors
import com.example.simcompanion.gateway.ui.theme.ShellSpace

/**
 * Something the shell does not offer, said honestly (UnavailableRow; COPY-RULES section 7): an info symbol, a title
 * and one reason, and at most one action below. Never a disabled switch that looks like a setting.
 */
@Composable
fun UnavailableRow(
    title: String,
    reason: String,
    modifier: Modifier = Modifier,
    action: (@Composable () -> Unit)? = null,
) {
    Row(
        modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(ShellSpace.cardGap),
        verticalAlignment = Alignment.Top,
    ) {
        Icon(
            painterResource(R.drawable.ic_shell_info),
            contentDescription = null,
            tint = ShellColors.StatusInfo,
            modifier = Modifier.size(20.dp),
        )
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(ShellSpace.grid)) {
            Text(title, style = MaterialTheme.typography.titleMedium, color = ShellColors.TextPrimary)
            Text(reason, style = MaterialTheme.typography.bodyMedium, color = ShellColors.TextSecondary)
            action?.invoke()
        }
    }
}
