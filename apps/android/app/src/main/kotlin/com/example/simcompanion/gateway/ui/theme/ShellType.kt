package com.example.simcompanion.gateway.ui.theme

import androidx.compose.material3.Typography
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import com.example.simcompanion.gateway.R

/**
 * The shell's type scale (D37): Material 3's own scale (Typography()), with the system font (Roboto, or the phone
 * maker's font, and Noto for Arabic) in English, Arabic and Turkish. Persian is drawn in Vazirmatn, bundled in
 * res/font (owner, 2026-12-08: a good Persian font, the same on both apps; version 33.0.3, SIL Open Font License 1.1,
 * its notice in THIRD_PARTY_NOTICES): [fontFor]. Only the font family changes; sizes, weights and letter spacing stay
 * Material's. Every size is in sp, so the phone's font scale applies (usable up to 200%). Arabic and Persian get
 * [TALL_LINE_FACTOR] times the line height on every style: Naskh needs the room, and Vazirmatn's own line (1.56 em)
 * stays inside it for the text styles (D17-UI-PLAN.md section 5; Urdu, which also had it, left the app with owner
 * decision D34). No style upper-cases text (Turkish İ/ı) and none fixes a height; callers never set maxLines on titles.
 */
object ShellType {
    /** The languages whose scripts get the taller lines. */
    private val TALL_SCRIPTS = setOf("ar", "fa")

    /** How much taller their lines are. */
    const val TALL_LINE_FACTOR = 1.25f

    fun needsTallLines(language: String): Boolean = language in TALL_SCRIPTS

    /** Vazirmatn in the four weights the shell uses (Material's 400 and 500, and 600 and 700 for emphasis). */
    val vazirmatn: FontFamily = FontFamily(
        Font(R.font.vazirmatn_regular, FontWeight.Normal),
        Font(R.font.vazirmatn_medium, FontWeight.Medium),
        Font(R.font.vazirmatn_semibold, FontWeight.SemiBold),
        Font(R.font.vazirmatn_bold, FontWeight.Bold),
    )

    /** The bundled font for [language], or null for the system font: Vazirmatn for Persian only. */
    fun fontFor(language: String): FontFamily? = if (language == "fa") vazirmatn else null

    /** The whole scale for a language: [typography] with its line height and its font. */
    fun forLanguage(language: String): Typography = typography(needsTallLines(language), fontFor(language))

    fun typography(tallLines: Boolean, fontFamily: FontFamily? = null): Typography {
        val t = Typography()
        if (!tallLines && fontFamily == null) return t
        val family = fontFamily
        fun TextStyle.tall() = copy(lineHeight = lineHeight * TALL_LINE_FACTOR)
        fun TextStyle.taller() =
            (if (tallLines) tall() else this).let { if (family == null) it else it.copy(fontFamily = family) }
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
