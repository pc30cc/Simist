package com.example.simcompanion.gateway.shell

import android.content.Context
import android.content.res.Configuration
import android.icu.text.PluralRules
import android.os.LocaleList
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
 * layout direction (right to left for Arabic, Persian and Urdu). The expected text is read from the XML files
 * themselves, so this checks resolution, not wording; the drafts still need native review (docs/l10n/REVIEW.md).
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
        assertEquals(setOf("shell_setup_step", "shell_sim_slot", "shell_signal_bars", "shell_settings_version"), withArgs.keys)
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

    @Test fun rightToLeftFollowsTheLanguageForEveryTag() {
        val rtl = setOf("-ar", "-fa", "-ur")
        for ((folder, tags) in locales) for (tag in tags) {
            val expected = if (folder in rtl) View.LAYOUT_DIRECTION_RTL else View.LAYOUT_DIRECTION_LTR
            assertEquals(tag, expected, localized(tag).resources.configuration.layoutDirection)
        }
    }
}
