package com.example.simcompanion.gateway.shell

import android.content.Context
import android.content.pm.ApplicationInfo
import android.content.res.Configuration
import android.icu.text.Bidi
import android.icu.text.PluralRules
import android.os.LocaleList
import android.text.TextDirectionHeuristics
import android.view.View
import com.example.simcompanion.gateway.R
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.w3c.dom.Element
import java.io.File
import java.util.Locale
import javax.xml.parsers.DocumentBuilderFactory

/**
 * The gateway shell's strings (D17 preview, D21) as Android resolves them: every `shell_` id in all seven locales,
 * including the language tags Android maps to another folder (Indonesian `id` reads values-in; Simplified Chinese for
 * China and Singapore reads b+zh+Hans), the plural quantities each language needs, the format arguments, and the
 * direction: the layout (right to left for Arabic, Persian and Urdu, which needs the app's android:supportsRtl) and the
 * text itself. Android lays a text out in the direction of its first strong character (Compose's default text
 * direction in a right-to-left layout and TextView's FIRSTSTRONG_RTL), so every Arabic, Persian and Urdu value must
 * start right to left, and code-like Latin inside such a sentence (the version name, "SIM 2") must keep its order
 * (STYLE.md sections 1 and 3; scripts/check-l10n.py [direction]). The expected text is read from the XML files
 * themselves, so this checks resolution and direction, not wording; the drafts still need native review
 * (docs/l10n/REVIEW.md).
 */
@RunWith(RobolectricTestRunner::class)
class ShellStringsTest {
    private class Strings(
        val strings: Map<String, String>,
        val plurals: Map<String, Map<String, String>>,
        val untranslatable: Set<String>,
    )

    /** values folder suffix → language tags that must resolve to it. */
    private val locales = linkedMapOf(
        "" to listOf("en", "en-US", "en-GB"),
        "-ar" to listOf("ar", "ar-EG"),
        "-b+zh+Hans" to listOf("zh-Hans", "zh-CN", "zh-SG", "zh-Hans-CN"),
        "-in" to listOf("id", "id-ID", "in"),
        "-fa" to listOf("fa", "fa-IR"),
        "-tr" to listOf("tr", "tr-TR"),
        "-ur" to listOf("ur", "ur-PK"),
    )

    private val parsed = HashMap<String, Strings>()

    /** The unit tests run in the module directory (apps/android/app). */
    private fun parse(folder: String): Strings = parsed.getOrPut(folder) {
        val file = File("src/main/res/values$folder/strings_shell.xml")
        assertTrue("$file exists", file.isFile)
        val doc = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(file)
        val strings = LinkedHashMap<String, String>()
        val untranslatable = HashSet<String>()
        val s = doc.getElementsByTagName("string")
        for (k in 0 until s.length) {
            val e = s.item(k) as Element
            val name = e.getAttribute("name")
            assertFalse("$folder: duplicate $name", name in strings)
            strings[name] = unescape(e.textContent)
            if (e.getAttribute("translatable") == "false") untranslatable += name
        }
        val plurals = LinkedHashMap<String, Map<String, String>>()
        val p = doc.getElementsByTagName("plurals")
        for (k in 0 until p.length) {
            val e = p.item(k) as Element
            val items = e.getElementsByTagName("item")
            plurals[e.getAttribute("name")] = (0 until items.length).associate { j ->
                val item = items.item(j) as Element
                item.getAttribute("quantity") to unescape(item.textContent)
            }
        }
        Strings(strings, plurals, untranslatable)
    }

    /** Android's string resource rules for the escapes these files use: \' \" \\ \n \t \@ \?, quotes, spaces. */
    private fun unescape(raw: String): String {
        val out = StringBuilder()
        var quoted = false
        var i = 0
        while (i < raw.length) {
            val c = raw[i]
            when {
                c == '\\' && i + 1 < raw.length -> {
                    i++
                    out.append(when (val n = raw[i]) { 'n' -> '\n'; 't' -> '\t'; else -> n })
                }
                c == '"' -> quoted = !quoted
                c.isWhitespace() && !quoted -> if (out.isEmpty() || out.last() != ' ') out.append(' ')
                else -> out.append(c)
            }
            i++
        }
        return out.toString().trim()
    }

    private val app get() = RuntimeEnvironment.getApplication()

    private fun localized(tag: String): Context {
        val conf = Configuration(app.resources.configuration)
        conf.setLocales(LocaleList(Locale.forLanguageTag(tag)))
        return app.createConfigurationContext(conf)
    }

    private fun stringId(name: String) = R.string::class.java.getField(name).getInt(null)
    private fun pluralsId(name: String) = R.plurals::class.java.getField(name).getInt(null)

    private val placeholder = Regex("""%(\d+)\$([sd])""")
    private fun placeholders(s: String) = placeholder.findAll(s).map { it.value }.toSortedSet()

    @Test fun everyShellIdIsInTheEnglishFileAndNowhereElse() {
        val en = parse("")
        val ids = R.string::class.java.fields.map { it.name }.filter { it.startsWith("shell_") }.toSet()
        assertEquals(ids, en.strings.keys)
        val pluralIds = R.plurals::class.java.fields.map { it.name }.filter { it.startsWith("shell_") }.toSet()
        assertEquals(pluralIds, en.plurals.keys)
        assertTrue("the shell has its own strings", ids.size > 100)
    }

    @Test fun everyLocaleHasEveryTranslatableString() {
        val en = parse("")
        for (folder in locales.keys.drop(1)) {
            val t = parse(folder)
            assertEquals(folder, en.strings.keys - en.untranslatable, t.strings.keys)
            assertEquals(folder, en.plurals.keys, t.plurals.keys)
            assertTrue("$folder: nothing marked untranslatable outside English", t.untranslatable.isEmpty())
            val differs = t.strings.count { (k, v) -> v != en.strings[k] }
            assertTrue("$folder is a translation ($differs strings differ)", differs > t.strings.size * 3 / 4)
        }
    }

    @Test fun everyShellStringResolvesInAllSevenLocales() {
        val en = parse("")
        for ((folder, tags) in locales) {
            val t = parse(folder)
            for (tag in tags) {
                val ctx = localized(tag)
                for (name in en.strings.keys) {
                    val expected = t.strings[name] ?: en.strings.getValue(name)
                    assertEquals("$tag $name", expected, ctx.resources.getText(stringId(name)).toString())
                }
            }
        }
    }

    @Test fun pluralsUseEachLanguagesCategories() {
        val samples = listOf(0, 1, 2, 3, 5, 10, 11, 21, 99, 100, 101, 102, 1000)
        for ((folder, tags) in locales) {
            val t = parse(folder)
            for (tag in tags) {
                val ctx = localized(tag)
                val locale = ctx.resources.configuration.locales[0]
                val rules = PluralRules.forLocale(locale)
                for ((name, items) in t.plurals) {
                    assertEquals("$tag $name has exactly the language's categories", rules.keywords, items.keys)
                    for (n in samples) {
                        val category = rules.select(n.toDouble())
                        val expected = String.format(locale, items.getValue(category), n)
                        val actual = ctx.resources.getQuantityString(pluralsId(name), n, n)
                        assertEquals("$tag $name $n ($category)", expected, actual)
                        assertTrue("$tag $name $n", actual.contains(String.format(locale, "%d", n)))
                    }
                }
            }
        }
    }

    @Test fun arabicHasSixPluralFormsChineseAndIndonesianOne() {
        val ar = localized("ar")
        val arItems = parse("-ar").plurals.getValue("shell_sim_count")
        val arLocale = ar.resources.configuration.locales[0]
        for ((n, category) in listOf(0 to "zero", 1 to "one", 2 to "two", 3 to "few", 11 to "many", 100 to "other")) {
            assertEquals("ar $n", String.format(arLocale, arItems.getValue(category), n),
                ar.resources.getQuantityString(R.plurals.shell_sim_count, n, n))
        }
        assertEquals(setOf("other"), parse("-b+zh+Hans").plurals.getValue("shell_sim_count").keys)
        assertEquals(setOf("other"), parse("-in").plurals.getValue("shell_sim_count").keys)
        for (folder in listOf("", "-fa", "-tr", "-ur")) {
            assertEquals(folder, setOf("one", "other"), parse(folder).plurals.getValue("shell_sim_count").keys)
        }
    }

    @Test fun formatArgumentsMatchAndFormatInEveryLocale() {
        val en = parse("")
        val withArgs = en.strings.filterValues { placeholder.containsMatchIn(it) }
        assertEquals(
            setOf("shell_setup_step", "shell_sim_slot", "shell_signal_bars", "shell_status_join", "shell_settings_version"),
            withArgs.keys,
        )
        for ((folder, tags) in locales) {
            val t = parse(folder)
            for ((name, source) in en.strings) {
                assertEquals("$folder $name", placeholders(source), placeholders(t.strings[name] ?: source))
            }
            for ((name, items) in t.plurals) for ((q, text) in items) {
                assertEquals("$folder $name $q", setOf("%1\$d"), placeholders(text))
            }
            for (tag in tags) {
                val ctx = localized(tag)
                val locale = ctx.resources.configuration.locales[0]
                for ((name, source) in withArgs) {
                    val args: Array<Any> = placeholder.findAll(source).sortedBy { it.groupValues[1].toInt() }
                        .map { if (it.groupValues[2] == "d") (it.groupValues[1].toInt() + 2) as Any else "0.9.$name" }
                        .toList().toTypedArray()
                    val out = ctx.getString(stringId(name), *args)
                    assertFalse("$tag $name: $out", out.contains('%'))
                    for (a in args) {
                        val shown = if (a is Int) String.format(locale, "%d", a) else a.toString()
                        assertTrue("$tag $name shows $shown: $out", out.contains(shown))
                    }
                }
            }
        }
    }

    private fun assertDirection(expected: Int, appName: String) {
        val conf = app.resources.configuration
        assertEquals(conf.locales.toLanguageTags(), expected, conf.layoutDirection)
        assertEquals(appName, app.getString(R.string.shell_app_name))
    }

    @Test @Config(qualifiers = "ar") fun arabicIsRightToLeft() {
        assertDirection(View.LAYOUT_DIRECTION_RTL, "SIM Companion")
        assertEquals(parse("-ar").strings["shell_home_title"], app.getString(R.string.shell_home_title))
    }

    @Test @Config(qualifiers = "fa") fun persianIsRightToLeft() {
        assertDirection(View.LAYOUT_DIRECTION_RTL, "SIM Companion")
        assertEquals(parse("-fa").strings["shell_home_title"], app.getString(R.string.shell_home_title))
    }

    @Test @Config(qualifiers = "ur") fun urduIsRightToLeft() {
        assertDirection(View.LAYOUT_DIRECTION_RTL, "SIM Companion")
        assertEquals(parse("-ur").strings["shell_home_title"], app.getString(R.string.shell_home_title))
    }

    @Test @Config(qualifiers = "b+zh+Hans") fun chineseIsLeftToRight() {
        assertDirection(View.LAYOUT_DIRECTION_LTR, "SIM Companion")
        assertEquals(parse("-b+zh+Hans").strings["shell_home_title"], app.getString(R.string.shell_home_title))
    }

    @Test @Config(qualifiers = "in") fun indonesianIsLeftToRight() {
        assertDirection(View.LAYOUT_DIRECTION_LTR, "SIM Companion")
        assertEquals(parse("-in").strings["shell_home_title"], app.getString(R.string.shell_home_title))
    }

    @Test @Config(qualifiers = "tr") fun turkishIsLeftToRight() {
        assertDirection(View.LAYOUT_DIRECTION_LTR, "SIM Companion")
        assertEquals(parse("-tr").strings["shell_home_title"], app.getString(R.string.shell_home_title))
    }

    @Test @Config(qualifiers = "en") fun englishIsLeftToRight() {
        assertDirection(View.LAYOUT_DIRECTION_LTR, "SIM Companion")
        assertEquals(parse("").strings["shell_home_title"], app.getString(R.string.shell_home_title))
    }

    /** A version name as the About row shows it (build.gradle.kts versionName plus the development suffix). */
    private val versionName = "0.0.1-p00-dev"

    /** Sample arguments for a format string: %n$d → n + 1, %n$s → [versionName]. */
    private fun sampleArgs(source: String): Array<Any> = placeholder.findAll(source)
        .sortedBy { it.groupValues[1].toInt() }
        .map { if (it.groupValues[2] == "d") (it.groupValues[1].toInt() + 1) as Any else versionName }
        .toList().toTypedArray()

    /**
     * Every translatable value as [tag] shows it: strings formatted with [sampleArgs], plural items for counts of every
     * category. The app name (translatable="false", the same Latin text in every language) is left out.
     */
    private fun shown(tag: String): List<Pair<String, String>> {
        val en = parse("")
        val ctx = localized(tag)
        val out = ArrayList<Pair<String, String>>()
        for ((name, source) in en.strings) {
            if (name in en.untranslatable) continue
            val args = sampleArgs(source)
            val text = if (args.isEmpty()) ctx.resources.getText(stringId(name)).toString() else ctx.getString(stringId(name), *args)
            out += "$tag $name" to text
        }
        for (name in en.plurals.keys) for (n in listOf(0, 1, 2, 3, 11, 100)) {
            out += "$tag $name $n" to ctx.resources.getQuantityString(pluralsId(name), n, n)
        }
        return out
    }

    private val rtlFolders = listOf("-ar", "-fa", "-ur")

    @Test fun theAppDeclaresRightToLeftSupport() {
        // android:supportsRtl="true" (src/main/AndroidManifest.xml): without it every screen stays left to right, whatever
        // the locale's layout direction says.
        assertTrue("FLAG_SUPPORTS_RTL", (app.applicationInfo.flags and ApplicationInfo.FLAG_SUPPORTS_RTL) != 0)
    }

    @Test fun everyRightToLeftValueIsLaidOutRightToLeft() {
        var checked = 0
        for (folder in rtlFolders) for (tag in locales.getValue(folder)) for ((label, text) in shown(tag)) {
            // What Compose (TextDirection.ContentOrRtl in an RTL layout) and TextView (FIRSTSTRONG_RTL) pick ...
            assertTrue("$label: $text", TextDirectionHeuristics.FIRSTSTRONG_RTL.isRtl(text, 0, text.length))
            // ... and not only because nothing in the text decides: its first strong character is right to left.
            assertTrue("$label: $text", TextDirectionHeuristics.FIRSTSTRONG_LTR.isRtl(text, 0, text.length))
            checked++
        }
        assertTrue("$checked values", checked > 6 * 140)
    }

    @Test fun everyLeftToRightValueIsLaidOutLeftToRight() {
        for (folder in locales.keys - rtlFolders.toSet()) for (tag in locales.getValue(folder)) for ((label, text) in shown(tag)) {
            assertFalse("$label: $text", TextDirectionHeuristics.FIRSTSTRONG_RTL.isRtl(text, 0, text.length))
        }
    }

    /** The text in the order it is drawn, left to right, for a paragraph whose direction comes from its text. */
    private fun drawn(text: String): String {
        val bidi = Bidi()
        bidi.setPara(text, Bidi.LEVEL_DEFAULT_RTL, null)
        return bidi.writeReordered(Bidi.REMOVE_BIDI_CONTROLS.toInt())
    }

    @Test fun codeLikeLatinKeepsItsOrderInRightToLeftSentences() {
        for (folder in rtlFolders) for (tag in locales.getValue(folder)) {
            val ctx = localized(tag)
            val locale = ctx.resources.configuration.locales[0]
            // Without an isolate the version name was drawn as "p00-dev (1)-0.0.1" or similar (review finding U5-R2).
            val version = ctx.getString(R.string.shell_settings_version, versionName, 1)
            assertTrue("$tag: ${drawn(version)}", drawn(version).contains(versionName))
            // "SIM 2" is one left-to-right label where the language writes it in Latin (Persian writes «سیم‌کارت ۲»).
            val slot = ctx.getString(R.string.shell_sim_slot, 2)
            if (slot.contains("SIM")) {
                val label = "SIM " + String.format(locale, "%d", 2)
                assertTrue("$tag: ${drawn(slot)}", drawn(slot).contains(label))
            }
        }
    }

    @Test fun rightToLeftFollowsTheLanguageForEveryTag() {
        val rtl = setOf("-ar", "-fa", "-ur")
        for ((folder, tags) in locales) for (tag in tags) {
            val expected = if (folder in rtl) View.LAYOUT_DIRECTION_RTL else View.LAYOUT_DIRECTION_LTR
            assertEquals(tag, expected, localized(tag).resources.configuration.layoutDirection)
        }
    }
}
