package com.example.simcompanion.gateway.ui.theme

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.io.File
import kotlin.math.pow
import kotlin.math.roundToInt

/**
 * The gateway shell's colours and numbers equal `packages/design/tokens.json`, the single source the iPhone's
 * ShellTokens.swift mirrors too (D17 step U6), and meet its contrast floors (WCAG 2.x, as ShellTokensTests checks on
 * the iPhone side): every text colour at least 4.5:1 on every background it can sit on (the three gradient stops, the
 * flat fallback, the glow over the top, each card tint over each stop, the solid card), white glyphs on every icon tile
 * at least 3:1, button labels at least 4.5:1 (the disabled label as drawn, at 60 % over its fill; the secondary button's
 * label and its destructive label on the tonal fill, which is opaque, so no stop or card behind it changes that), the
 * step chip's accent text on the same fill, the banners, and the Material 3 dark pairs. Robolectric only for org.json.
 * Run from apps/android/app, so the repository root is ../../..
 */
@RunWith(RobolectricTestRunner::class)
class ShellColorsTest {
    private val tokens: JSONObject by lazy {
        val file = File("../../../packages/design/tokens.json")
        assertTrue("tokens.json at ${file.absolutePath}", file.isFile)
        JSONObject(file.readText())
    }

    private fun hex(c: Color): String = "#%06X".format(c.toArgb() and 0xFFFFFF)

    private fun group(name: String): Map<String, Any> {
        val o = tokens.getJSONObject(name)
        return o.keys().asSequence().associateWith { o.get(it) }
    }

    @Test
    fun theColoursAreTheTokens() {
        assertEquals("simcompanion-design-tokens", tokens.getString("format"))
        assertEquals("dark", tokens.getString("appearance"))
        val json = group("color")
        assertEquals("names and order", json.keys.toList(), ShellColors.tokens.keys.toList())
        for ((name, color) in ShellColors.tokens) assertEquals(name, json[name], hex(color))
        val material = group("android_material3_dark")
        assertEquals(material.keys.toList(), ShellColors.materialDark.keys.toList())
        for ((name, color) in ShellColors.materialDark) assertEquals(name, material[name], hex(color))
    }

    @Test
    fun theNumbersAreTheTokens() {
        val json = group("number")
        assertEquals("names and order", json.keys.toList(), ShellDimens.tokens.keys.toList())
        for ((name, value) in ShellDimens.tokens) {
            assertEquals(name, (json.getValue(name) as Number).toDouble(), value.toDouble(), 1e-6)
        }
    }

    @Test
    fun theSchemeIsTheMaterialGroup() {
        val s = ShellColors.scheme
        val m = ShellColors.materialDark
        assertEquals(m["primary"], s.primary)
        assertEquals(m["on_primary"], s.onPrimary)
        assertEquals(m["background"], s.background)
        assertEquals(m["surface"], s.surface)
        assertEquals(m["on_surface"], s.onSurface)
        assertEquals(m["secondary_container"], s.secondaryContainer)
        assertEquals(m["on_secondary_container"], s.onSecondaryContainer)
        assertEquals(m["error"], s.error)
        assertEquals(m["outline_variant"], s.outlineVariant)
        // The scheme's background and surfaces are the shared ones.
        assertEquals(ShellColors.BackgroundTop, s.background)
        assertEquals(ShellColors.BackgroundMiddle, s.surface)
        assertEquals(ShellColors.TextPrimary, s.onSurface)
    }

    @Test
    fun textMeetsItsThresholdOnEveryBackground() {
        val min = tokens.getJSONObject("contrast").getDouble("text_min")
        assertEquals(9, backgrounds.size)
        val texts = listOf(
            ShellColors.TextPrimary, ShellColors.TextSecondary, ShellColors.TextTertiary, ShellColors.TextAccent,
            ShellColors.StatusSuccess, ShellColors.StatusWarning, ShellColors.StatusDanger, ShellColors.StatusInfo,
        )
        for (t in texts) for (b in backgrounds) {
            assertTrue("${hex(t)} on ${hex(b)}: ${contrast(t, b)}", contrast(t, b) >= min)
        }
        // The values the plan quotes (minimum over all backgrounds), as on the iPhone side.
        assertEquals(11.74, backgrounds.minOf { contrast(ShellColors.TextPrimary, it) }, 0.01)
        assertEquals(5.07, backgrounds.minOf { contrast(ShellColors.TextTertiary, it) }, 0.01)
        assertEquals(5.06, backgrounds.minOf { contrast(ShellColors.StatusDanger, it) }, 0.01)
    }

    @Test
    fun glyphsOnTilesAndLabelsOnButtons() {
        val c = tokens.getJSONObject("contrast")
        for (tile in listOf(
            ShellColors.TileCalls, ShellColors.TileMessages, ShellColors.TileContacts, ShellColors.TileSim,
            ShellColors.TilePrivacy, ShellColors.TileHelp, ShellColors.TileAlerts, ShellColors.TileSettings,
        )) {
            assertTrue(hex(tile), contrast(ShellColors.TileGlyph, tile) >= c.getDouble("tile_glyph_min"))
        }
        val label = c.getDouble("button_label_min")
        for (b in listOf(ShellColors.ButtonGradientStart, ShellColors.ButtonGradientEnd, ShellColors.ButtonDisabled)) {
            assertTrue(hex(b), contrast(ShellColors.ButtonLabel, b) >= label)
        }
        val disabled = over(ShellColors.ButtonLabel, ShellColors.ButtonDisabled, ShellDimens.of("button.disabled_label_opacity"))
        assertTrue("disabled label ${hex(disabled)}", contrast(disabled, ShellColors.ButtonDisabled) >= label)
        // SecondaryButton and SetupStepChip draw on the tonal fill: opaque, so the label contrast is the same over every
        // background stop and card. Each colour drawn on it, at its threshold.
        assertEquals("the tonal fill is opaque", 1f, ShellColors.TonalFill.alpha)
        assertEquals(ShellColors.materialDark["secondary_container"], ShellColors.TonalFill)
        assertEquals(ShellColors.materialDark["on_secondary_container"], ShellColors.TonalLabel)
        assertEquals(ShellColors.StatusDanger, ShellColors.TonalDestructiveLabel)
        for (l in listOf(ShellColors.TonalLabel, ShellColors.TonalDestructiveLabel)) {
            val ratio = contrast(l, ShellColors.TonalFill)
            assertTrue("${hex(l)} on ${hex(ShellColors.TonalFill)}: $ratio", ratio >= label)
        }
        assertEquals(4.81, contrast(ShellColors.TonalDestructiveLabel, ShellColors.TonalFill), 0.01)
        val text = c.getDouble("text_min")
        assertTrue("step chip", contrast(ShellColors.TextAccent, ShellColors.TonalFill) >= text)
        assertTrue(contrast(ShellColors.BannerSampleText, ShellColors.BannerSampleBackground) >= text)
        assertTrue(contrast(ShellColors.BannerCallText, ShellColors.BannerCallBackground) >= text)
    }

    @Test
    fun theMaterialSchemeMeetsTheTextThreshold() {
        val min = tokens.getJSONObject("contrast").getDouble("text_min")
        val m = ShellColors.materialDark
        for ((fg, bg) in listOf(
            "on_primary" to "primary", "on_primary_container" to "primary_container", "on_background" to "background",
            "on_surface" to "surface", "on_surface" to "surface_container", "on_surface" to "surface_container_high",
            "on_surface_variant" to "surface", "on_surface_variant" to "surface_container_high", "on_error" to "error",
            "on_secondary_container" to "secondary_container", "error" to "secondary_container",
            "primary" to "background", "primary" to "surface_container_high", "error" to "surface_container_high",
        )) {
            assertTrue("$fg on $bg", contrast(m.getValue(fg), m.getValue(bg)) >= min)
        }
    }

    @Test
    fun theQrIsBlackOnWhiteAndLargeEnough() {
        assertEquals(Color.White, ShellColors.QrPlate)
        assertEquals(Color.Black, ShellColors.QrModule)
        assertEquals(4f, ShellDimens.of("qr.quiet_zone_modules"))
        assertTrue(ShellDimens.of("size.qr_min_android") >= 280f)
        assertTrue(ShellDimens.of("size.touch_min_android") >= 48f)
        assertTrue(ShellDimens.of("size.row_min") >= 48f)
        assertTrue(ShellDimens.of("button.min_height") >= 48f)
    }

    @Test
    fun colourArithmetic() {
        assertEquals(21.0, contrast(Color.White, Color.Black), 1e-9)
        assertEquals("#1C2135", hex(over(Color(0xFFFFFFFF), Color(0xFF0B1026), 0.07f)))
        assertEquals("#1F1B47", hex(over(Color(0xFF7B4FE0), Color(0xFF0B1026), 0.18f)))
    }

    private val backgrounds: List<Color>
        get() {
            val stops = listOf(ShellColors.BackgroundTop, ShellColors.BackgroundMiddle, ShellColors.BackgroundBottom)
            return stops + listOf(
                ShellColors.BackgroundFlat,
                over(ShellColors.BackgroundGlow, ShellColors.BackgroundTop, ShellDimens.of("background.glow_opacity")),
            ) + stops.map { over(ShellColors.CardTint, it, ShellDimens.of("card.tint_opacity")) } + ShellColors.CardSolid
        }

    private companion object {
        fun channels(c: Color): List<Int> = c.toArgb().let { listOf(it shr 16 and 0xFF, it shr 8 and 0xFF, it and 0xFF) }

        /** [fg] drawn at [opacity] over [bg], rounded to whole channel values (ShellColor.over on the iPhone side). */
        fun over(fg: Color, bg: Color, opacity: Float): Color {
            val (r, g, b) = channels(fg).zip(channels(bg)) { f, k -> (opacity * f + (1 - opacity) * k).roundToInt() }
            return Color(red = r, green = g, blue = b)
        }

        /** WCAG 2.x relative luminance. */
        fun luminance(c: Color): Double {
            val (r, g, b) = channels(c).map { v ->
                val s = v / 255.0
                if (s <= 0.03928) s / 12.92 else ((s + 0.055) / 1.055).pow(2.4)
            }
            return 0.2126 * r + 0.7152 * g + 0.0722 * b
        }

        fun contrast(a: Color, b: Color): Double {
            val (hi, lo) = listOf(luminance(a), luminance(b)).sortedDescending()
            return (hi + 0.05) / (lo + 0.05)
        }
    }
}
