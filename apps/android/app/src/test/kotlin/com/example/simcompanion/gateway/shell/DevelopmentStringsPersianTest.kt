package com.example.simcompanion.gateway.shell

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory

/**
 * The development screens' strings keep their Persian copy (review R1-DEV-3). app/lint.xml turns MissingTranslation off
 * for values/strings.xml, because the shell's other locales (ar, tr; owner decision D34) do not translate the
 * development strings; that also stopped lintDevelopmentDebug from failing when a development string had no Persian
 * copy. This test keeps that one check: every translatable string, plural and array of values/strings.xml is in
 * values-fa/strings.xml, with the same plural quantities, and Persian has nothing English lacks. JVM only; it reads
 * the files from the module's source tree (both stay byte-identical, scripts/check-dev-ui-contract.py).
 */
class DevelopmentStringsPersianTest {
    private data class Entry(val kind: String, val quantities: Set<String> = emptySet())

    private fun entries(folder: String, translatableOnly: Boolean): Map<String, Entry> {
        val file = File("src/main/res/$folder/strings.xml")
        assertTrue("$file exists", file.isFile)
        val root = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(file).documentElement
        val out = linkedMapOf<String, Entry>()
        val children = root.childNodes
        for (i in 0 until children.length) {
            val e = children.item(i) as? Element ?: continue
            if (translatableOnly && e.getAttribute("translatable") == "false") continue
            val quantities = if (e.tagName == "plurals") {
                (0 until e.childNodes.length).mapNotNull { (e.childNodes.item(it) as? Element)?.getAttribute("quantity") }
                    .toSet()
            } else {
                emptySet()
            }
            val previous = out.put(e.getAttribute("name"), Entry(e.tagName, quantities))
            assertEquals("${e.getAttribute("name")} once in $folder", null, previous)
        }
        return out
    }

    @Test
    fun everyDevelopmentStringHasItsPersianCopy() {
        val english = entries("values", translatableOnly = true)
        val persian = entries("values-fa", translatableOnly = false)
        assertTrue("the development table is not empty", english.size > 50)
        assertEquals("missing in values-fa/strings.xml", emptySet<String>(), english.keys - persian.keys)
        assertEquals("only in values-fa/strings.xml", emptySet<String>(), persian.keys - english.keys)
        for ((name, entry) in english) {
            assertEquals("$name: the same kind", entry.kind, persian.getValue(name).kind)
        }
        // Persian plural rules have one and other (CLDR), as English.
        for ((name, entry) in english.filterValues { it.kind == "plurals" }) {
            assertEquals("$name: the same quantities", entry.quantities, persian.getValue(name).quantities)
        }
    }
}
