package com.example.simcompanion.gateway.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import com.example.simcompanion.gateway.ui.theme.ShellColors
import com.example.simcompanion.gateway.ui.theme.ShellDimens
import com.example.simcompanion.gateway.ui.theme.ShellSpace

/**
 * The shell's background (D17-UI-PLAN.md section 5): the Nightglass vertical gradient with a soft glow centred at the
 * top. Static: nothing animates on the gateway (battery).
 */
@Composable
fun ShellBackground(modifier: Modifier = Modifier, content: @Composable BoxScope.() -> Unit) {
    val stop = ShellDimens.of("background.middle_stop")
    val glow = ShellColors.BackgroundGlow.copy(alpha = ShellDimens.of("background.glow_opacity"))
    Box(
        modifier
            .fillMaxSize()
            .background(
                Brush.verticalGradient(
                    0f to ShellColors.BackgroundTop,
                    stop to ShellColors.BackgroundMiddle,
                    1f to ShellColors.BackgroundBottom,
                ),
            )
            .drawBehind {
                drawRect(
                    Brush.radialGradient(
                        colors = listOf(glow, Color.Transparent),
                        center = Offset(size.width / 2f, 0f),
                        radius = size.width * 0.9f,
                    ),
                )
            },
        content = content,
    )
}

/**
 * A content card (ShellCard in the plan's component list): white at 7% over the background with a 1 dp stroke of
 * white at 10%, radius 24, padding 16. Never blurred (Android has no glass here); content cards are never translucent
 * enough to hide text contrast (ShellColorsTest checks every text colour on the three tinted stops).
 */
@Composable
fun ShellCard(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    val shape = RoundedCornerShape(ShellSpace.cardRadius)
    Column(
        modifier
            .fillMaxWidth()
            .clip(shape)
            .background(ShellColors.CardTint.copy(alpha = ShellDimens.of("card.tint_opacity")))
            .border(ShellSpace.cardStroke, ShellColors.CardStroke.copy(alpha = ShellDimens.of("card.stroke_opacity")), shape)
            .padding(ShellSpace.cardPadding),
        verticalArrangement = Arrangement.spacedBy(ShellSpace.grid * 3),
        content = content,
    )
}
