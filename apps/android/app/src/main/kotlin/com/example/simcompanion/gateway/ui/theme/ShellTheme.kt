package com.example.simcompanion.gateway.ui.theme

import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

/**
 * The gateway shell's theme (D17 development preview, D21): the Nightglass dark scheme ([ShellColors.scheme]) always,
 * no dynamic colour, and [ShellType]'s scale with taller lines for Arabic, Persian and Urdu. Only ShellActivity uses it;
 * MainActivity, DiagnosticsScreen, DialerActivity and InCallActivity keep their own system light/dark themes.
 */
@Composable
fun ShellTheme(content: @Composable () -> Unit) {
    val language = LocalConfiguration.current.locales[0].language
    val typography = remember(language) { ShellType.typography(ShellType.needsTallLines(language)) }
    MaterialTheme(colorScheme = ShellColors.scheme, typography = typography, content = content)
}

/** Spacing, sizes and radii from [ShellDimens] (tokens.json), as dp. */
object ShellSpace {
    private fun dp(name: String): Dp = ShellDimens.of(name).dp

    val grid = dp("spacing.grid")
    val cardGap = dp("spacing.card_gap")
    val cardPadding = dp("spacing.card_padding")
    val screenMargin = dp("spacing.screen_margin")
    val sectionGap = dp("spacing.section_gap")
    val rowMin = dp("size.row_min")
    val touchMin = dp("size.touch_min_android")
    val buttonMinHeight = dp("button.min_height")
    val iconTile = dp("size.icon_tile")
    val qrMin = dp("size.qr_min_android")
    val cardRadius = dp("radius.card")
    val innerRadius = dp("radius.inner")
    val iconTileRadius = dp("radius.icon_tile")
    val qrPlateRadius = dp("radius.qr_plate")
    val qrPlatePadding = dp("qr.plate_padding")
    val cardStroke = dp("card.stroke_width")
    val glowRadius = dp("button.glow_radius")
    val glowY = dp("button.glow_y")
}
