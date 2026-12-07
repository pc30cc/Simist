package com.example.simcompanion.gateway.ui.theme

import androidx.compose.material3.Typography
import androidx.compose.ui.text.TextStyle

/**
 * The shell's type scale (D37): Material 3's own scale, unchanged (Typography()), with the system font (Roboto, or the
 * phone maker's font, and Noto for Arabic and Persian; nothing bundled). Every size is in sp, so the phone's font scale
 * applies (usable up to 200%). Arabic and Persian get [TALL_LINE_FACTOR] times the line height on every style: Naskh
 * needs the room (D17-UI-PLAN.md section 5; Urdu, which also had it, left the app with owner decision D34). No style
 * upper-cases text (Turkish İ/ı) and none fixes a height; callers never set maxLines on titles.
 */
object ShellType {
    /** The languages whose scripts get the taller lines. */
    private val TALL_SCRIPTS = setOf("ar", "fa")

    /** How much taller their lines are. */
    const val TALL_LINE_FACTOR = 1.25f

    fun needsTallLines(language: String): Boolean = language in TALL_SCRIPTS

    fun typography(tallLines: Boolean): Typography {
        val t = Typography()
        if (!tallLines) return t
        fun TextStyle.taller() = copy(lineHeight = lineHeight * TALL_LINE_FACTOR)
        return t.copy(
            displayLarge = t.displayLarge.taller(),
            displayMedium = t.displayMedium.taller(),
            displaySmall = t.displaySmall.taller(),
            headlineLarge = t.headlineLarge.taller(),
            headlineMedium = t.headlineMedium.taller(),
            headlineSmall = t.headlineSmall.taller(),
            titleLarge = t.titleLarge.taller(),
            titleMedium = t.titleMedium.taller(),
            titleSmall = t.titleSmall.taller(),
            bodyLarge = t.bodyLarge.taller(),
            bodyMedium = t.bodyMedium.taller(),
            bodySmall = t.bodySmall.taller(),
            labelLarge = t.labelLarge.taller(),
            labelMedium = t.labelMedium.taller(),
            labelSmall = t.labelSmall.taller(),
            displayLargeEmphasized = t.displayLargeEmphasized.taller(),
            displayMediumEmphasized = t.displayMediumEmphasized.taller(),
            displaySmallEmphasized = t.displaySmallEmphasized.taller(),
            headlineLargeEmphasized = t.headlineLargeEmphasized.taller(),
            headlineMediumEmphasized = t.headlineMediumEmphasized.taller(),
            headlineSmallEmphasized = t.headlineSmallEmphasized.taller(),
            titleLargeEmphasized = t.titleLargeEmphasized.taller(),
            titleMediumEmphasized = t.titleMediumEmphasized.taller(),
            titleSmallEmphasized = t.titleSmallEmphasized.taller(),
            bodyLargeEmphasized = t.bodyLargeEmphasized.taller(),
            bodyMediumEmphasized = t.bodyMediumEmphasized.taller(),
            bodySmallEmphasized = t.bodySmallEmphasized.taller(),
            labelLargeEmphasized = t.labelLargeEmphasized.taller(),
            labelMediumEmphasized = t.labelMediumEmphasized.taller(),
            labelSmallEmphasized = t.labelSmallEmphasized.taller(),
        )
    }
}
