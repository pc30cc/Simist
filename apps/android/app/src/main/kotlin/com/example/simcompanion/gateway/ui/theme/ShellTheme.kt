package com.example.simcompanion.gateway.ui.theme

import android.content.Context
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

/**
 * The gateway shell's theme (D17 development preview, D21; owner decision D37: the gateway looks and behaves like
 * Android itself; docs/product/ANDROID-MATERIAL-SHELL.md). Standard Material 3 as Android's own apps use it: the phone's
 * dynamic colours ([ShellScheme]; Android 12 and later, always there at minSdk 33), light or dark as the phone's own
 * setting says ([isSystemInDarkTheme]; a change recreates the activity), and the Material type scale with taller lines
 * for Arabic and Persian, and Vazirmatn for Persian ([ShellType]). Only ShellActivity uses this theme; MainActivity,
 * DiagnosticsScreen, DialerActivity and InCallActivity keep their own system light/dark colours, and DialerActivity and
 * InCallActivity take the same type scale ([ShellType.forLanguage]).
 */
@Composable
fun ShellTheme(content: @Composable () -> Unit) {
    val context = LocalContext.current
    val dark = isSystemInDarkTheme()
    val scheme = remember(context, dark) { ShellScheme.colorScheme(context, dark) }
    val language = LocalConfiguration.current.locales[0].language
    val typography = remember(language) { ShellType.forLanguage(language) }
    MaterialTheme(colorScheme = scheme, typography = typography, content = content)
}

/**
 * Which colour scheme the shell draws with (D37): always the phone's own dynamic colours, light or dark as the system
 * setting says. No colour of our own and no fallback: dynamic colour exists on every phone the app installs on
 * (minSdk 33). A plain function, so the choice is tested on the JVM (ShellThemeTest).
 */
object ShellScheme {
    enum class Choice { DYNAMIC_LIGHT, DYNAMIC_DARK }

    fun choose(dark: Boolean): Choice = if (dark) Choice.DYNAMIC_DARK else Choice.DYNAMIC_LIGHT

    fun colorScheme(context: Context, dark: Boolean): ColorScheme = when (choose(dark)) {
        Choice.DYNAMIC_LIGHT -> dynamicLightColorScheme(context)
        Choice.DYNAMIC_DARK -> dynamicDarkColorScheme(context)
    }
}

/**
 * The scheme's surface roles the shell's pages are made of (D37), as Android's own Settings groups its lists: the page
 * (and its top and bottom bars) on surfaceContainer, the grouped list rows on surfaceBright, a step lighter in light
 * and dark alike, so a group stands out without a border or a shadow.
 */
object ShellSurfaces {
    fun page(scheme: ColorScheme): Color = scheme.surfaceContainer

    fun row(scheme: ColorScheme): Color = scheme.surfaceBright

    /** The top bar once the page has scrolled under it. */
    fun scrolledBar(scheme: ColorScheme): Color = scheme.surfaceContainerHigh
}

/**
 * The few sizes the shell still sets itself, as dp: the 48 dp touch target (tokens.json `size.touch_min_android`) and
 * the pairing code's plate (`size.qr_min_android`, `radius.qr_plate`, `qr.plate_padding`), read from [ShellDimens].
 * Everything else is Material's own spacing (16 dp margins, the list and button defaults).
 */
object ShellSpace {
    private fun dp(name: String): Dp = ShellDimens.of(name).dp

    val touchMin = dp("size.touch_min_android")
    val qrMin = dp("size.qr_min_android")
    val qrPlateRadius = dp("radius.qr_plate")
    val qrPlatePadding = dp("qr.plate_padding")

    /** Material's compact-window margin. */
    val margin = 16.dp
}
