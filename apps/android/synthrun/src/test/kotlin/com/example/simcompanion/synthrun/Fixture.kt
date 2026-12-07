package com.example.simcompanion.synthrun

import java.io.File

/** One row of the shared fixture `tests/fixtures/battery-history/lines.tsv`. */
data class FixtureRow(val side: String, val keep: Boolean, val line: String, val expected: String?, val lineNo: Int)

object Fixture {
    val file: File = File(System.getProperty("simcompanion.fixturesRoot") ?: "../../tests/fixtures", "battery-history/lines.tsv")

    fun rows(side: String): List<FixtureRow> = file.readLines(Charsets.UTF_8).mapIndexedNotNull { n, raw ->
        if (raw.startsWith("#") || raw.isBlank()) return@mapIndexedNotNull null
        val cols = raw.split('\t')
        require(cols.size == 4) { "fixture line ${n + 1}: ${cols.size} columns" }
        require(cols[1] == "keep" || cols[1] == "drop") { "fixture line ${n + 1}: ${cols[1]}" }
        FixtureRow(cols[0], cols[1] == "keep", cols[2], cols[3].takeIf { it != "-" }, n + 1)
    }.filter { it.side == side }
}
