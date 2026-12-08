package com.example.simcompanion.gateway.shell

import androidx.compose.material3.ColorScheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.text.TextStyle
import com.example.simcompanion.gateway.ui.theme.ShellScheme
import com.example.simcompanion.gateway.ui.theme.ShellSurfaces
import com.example.simcompanion.gateway.ui.theme.ShellType
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import kotlin.reflect.KProperty1

/**
 * The gateway shell's Material 3 theme (owner decision D37; docs/product/ANDROID-MATERIAL-SHELL.md): the phone's own
 * dynamic colours, light or dark as the phone's setting says, and Material's type scale with taller lines for Arabic
 * and Persian only (Urdu left the app with owner decision D34). The choices are plain functions (ShellScheme,
 * ShellType), checked on the JVM; ShellTheme is then rendered under Robolectric in light, dark, Persian, Arabic and
 * English to check it applies them.
 */
@RunWith(RobolectricTestRunner::class)
class ShellMaterialThemeTest {
    /** All thirty styles of the Material 3 type scale (the fifteen base styles and their emphasized forms). */
    private val styles: List<KProperty1<Typography, TextStyle>> = listOf(
        Typography::displayLarge, Typography::displayMedium, Typography::displaySmall,
        Typography::headlineLarge, Typography::headlineMedium, Typography::headlineSmall,
        Typography::titleLarge, Typography::titleMedium, Typography::titleSmall,
        Typography::bodyLarge, Typography::bodyMedium, Typography::bodySmall,
        Typography::labelLarge, Typography::labelMedium, Typography::labelSmall,
        Typography::displayLargeEmphasized, Typography::displayMediumEmphasized, Typography::displaySmallEmphasized,
        Typography::headlineLargeEmphasized, Typography::headlineMediumEmphasized, Typography::headlineSmallEmphasized,
        Typography::titleLargeEmphasized, Typography::titleMediumEmphasized, Typography::titleSmallEmphasized,
        Typography::bodyLargeEmphasized, Typography::bodyMediumEmphasized, Typography::bodySmallEmphasized,
        Typography::labelLargeEmphasized, Typography::labelMediumEmphasized, Typography::labelSmallEmphasized,
    )

    /** The roles the shell draws with, compared one by one (ColorScheme has no equals of its own). */
    private fun roles(s: ColorScheme): List<Color> = listOf(
        s.primary, s.onPrimary, s.primaryContainer, s.onPrimaryContainer,
        s.secondary, s.onSecondary, s.secondaryContainer, s.onSecondaryContainer,
        s.tertiary, s.onTertiary, s.tertiaryContainer, s.onTertiaryContainer,
        s.error, s.onError, s.errorContainer, s.onErrorContainer,
        s.background, s.onBackground, s.surface, s.onSurface, s.onSurfaceVariant, s.outline, s.outlineVariant,
        s.surfaceBright, s.surfaceContainer, s.surfaceContainerHigh, s.surfaceContainerHighest,
    )

    @Test
    fun theSchemeIsAlwaysThePhonesDynamicOneLightOrDark() {
        assertEquals(ShellScheme.Choice.DYNAMIC_LIGHT, ShellScheme.choose(dark = false))
        assertEquals(ShellScheme.Choice.DYNAMIC_DARK, ShellScheme.choose(dark = true))
        assertEquals(listOf(ShellScheme.Choice.DYNAMIC_LIGHT, ShellScheme.Choice.DYNAMIC_DARK), ShellScheme.Choice.entries)
    }

    private fun rendered(): Pair<ColorScheme, ShellRender> {
        var scheme: ColorScheme? = null
        val r = ShellRender { scheme = MaterialTheme.colorScheme }
        return scheme!! to r
    }

    @Test
    @Config(qualifiers = "notnight")
    fun aLightPhoneGetsTheDynamicLightScheme() {
        val (scheme, r) = rendered()
        assertEquals(roles(dynamicLightColorScheme(r.activity)), roles(scheme))
        assertNotEquals(roles(dynamicDarkColorScheme(r.activity)), roles(scheme))
        assertTrue("a light page", ShellSurfaces.page(scheme).luminance() > 0.5f)
        assertEquals(roles(dynamicLightColorScheme(r.activity)), roles(ShellScheme.colorScheme(r.activity, dark = false)))
    }

    @Test
    @Config(qualifiers = "night")
    fun aDarkPhoneGetsTheDynamicDarkScheme() {
        val (scheme, r) = rendered()
        assertEquals(roles(dynamicDarkColorScheme(r.activity)), roles(scheme))
        assertNotEquals(roles(dynamicLightColorScheme(r.activity)), roles(scheme))
        assertTrue("a dark page", ShellSurfaces.page(scheme).luminance() < 0.2f)
        assertEquals(roles(dynamicDarkColorScheme(r.activity)), roles(ShellScheme.colorScheme(r.activity, dark = true)))
    }

    /** The rows of a group stand out from the page in both themes, without a border or a shadow. */
    @Test
    fun rowsAreAToneApartFromThePage() {
        val (scheme, _) = rendered()
        assertNotEquals(ShellSurfaces.page(scheme), ShellSurfaces.row(scheme))
        assertEquals(scheme.surfaceContainer, ShellSurfaces.page(scheme))
        assertEquals(scheme.surfaceBright, ShellSurfaces.row(scheme))
    }

    @Test
    fun onlyArabicAndPersianGetTallerLines() {
        for (language in listOf("ar", "fa")) assertTrue(language, ShellType.needsTallLines(language))
        // Urdu is not an app language since D34: a phone set to it shows the shell in English, at Material's height.
        for (language in listOf("en", "tr", "ur", "zh", "in", "id", "he", "")) {
            assertFalse(language, ShellType.needsTallLines(language))
        }
        assertEquals(1.25f, ShellType.TALL_LINE_FACTOR)
    }

    @Test
    fun theTypeScaleIsMaterialsOwnWithEveryLineTallerForTheTallScripts() {
        val material = Typography()
        val plain = ShellType.typography(tallLines = false)
        val tall = ShellType.typography(tallLines = true)
        assertEquals(30, styles.size)
        for (style in styles) {
            val base = style.get(material)
            assertEquals(style.name, base, style.get(plain))
            val t = style.get(tall)
            assertEquals(style.name, base.lineHeight.value * 1.25f, t.lineHeight.value, 1e-4f)
            assertEquals(style.name, base.lineHeight.type, t.lineHeight.type)
            // Only the line height changes: the size, weight and letter spacing stay Material's.
            assertEquals(style.name, base.copy(lineHeight = t.lineHeight), t)
        }
    }

    private fun renderedBodyLarge(): TextStyle {
        var body: TextStyle? = null
        ShellRender { body = MaterialTheme.typography.bodyLarge }
        return body!!
    }

    @Test
    @Config(qualifiers = "fa")
    fun thePersianShellUsesTheTallLinesInVazirmatn() {
        assertEquals(ShellType.typography(tallLines = true, fontFamily = ShellType.vazirmatn).bodyLarge, renderedBodyLarge())
        assertEquals(ShellType.vazirmatn, renderedBodyLarge().fontFamily)
    }

    /** Vazirmatn is Persian's only (owner, 2026-12-08); Arabic, English and Turkish keep the system font. */
    @Test
    fun onlyPersianIsDrawnInTheBundledFont() {
        assertEquals(ShellType.vazirmatn, ShellType.fontFor("fa"))
        for (language in listOf("ar", "en", "tr", "ur", "")) assertNull(language, ShellType.fontFor(language))
        val material = Typography()
        val persian = ShellType.forLanguage("fa")
        for (style in styles) {
            val base = style.get(material)
            val p = style.get(persian)
            // Only the font family and the taller line change: the size, weight and letter spacing stay Material's.
            assertEquals(style.name, base.copy(lineHeight = p.lineHeight, fontFamily = ShellType.vazirmatn), p)
        }
        assertEquals(ShellType.typography(tallLines = true), ShellType.forLanguage("ar"))
        assertEquals(material, ShellType.forLanguage("en"))
        assertEquals(material, ShellType.forLanguage("tr"))
    }

    @Test
    @Config(qualifiers = "ar")
    fun theArabicShellUsesTheTallLines() =
        assertEquals(ShellType.typography(tallLines = true).bodyLarge, renderedBodyLarge())

    @Test
    @Config(qualifiers = "en")
    fun theEnglishShellUsesMaterialsLines() = assertEquals(Typography().bodyLarge, renderedBodyLarge())
}
