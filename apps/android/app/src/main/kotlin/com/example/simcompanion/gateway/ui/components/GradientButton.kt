package com.example.simcompanion.gateway.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import com.example.simcompanion.gateway.ui.theme.ShellColors
import com.example.simcompanion.gateway.ui.theme.ShellDimens
import com.example.simcompanion.gateway.ui.theme.ShellSpace

private val Capsule = RoundedCornerShape(percent = 50)

/**
 * The shell's primary button (D17-UI-PLAN.md section 5): a capsule at least 52 dp high, the accent gradient from start
 * to end (so it follows the layout direction), a white label and a coloured glow; disabled it is flat with the label
 * at 60%. A real button for TalkBack (Role.Button, a disabled state); the label is never upper-cased.
 */
@Composable
fun PrimaryGradientButton(text: String, onClick: () -> Unit, modifier: Modifier = Modifier, enabled: Boolean = true) {
    val glow = ShellColors.ButtonGlow.copy(alpha = ShellDimens.of("button.glow_opacity"))
    val gradient = listOf(ShellColors.ButtonGradientStart, ShellColors.ButtonGradientEnd)
        .let { if (LocalLayoutDirection.current == LayoutDirection.Rtl) it.reversed() else it }
    Box(
        modifier
            .fillMaxWidth()
            .heightIn(min = ShellSpace.buttonMinHeight)
            .then(if (enabled) Modifier.shadow(ShellSpace.glowY, Capsule, ambientColor = glow, spotColor = glow) else Modifier)
            .clip(Capsule)
            .background(
                if (enabled) Brush.horizontalGradient(gradient)
                else SolidColor(ShellColors.ButtonDisabled),
            )
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .padding(horizontal = 24.dp, vertical = 14.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text,
            color = ShellColors.ButtonLabel.copy(alpha = if (enabled) 1f else ShellDimens.of("button.disabled_label_opacity")),
            style = MaterialTheme.typography.labelLarge,
            textAlign = TextAlign.Center,
        )
    }
}

/**
 * The secondary button: a tonal capsule on the opaque tonal fill ([ShellColors.TonalFill], tokens.json
 * secondary_container), at least 52 dp high, so its label keeps at least 4.5:1 over every stop and card (ShellColorsTest).
 * [destructive] gives the label the danger colour (Forget this iPhone); the confirmation dialog still asks first.
 */
@Composable
fun SecondaryButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    destructive: Boolean = false,
) {
    FilledTonalButton(
        onClick = onClick,
        enabled = enabled,
        shape = Capsule,
        colors = ButtonDefaults.filledTonalButtonColors(
            containerColor = ShellColors.TonalFill,
            contentColor = if (destructive) ShellColors.TonalDestructiveLabel else ShellColors.TonalLabel,
            disabledContainerColor = ShellColors.ButtonDisabled,
            disabledContentColor = ShellColors.ButtonLabel.copy(alpha = ShellDimens.of("button.disabled_label_opacity")),
        ),
        modifier = modifier.heightIn(min = ShellSpace.buttonMinHeight),
    ) {
        Text(text, style = MaterialTheme.typography.labelLarge, textAlign = TextAlign.Center)
    }
}
