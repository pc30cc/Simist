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

    /** The records an app writes directly (`records.tsv`): `written` by the recorders, `series` by the timed series. */
    data class RecordRow(val side: String, val status: String, val json: String)

    fun records(side: String): List<RecordRow> =
        File(file.parentFile, "records.tsv").readLines(Charsets.UTF_8).filter { !it.startsWith("#") && it.isNotBlank() }
            .map { raw ->
                val cols = raw.split('\t')
                require(cols.size == 3) { "records.tsv: ${cols.size} columns" }
                RecordRow(cols[0], cols[1], cols[2])
            }.filter { it.side == side }

    /** A record's kind and its keys in order, without "v", "i" and the clocks (the fixture form). */
    fun form(json: String): Pair<String, List<String>> {
        val kind = Regex("\"k\":\"([a-z_]+)\"").find(json)!!.groupValues[1]
        val keys = Regex("\"([a-z_]+)\":").findAll(json).map { it.groupValues[1] }
            .filter { it !in setOf("v", "i", "t", "up", "w") }.toList()
        return kind to keys
    }
}
