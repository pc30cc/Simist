package com.example.simcompanion.gateway.shell

import android.os.LocaleList

/**
 * The app's own languages (owner decision D34: English, Arabic, Persian and Turkish), each named only in its own
 * language and with no region: Persian is «فارسی», never "Persian (Iran)" or "Persian (Afghanistan)" (owner,
 * 2026-12-08). The shell's Language row opens its own list of these ([LanguageDialog][com.example.simcompanion.gateway.
 * shell.screens.LanguageDialog]) instead of Android's per-app language page, which offers every region Android knows
 * for a language. [tag] is the locale the app is set to; Arabic stays ar-EG, as in res/xml/locales_config.xml. The
 * order is D34's, the same as the iPhone's General page.
 */
enum class ShellLanguage(val tag: String, val endonym: String) {
    ENGLISH("en", "English"),
    ARABIC("ar-EG", "العربية"),
    PERSIAN("fa", "فارسی"),
    TURKISH("tr", "Türkçe"),
    ;

    /** The language alone, without a region ("ar" for ar-EG). */
    val language: String get() = tag.substringBefore('-')

    companion object {
        /**
         * The language a locale tag belongs to, by its language alone: "fa-IR" and "fa-AF" (which Android's own page may
         * have set) are both Persian, "ar-SA" is Arabic. Null for an empty tag and for a language the app does not ship.
         */
        fun of(tag: String?): ShellLanguage? {
            // Locale tags are ASCII: compared ignoring case, with no case change in code (docs/l10n/STYLE.md section 1).
            val language = tag?.replace('_', '-')?.substringBefore('-')?.takeIf { it.isNotEmpty() } ?: return null
            return entries.firstOrNull { it.language.equals(language, ignoreCase = true) }
        }

        /** What LocaleManager.applicationLocales is set to for [choice]: the empty list follows the phone. */
        fun localesFor(choice: ShellLanguage?): LocaleList =
            choice?.let { LocaleList.forLanguageTags(it.tag) } ?: LocaleList.getEmptyLocaleList()
    }
}
