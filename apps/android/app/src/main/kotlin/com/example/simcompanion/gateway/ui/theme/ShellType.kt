package com.example.simcompanion.gateway.ui.theme

import androidx.compose.material3.Typography
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.sp

/**
 * The shell's Material 3 type scale (D17-UI-PLAN.md section 5): system fonts only (Roboto, and Noto for Arabic, Persian,
 * Urdu Nastaliq and CJK), nothing bundled. Every size is in sp, so the phone's font scale applies (usable up to 200%).
 * Arabic, Persian and Urdu get 1.25 times the line height: Naskh and Nastaliq need the room. No style upper-cases text
 * (Turkish İ/ı) and none fixes a height; callers never set maxLines on titles.
 */
object ShellType {
    /** The languages whose scripts get the taller lines. */
    private val TALL_SCRIPTS = setOf("ar", "fa", "ur")

    fun needsTallLines(language: String): Boolean = language in TALL_SCRIPTS

    fun typography(tallLines: Boolean): Typography {
        val f = if (tallLines) 1.25f else 1f
        fun style(size: Int, line: Int, weight: FontWeight) =
            TextStyle(fontSize = size.sp, lineHeight = scaled(line, f), fontWeight = weight)
        return Typography(
            headlineMedium = style(28, 36, FontWeight.Bold),
            titleLarge = style(22, 28, FontWeight.SemiBold),
            titleMedium = style(16, 24, FontWeight.SemiBold),
            bodyLarge = style(16, 24, FontWeight.Normal),
            bodyMedium = style(14, 20, FontWeight.Normal),
            bodySmall = style(12, 16, FontWeight.Normal),
            labelLarge = style(14, 20, FontWeight.Medium),
            labelMedium = style(12, 16, FontWeight.SemiBold),
        )
    }

    private fun scaled(line: Int, f: Float): TextUnit = (line * f).sp
}
