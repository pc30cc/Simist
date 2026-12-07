package com.example.simcompanion.gateway.ui.theme

import androidx.compose.material3.ColorScheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.ui.graphics.Color

/**
 * The "Nightglass" colours of the gateway shell (D17 development preview, owner decision D21;
 * docs/product/D17-UI-PLAN.md section 5). A mirror of `packages/design/tokens.json`, the single source shared with the
 * iPhone (`SimCompanionShell/ShellTokens.swift`): ShellColorsTest requires every colour and number here to equal the
 * JSON and checks the contrast floors there (text 4.5:1 on every background and card, tile glyphs 3:1, button labels
 * 4.5:1). Used only by the shell; the development screens keep their system look. Dark only in this round.
 *
 * Since owner decision D37 the Android shell draws with the phone's own Material 3 colours (ShellTheme,
 * docs/product/ANDROID-MATERIAL-SHELL.md): of these colours it still draws only the pairing code's [QrPlate] (and the
 * code's black modules), in light and dark alike; [ShellDimens] still gives it the touch target and the code's sizes.
 * The rest stays here as the tested mirror of tokens.json, which the iPhone shell uses.
 */
object ShellColors {
    val BackgroundTop = Color(0xFF0B1026)
    val BackgroundMiddle = Color(0xFF151338)
    val BackgroundBottom = Color(0xFF261A52)
    val BackgroundFlat = Color(0xFF0E1230)
    val BackgroundGlow = Color(0xFF7B4FE0)
    val CardTint = Color(0xFFFFFFFF)
    val CardStroke = Color(0xFFFFFFFF)
    val CardSolid = Color(0xFF1A1F3D)
    val TextPrimary = Color(0xFFF4F5FB)
    val TextSecondary = Color(0xFFAEB3D1)
    val TextTertiary = Color(0xFF9AA2C4)
    val TextAccent = Color(0xFFA99BFF)
    val ButtonGradientStart = Color(0xFF4F5BD5)
    val ButtonGradientEnd = Color(0xFF7B4FE0)
    val ButtonLabel = Color(0xFFFFFFFF)
    val ButtonGlow = Color(0xFF7B4FE0)
    val ButtonDisabled = Color(0xFF3A3F66)
    val StatusSuccess = Color(0xFF3DDC97)
    val StatusWarning = Color(0xFFFFC24B)
    val StatusDanger = Color(0xFFFF7A7A)
    val StatusInfo = Color(0xFF6CB2FF)
    val TileGlyph = Color(0xFFFFFFFF)
    val TileCalls = Color(0xFF1F9D60)
    val TileMessages = Color(0xFF3D7BF5)
    val TileContacts = Color(0xFFD9741A)
    val TileSim = Color(0xFF12908F)
    val TilePrivacy = Color(0xFF8B5CF6)
    val TileHelp = Color(0xFFD93D76)
    val TileAlerts = Color(0xFFD93B40)
    val TileSettings = Color(0xFF5B6478)
    val BannerSampleBackground = Color(0xFFFFC24B)
    val BannerSampleText = Color(0xFF1F1400)
    val BannerCallBackground = Color(0xFF15803D)
    val BannerCallText = Color(0xFFFFFFFF)
    val QrPlate = Color(0xFFFFFFFF)
    val QrModule = Color(0xFF000000)

    /** The token names of `tokens.json`'s "color" group, in its order (ShellColorsTest compares them one by one). */
    val tokens: Map<String, Color> = linkedMapOf(
        "background.top" to BackgroundTop,
        "background.middle" to BackgroundMiddle,
        "background.bottom" to BackgroundBottom,
        "background.flat" to BackgroundFlat,
        "background.glow" to BackgroundGlow,
        "card.tint" to CardTint,
        "card.stroke" to CardStroke,
        "card.solid" to CardSolid,
        "text.primary" to TextPrimary,
        "text.secondary" to TextSecondary,
        "text.tertiary" to TextTertiary,
        "text.accent" to TextAccent,
        "button.gradient_start" to ButtonGradientStart,
        "button.gradient_end" to ButtonGradientEnd,
        "button.label" to ButtonLabel,
        "button.glow" to ButtonGlow,
        "button.disabled" to ButtonDisabled,
        "status.success" to StatusSuccess,
        "status.warning" to StatusWarning,
        "status.danger" to StatusDanger,
        "status.info" to StatusInfo,
        "tile.glyph" to TileGlyph,
        "tile.calls" to TileCalls,
        "tile.messages" to TileMessages,
        "tile.contacts" to TileContacts,
        "tile.sim" to TileSim,
        "tile.privacy" to TilePrivacy,
        "tile.help" to TileHelp,
        "tile.alerts" to TileAlerts,
        "tile.settings" to TileSettings,
        "banner.sample_background" to BannerSampleBackground,
        "banner.sample_text" to BannerSampleText,
        "banner.call_background" to BannerCallBackground,
        "banner.call_text" to BannerCallText,
        "qr.plate" to QrPlate,
        "qr.module" to QrModule,
    )

    /** `tokens.json` "android_material3_dark": the Material 3 roles the shell's components read. */
    val materialDark: Map<String, Color> = linkedMapOf(
        "primary" to Color(0xFFA99BFF),
        "on_primary" to Color(0xFF1A1240),
        "primary_container" to Color(0xFF3B2F8F),
        "on_primary_container" to Color(0xFFECE8FF),
        "secondary" to Color(0xFFAEB3D1),
        "secondary_container" to Color(0xFF2E3358),
        "on_secondary_container" to Color(0xFFF4F5FB),
        "background" to Color(0xFF0B1026),
        "on_background" to Color(0xFFF4F5FB),
        "surface" to Color(0xFF151338),
        "surface_container" to Color(0xFF1C2135),
        "surface_container_high" to Color(0xFF252446),
        "on_surface" to Color(0xFFF4F5FB),
        "on_surface_variant" to Color(0xFFAEB3D1),
        "outline" to Color(0xFF4A4F7A),
        "outline_variant" to Color(0xFF2A2F55),
        "error" to Color(0xFFFF7A7A),
        "on_error" to Color(0xFF2A0007),
    )

    /**
     * The D21 preview's scheme: always dark, no dynamic colour. Since D37 ShellTheme draws with the phone's own dynamic
     * scheme, light or dark, instead; this one stays as the tested mirror of tokens.json's Material dark roles.
     */
    val scheme: ColorScheme = darkColorScheme(
        primary = materialDark.getValue("primary"),
        onPrimary = materialDark.getValue("on_primary"),
        primaryContainer = materialDark.getValue("primary_container"),
        onPrimaryContainer = materialDark.getValue("on_primary_container"),
        secondary = materialDark.getValue("secondary"),
        secondaryContainer = materialDark.getValue("secondary_container"),
        onSecondaryContainer = materialDark.getValue("on_secondary_container"),
        background = materialDark.getValue("background"),
        onBackground = materialDark.getValue("on_background"),
        surface = materialDark.getValue("surface"),
        surfaceContainer = materialDark.getValue("surface_container"),
        surfaceContainerHigh = materialDark.getValue("surface_container_high"),
        onSurface = materialDark.getValue("on_surface"),
        onSurfaceVariant = materialDark.getValue("on_surface_variant"),
        outline = materialDark.getValue("outline"),
        outlineVariant = materialDark.getValue("outline_variant"),
        error = materialDark.getValue("error"),
        onError = materialDark.getValue("on_error"),
    )

    /**
     * The tonal fill of SecondaryButton and SetupStepChip: the opaque Material 3 secondary_container, so the contrast of
     * what sits on it does not depend on the gradient stop or the card behind it (a translucent white would fall below
     * 4.5:1 for the danger label over the lower stops). ShellColorsTest checks each colour drawn on it.
     */
    val TonalFill: Color = materialDark.getValue("secondary_container")

    /** A SecondaryButton's label. */
    val TonalLabel: Color = materialDark.getValue("on_secondary_container")

    /** A destructive SecondaryButton's label (Forget this iPhone): the danger colour, which is the scheme's error. */
    val TonalDestructiveLabel: Color = materialDark.getValue("error")
}

/**
 * The numbers of `tokens.json` (dp for sizes, fractions for opacities and stops). The Android shell uses the
 * `touch_min_android` floor; the iOS-only numbers are mirrored too, so ShellColorsTest can require the whole group.
 */
object ShellDimens {
    val tokens: Map<String, Float> = linkedMapOf(
        "background.middle_stop" to 0.55f,
        "background.glow_opacity" to 0.18f,
        "card.tint_opacity" to 0.07f,
        "card.stroke_opacity" to 0.10f,
        "card.stroke_opacity_increased_contrast" to 0.20f,
        "card.stroke_width" to 1f,
        "button.glow_opacity" to 0.45f,
        "button.glow_radius" to 20f,
        "button.glow_y" to 8f,
        "button.disabled_label_opacity" to 0.60f,
        "button.min_height" to 52f,
        "spacing.grid" to 4f,
        "spacing.card_gap" to 12f,
        "spacing.card_padding" to 16f,
        "spacing.screen_margin" to 20f,
        "spacing.section_gap" to 24f,
        "size.row_min" to 56f,
        "size.touch_min_ios" to 44f,
        "size.touch_min_android" to 48f,
        "size.keypad_key" to 76f,
        "size.keypad_button" to 64f,
        "size.icon_tile" to 32f,
        "size.qr_min_android" to 280f,
        "radius.card" to 24f,
        "radius.inner" to 16f,
        "radius.icon_tile" to 9f,
        "radius.qr_plate" to 20f,
        "qr.plate_padding" to 16f,
        "qr.quiet_zone_modules" to 4f,
    )

    fun of(name: String): Float = tokens.getValue(name)
}
