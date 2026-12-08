package com.example.simcompanion.gateway.shell

import android.content.res.XmlResourceParser
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.shell.screens.SettingsScreen
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * The app's own language list (owner, 2026-12-08: Persian is «فارسی» alone, with no Iran or Afghanistan): the four
 * languages and their names ([ShellLanguage]), the tags they set, and Settings' Language row, which opens that list
 * instead of Android's per-app page.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w411dp-h4000dp")
class ShellLanguageTest {
    private val app get() = RuntimeEnvironment.getApplication()

    private fun s(id: Int) = app.getString(id)

    @Test
    fun aLocaleBelongsToItsLanguageWhateverItsRegion() {
        for (tag in listOf("fa", "fa-IR", "fa-AF", "fa_IR", "FA")) {
            assertEquals(tag, ShellLanguage.PERSIAN, ShellLanguage.of(tag))
        }
        for (tag in listOf("ar", "ar-EG", "ar-SA")) assertEquals(tag, ShellLanguage.ARABIC, ShellLanguage.of(tag))
        for (tag in listOf("en", "en-US", "en-GB")) assertEquals(tag, ShellLanguage.ENGLISH, ShellLanguage.of(tag))
        for (tag in listOf("tr", "tr-TR")) assertEquals(tag, ShellLanguage.TURKISH, ShellLanguage.of(tag))
        // Not an app language since D34, or nothing at all.
        for (tag in listOf("ur", "zh-Hans", "id", "de", "", "-IR", null)) assertNull("$tag", ShellLanguage.of(tag))
    }

    @Test
    fun eachLanguageIsNamedInItsOwnLanguageWithNoRegion() {
        assertEquals(listOf("English", "العربية", "فارسی", "Türkçe"), ShellLanguage.entries.map { it.endonym })
        for (l in ShellLanguage.entries) {
            assertFalse(l.endonym, "(" in l.endonym || "ایران" in l.endonym || "افغانستان" in l.endonym)
        }
    }

    @Test
    fun theTagsAreTheLocaleConfigsAndFollowingThePhoneIsTheEmptyList() {
        assertEquals(listOf("en", "ar-EG", "fa", "tr"), ShellLanguage.entries.map { it.tag })
        assertEquals(ShellLanguage.entries.map { it.tag }, localeConfig())
        assertTrue(ShellLanguage.localesFor(null).isEmpty)
        for (l in ShellLanguage.entries) assertEquals(l.tag, ShellLanguage.localesFor(l).toLanguageTags())
    }

    /** The languages res/xml/locales_config.xml lists, in its order. */
    private fun localeConfig(): List<String> {
        val tags = mutableListOf<String>()
        val xml: XmlResourceParser = app.resources.getXml(R.xml.locales_config)
        while (xml.next() != XmlResourceParser.END_DOCUMENT) {
            if (xml.eventType == XmlResourceParser.START_TAG && xml.name == "locale") {
                tags += xml.getAttributeValue("http://schemas.android.com/apk/res/android", "name")
            }
        }
        return tags
    }

    private class Chosen {
        val calls = mutableListOf<ShellLanguage?>()
    }

    private fun settings(choice: ShellLanguage?, chosen: Chosen): ShellRender {
        val facts = ShellFacts(language = choice?.endonym, languageChoice = choice)
        val actions = ShellActions(chooseLanguage = { chosen.calls += it })
        return ShellRender { SettingsScreen(facts, actions, onBack = {}, onLicences = {}, onDiagnostics = {}) }
    }

    private fun openList(r: ShellRender) =
        r.tap(r.clickables().single { s(R.string.shell_settings_language) in it.texts() }).let { r.dialog() }

    @Test
    fun theLanguageRowNamesTheAppsLanguageAndOpensTheAppsOwnList() {
        val chosen = Chosen()
        val r = settings(ShellLanguage.PERSIAN, chosen)
        val row = r.clickables().single { s(R.string.shell_settings_language) in it.texts() }
        assertTrue(row.texts().toString(), "فارسی" in row.texts())
        val dialog = openList(r)
        assertNotNull("the language list is a dialog", dialog)
        val radios = dialog!!.semanticsNodes().filter { it.config.getOrNull(SemanticsProperties.Role) == Role.RadioButton }
        assertEquals(
            listOf(s(R.string.shell_settings_language_system), "English", "العربية", "فارسی", "Türkçe"),
            radios.map { it.texts().single() },
        )
        val selected = radios.filter { it.config.getOrNull(SemanticsProperties.Selected) == true }
        assertEquals(listOf("فارسی"), selected.map { it.texts().single() })
        assertTrue(chosen.calls.isEmpty())
    }

    @Test
    fun choosingALanguageSetsItAndTheCurrentOneOnlyCloses() {
        for ((pick, expected) in listOf("العربية" to listOf(ShellLanguage.ARABIC), "فارسی" to emptyList<ShellLanguage?>())) {
            val chosen = Chosen()
            val r = settings(ShellLanguage.PERSIAN, chosen)
            val dialog = openList(r)!!
            r.tap(dialog, dialog.semanticsNodes().single { pick in it.texts() && SemanticsProperties.Role in it.config })
            assertEquals(pick, expected, chosen.calls)
            assertNull(pick, r.dialog())
        }
        val chosen = Chosen()
        val r = settings(ShellLanguage.TURKISH, chosen)
        val dialog = openList(r)!!
        val phone = s(R.string.shell_settings_language_system)
        r.tap(dialog, dialog.semanticsNodes().single { phone in it.texts() && SemanticsProperties.Role in it.config })
        assertEquals(listOf<ShellLanguage?>(null), chosen.calls)
    }

    @Test
    fun cancelChangesNothing() {
        val chosen = Chosen()
        val r = settings(null, chosen)
        val dialog = openList(r)!!
        val cancel = s(R.string.shell_cancel)
        r.tap(dialog, dialog.semanticsNodes().single { cancel in it.texts() && SemanticsProperties.Role in it.config })
        assertTrue(chosen.calls.isEmpty())
        assertNull(r.dialog())
    }
}
