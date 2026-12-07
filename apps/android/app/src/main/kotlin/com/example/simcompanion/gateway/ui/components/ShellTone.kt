package com.example.simcompanion.gateway.ui.components

import androidx.annotation.DrawableRes
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.size
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.dp
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.shell.model.StatusTone

/**
 * The colours of a [StatusTone] in the phone's Material 3 scheme (D37): its accent, for a symbol and a status word on
 * the page's surface, and its container pair, for the Home hero card. Only the scheme's own roles, so the colours follow
 * the wallpaper and light or dark, and Material's tonal pairs keep the text readable on them.
 */
data class ToneColors(val accent: Color, val container: Color, val onContainer: Color)

fun StatusTone.colors(scheme: ColorScheme): ToneColors = when (this) {
    StatusTone.POSITIVE -> ToneColors(scheme.primary, scheme.primaryContainer, scheme.onPrimaryContainer)
    StatusTone.INFO -> ToneColors(scheme.secondary, scheme.secondaryContainer, scheme.onSecondaryContainer)
    StatusTone.NEUTRAL -> ToneColors(scheme.onSurfaceVariant, scheme.surfaceContainerHighest, scheme.onSurface)
    StatusTone.ATTENTION -> ToneColors(scheme.tertiary, scheme.tertiaryContainer, scheme.onTertiaryContainer)
    StatusTone.ERROR -> ToneColors(scheme.error, scheme.errorContainer, scheme.onErrorContainer)
}

/** The tone's own symbol, shown next to its word (never colour alone, spec section 21). */
@get:DrawableRes
val StatusTone.icon: Int
    get() = when (this) {
        StatusTone.POSITIVE -> R.drawable.ic_shell_check
        StatusTone.INFO, StatusTone.NEUTRAL -> R.drawable.ic_shell_info
        StatusTone.ATTENTION -> R.drawable.ic_shell_hourglass
        StatusTone.ERROR -> R.drawable.ic_shell_error
    }

/**
 * A status in a list row (the D28 preview's StatusPill): the tone's symbol and a word in the tone's accent colour. Plain
 * text, not a chip: Material's chips are buttons, and this is not one.
 */
@Composable
fun StatusLabel(text: String, tone: StatusTone, modifier: Modifier = Modifier) {
    val color = tone.colors(MaterialTheme.colorScheme).accent
    Row(modifier, horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(painterResource(tone.icon), contentDescription = null, tint = color, modifier = Modifier.size(18.dp))
        Text(text, style = MaterialTheme.typography.labelLarge, color = color)
    }
}
