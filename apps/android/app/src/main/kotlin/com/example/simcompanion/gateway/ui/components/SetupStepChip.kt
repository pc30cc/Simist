package com.example.simcompanion.gateway.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.dp
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.ui.theme.ShellColors
import com.example.simcompanion.gateway.ui.theme.ShellSpace

/**
 * "Setup 1 of 5" (SetupStepChip; our wording, COPY-RULES section 9). TalkBack reads it as a value (its state
 * description), not as a heading or a button. The numbers follow the locale's digits (the string's %1$d and %2$d are
 * formatted in the resources' locale).
 */
@Composable
fun SetupStepChip(number: Int, total: Int, modifier: Modifier = Modifier) {
    val label = stringResource(R.string.shell_setup_step, number, total)
    Text(
        label,
        style = MaterialTheme.typography.labelMedium,
        color = ShellColors.TextAccent,
        modifier = modifier
            .clip(RoundedCornerShape(percent = 50))
            .background(Color.White.copy(alpha = 0.10f))
            .padding(horizontal = ShellSpace.cardGap, vertical = 6.dp)
            .clearAndSetSemantics { stateDescription = label },
    )
}
