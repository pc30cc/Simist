package com.example.simcompanion.synthrun

import com.example.simcompanion.protocol.LinkEvent
import com.example.simcompanion.protocol.LinkPhase
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import kotlin.random.Random

/**
 * The gateway history's whitelist (BAT-1 design section 4.2) against the shared fixture, which the Swift tap and the
 * report's schema check read too (section 4.1: the three lists cannot drift apart).
 */
class GatewayLineTapTest {
    private val rows = Fixture.rows("gw")

    @Test
    fun everyFixtureRowGivesItsRecordOrIsDropped() {
        assertTrue(rows.size > 50, "the fixture's gateway rows were read: ${rows.size}")
        for (r in rows) {
            val got = GatewayLineTap.parse(r.line)?.json()
            assertEquals(r.expected, got, "fixture line ${r.lineNo}: ${r.line}")
        }
    }

    @Test
    fun neitherTheCheckCodeNorCommandLinesEverEnterTheHistory() {
        val lines = listOf(
            "LK1 pairing confirmation code 123456",
            "LK1 pairing confirmation code 000000 (compare it with the iPhone)",
            "CMD sms_send op=7 accepted",
            "LK1 CMD dial op=8",
            "LK1 envelope SYNTHETIC_EVENT seq=12",
            "error: Bluetooth permissions not granted",
            "LK1 HIST 0/42 {\"v\":1}",
            "LK1 PONG n=3 rtt=41.2 ms median=40.0 ms session=1",
        )
        for (l in lines) assertNull(GatewayLineTap.parse(l), l)
    }

    @Test
    fun bothLateTimerFormsAreKept() {
        // main: "<STATE> timer ran N ms late: …"; F12: "<STATE> limit fired N ms late" and "reconnect attempt n: … fired".
        assertEquals(
            """{"k":"link","ev":"timer_late","what":"CONNECTING","late_ms":31000}""",
            GatewayLineTap.parse("LK1 CONNECTING timer ran 31000 ms late: this side was paused, waiting another 10000 ms")?.json(),
        )
        assertEquals(
            """{"k":"link","ev":"limit_late","what":"CONNECTING","late_ms":2400}""",
            GatewayLineTap.parse("LK1 CONNECTING limit fired 2400 ms late")?.json(),
        )
        assertEquals(
            """{"k":"link","ev":"limit_late","what":"gatt_setup","n":2,"late_ms":900}""",
            GatewayLineTap.parse("LK1 reconnect attempt 2: GATT setup limit fired 900 ms late")?.json(),
        )
        assertEquals(
            """{"k":"link","ev":"limit_late","what":"backoff","n":3,"late_ms":700}""",
            GatewayLineTap.parse("LK1 reconnect attempt 3: back-off timer fired 700 ms late")?.json(),
        )
    }

    /**
     * Random text after every kept line, and in place of each line's free-text tail: the record either drops the line or
     * holds none of that text (only numbers, booleans and words from the vocabularies).
     */
    @Test
    fun noFreeTextEverReachesARecord() {
        val rnd = Random(20261207)
        val alphabet = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 :()=-_./,;"
        repeat(1000) { n ->
            val r = rows.filter { it.keep }[n % rows.count { it.keep }]
            val noise = "Zq" + (1..rnd.nextInt(4, 24)).map { alphabet[rnd.nextInt(alphabet.length)] }.joinToString("") + "Xj"
            for (line in listOf(r.line + noise, r.line + " " + noise, r.line + ": " + noise)) {
                val rec = GatewayLineTap.parse(line) ?: continue
                val json = rec.json()
                assertFalse(json.contains("Zq") || json.contains("Xj"), "free text in $json from: $line")
                rec.fields.forEach { (_, v) -> if (v is String) assertTrue(JsonLine.WORD.matches(v)) }
            }
        }
    }

    @Test
    fun transitionsKeepOnlyEnumWords() {
        val ok = GatewayLineTap.parse("LK1 READY -> RECONNECTING on LinkLost")
        assertEquals("""{"k":"link","ev":"transition","from":"READY","to":"RECONNECTING","on":"LinkLost"}""", ok?.json())
        // An event outside the vocabulary, a payload on an event that has none, a Failed without its phase: dropped.
        assertNull(GatewayLineTap.parse("LK1 READY -> RECONNECTING on SomethingNew"))
        assertNull(GatewayLineTap.parse("LK1 READY -> RECONNECTING on LinkLost(phase=CONNECT)"))
        assertNull(GatewayLineTap.parse("LK1 READY -> RECONNECTING on Failed"))
        assertNull(GatewayLineTap.parse("LK1 READY -> RECONNECTING on Failed(phase=ELSEWHERE)"))
        assertNull(GatewayLineTap.parse("LK1 READY -> ELSEWHERE on LinkLost"))
    }

    /** Every event the driver can print has its word (a new LinkEvent fails to compile here until it gets one). */
    @Test
    fun everyLinkEventHasAWord() {
        fun word(e: LinkEvent): String = when (e) {
            LinkEvent.StartDiscovery -> "StartDiscovery"
            LinkEvent.Stop -> "Stop"
            LinkEvent.Revoked -> "Revoked"
            LinkEvent.PeerFound -> "PeerFound"
            LinkEvent.Connected -> "Connected"
            LinkEvent.Authenticated -> "Authenticated"
            LinkEvent.Negotiated -> "Negotiated"
            LinkEvent.QualityDropped -> "QualityDropped"
            LinkEvent.QualityRecovered -> "QualityRecovered"
            LinkEvent.LinkLost -> "LinkLost"
            LinkEvent.ReconnectSucceeded -> "ReconnectSucceeded"
            LinkEvent.ReconnectExhausted -> "ReconnectExhausted"
            LinkEvent.Timeout -> "Timeout"
            is LinkEvent.Failed -> "Failed"
        }
        val events = listOf(
            LinkEvent.StartDiscovery, LinkEvent.Stop, LinkEvent.Revoked, LinkEvent.PeerFound, LinkEvent.Connected,
            LinkEvent.Authenticated, LinkEvent.Negotiated, LinkEvent.QualityDropped, LinkEvent.QualityRecovered,
            LinkEvent.LinkLost, LinkEvent.ReconnectSucceeded, LinkEvent.ReconnectExhausted, LinkEvent.Timeout,
        ) + LinkPhase.entries.map { LinkEvent.Failed(it) }
        for (e in events) {
            assertTrue(word(e) in GatewayLineTap.EVENTS, word(e))
            // The line exactly as the driver logs it (LinkDriver: "$from -> ${out.to} on $event").
            val rec = GatewayLineTap.parse("LK1 READY -> RECONNECTING on $e")
            assertNotNull(rec, "LK1 READY -> RECONNECTING on $e")
            assertEquals(word(e), rec!!.fields.first { it.first == "on" }.second)
        }
        assertEquals(GatewayLineTap.EVENTS.size, events.size - LinkPhase.entries.size + 1)
    }

    @Test
    fun aRefusalsTextIsNeverKeptOnlyItsWord() {
        val rec = GatewayLineTap.parse("SYNTH refused: Zq some text Xj")
        assertEquals("""{"k":"send","res":"refused","why":"other"}""", rec?.json())
    }
}
