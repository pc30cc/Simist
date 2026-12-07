package com.example.simcompanion.synthrun

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.io.TempDir
import java.io.File

/** The gateway history's records, caps and files (BAT-1 design section 4.1). */
class RunHistoryTest {
    class FakeClock(var t: Long = 813_240_431, var up: Long = 601_412_880, var w: Long = 1_796_546_700_534) : RunClock {
        var reads = 0
        override fun elapsedMs(): Long = t.also { reads++ }
        override fun uptimeMs(): Long = up
        override fun wallMs(): Long = w
    }

    private val link = Rec("link", "ev" to "state", "state" to "READY")
    private fun send(seq: Long) = Rec("send", "seq" to seq, "res" to "queued", "gw_t" to 5L, "session_ms" to 7L)

    @Test
    fun keysComeInAFixedOrderAndValuesAreTyped() {
        val store = MemoryHistoryStore()
        val h = RunHistory(store, FakeClock())
        assertTrue(h.append(send(2001)))
        assertTrue(h.append(Rec("pw", "seq" to 2001L, "deep" to false, "plug" to "none", "pct" to 91)))
        assertEquals(
            """{"v":1,"i":0,"k":"send","t":813240431,"up":601412880,"w":1796546700534,"seq":2001,"res":"queued","gw_t":5,"session_ms":7}""" + "\n",
            store.lines[0],
        )
        assertEquals(
            """{"v":1,"i":1,"k":"pw","t":813240431,"up":601412880,"w":1796546700534,"seq":2001,"deep":false,"plug":"none","pct":91}""" + "\n",
            store.lines[1],
        )
        assertEquals("""{"a":[60,300],"b":null}""", JsonLine.encode(listOf("a" to listOf(60, 300L), "b" to null)))
    }

    @Test
    fun freeTextIsRefusedByTheEncoder() {
        assertThrows(IllegalArgumentException::class.java) { JsonLine.encode(listOf("why" to "no Pong: rssi -70")) }
        assertThrows(IllegalArgumentException::class.java) { JsonLine.encode(listOf("why" to "a\"b")) }
        assertThrows(IllegalArgumentException::class.java) { JsonLine.encode(listOf("x" to 1.5)) }
        assertThrows(IllegalArgumentException::class.java) { JsonLine.encode(listOf("Bad-Key" to 1)) }
        assertThrows(IllegalArgumentException::class.java) { JsonLine.encode(listOf("l" to listOf("a"))) }
    }

    @Test
    fun linkRecordsStopAtTheirCapAndSeriesRecordsGoOn() {
        val store = MemoryHistoryStore()
        val h = RunHistory(store, FakeClock(), Caps(softRecords = 5, hardRecords = 12, hardBytes = 1 shl 20))
        repeat(5) { assertTrue(h.append(link)) }
        assertFalse(h.append(link), "the soft cap stops link records")
        assertFalse(h.append(Rec("power", "ev" to "screen_on")))
        assertTrue(h.append(send(1)), "send records go on")
        assertTrue(h.append(Rec("ack", "seq" to 1L, "res" to "acked", "after_ms" to 85L)))
        assertFalse(h.append(link))
        val caps = store.lines.filter { it.contains("\"k\":\"cap\"") }
        assertEquals(1, caps.size, "one soft cap record")
        assertTrue(caps[0].endsWith(""""level":"soft"}""" + "\n"))
        assertEquals(8, store.lines.size)
        assertEquals(5, store.lines.indexOf(caps[0]), "the cap comes when the first link record is refused")
    }

    @Test
    fun theDefaultCapsAreThoseOfTheDesign() {
        val c = Caps()
        assertEquals(18_000, c.softRecords)
        assertEquals(20_000, c.hardRecords)
        assertEquals(2L * 1024 * 1024, c.hardBytes)
        assertEquals(400, Caps.MAX_RECORD_BYTES)
        assertEquals(setOf("link", "power", "app", "pd"), Caps.SOFT_KINDS)
    }

    @Test
    fun theHardCapEndsWithOneCapRecord() {
        val store = MemoryHistoryStore()
        val h = RunHistory(store, FakeClock(), Caps(softRecords = 100, hardRecords = 6, hardBytes = 1 shl 20))
        repeat(5) { assertTrue(h.append(send(it.toLong()))) }
        assertFalse(h.append(send(9)))
        assertFalse(h.append(send(10)))
        assertFalse(h.append(link))
        assertEquals(6, store.lines.size)
        assertTrue(store.lines.last().contains(""""i":5,"k":"cap""""))
        assertTrue(store.lines.last().contains(""""level":"hard""""))
        assertEquals(1, store.lines.count { it.contains("\"k\":\"cap\"") })
        // The byte cap too: a record that would leave no room for the cap ends the file.
        val small = MemoryHistoryStore()
        val hb = RunHistory(small, FakeClock(), Caps(softRecords = 100, hardRecords = 100, hardBytes = 1000))
        var n = 0
        while (hb.append(send(n.toLong()))) n++
        assertTrue(small.lines.last().contains("\"level\":\"hard\""))
        assertTrue(small.lines.sumOf { it.toByteArray().size } <= 1000)
    }

    @Test
    fun clocksAreTakenWhenTheLineIsLogged() {
        val store = MemoryHistoryStore()
        val clock = FakeClock(t = 1000, up = 900, w = 5000)
        val h = RunHistory(store, clock)
        h.append(link)
        clock.t = 2000; clock.up = 1000; clock.w = 6000
        h.append(link)
        assertTrue(store.lines[0].contains(""""t":1000,"up":900,"w":5000"""))
        assertTrue(store.lines[1].contains(""""t":2000,"up":1000,"w":6000"""))
        assertEquals(2, clock.reads, "one clock read per record, at append")
    }

    @Test
    fun aFailedWriteIsCountedAndTakesNoIndex() {
        val store = MemoryHistoryStore()
        val h = RunHistory(store, FakeClock())
        h.append(link)
        store.writable = false
        assertFalse(h.append(link))
        assertEquals(1, h.writeFailures)
        store.writable = true
        h.append(link)
        assertTrue(store.lines[1].contains("\"i\":1,"))
    }

    @Test
    fun rotateKeepsOnePreviousGeneration(@TempDir dir: File) {
        val store = FileHistoryStore(dir)
        val h = RunHistory(store, FakeClock())
        h.append(link); h.append(link)
        assertEquals(2, h.rotate())
        h.append(send(1))
        assertEquals(1, h.rotate())
        h.append(send(2))
        assertEquals(1, store.file.readLines().size)
        assertTrue(store.file.readText().contains("\"seq\":2,"))
        assertTrue(store.previousFile.readText().contains("\"seq\":1,"), "the previous generation is the last one")
        assertEquals(setOf(FileHistoryStore.FILE, FileHistoryStore.PREVIOUS_FILE), dir.list()!!.toSet())
    }

    @Test
    fun aFailedRotateKeepsTheCurrentFileItsIndexAndItsCaps() {
        val store = MemoryHistoryStore()
        val h = RunHistory(store, FakeClock(), Caps(softRecords = 2, hardRecords = 50, hardBytes = 1 shl 20))
        h.append(link); h.append(link)
        assertFalse(h.append(link), "soft cap")
        store.rotatable = false
        assertNull(h.rotate(), "no new file")
        assertEquals(1, h.writeFailures)
        assertEquals(3, h.recordCount)
        assertFalse(h.append(link), "the soft cap still holds in the current file")
        assertTrue(h.append(send(1)))
        assertEquals(4, store.lines.size)
        assertTrue(store.lines[3].contains("\"i\":3,\"k\":\"send\""), "the next record keeps counting in the current file")
        assertEquals(0, store.previous.size)
    }

    @Test
    fun aReopenedFileContinuesItsIndexAndItsCaps(@TempDir dir: File) {
        val caps = Caps(softRecords = 2, hardRecords = 50, hardBytes = 1 shl 20)
        RunHistory(FileHistoryStore(dir), FakeClock(), caps).apply { append(link); append(link); append(link) }
        // A new process: the index goes on from the file's count, and the soft cap is not written again.
        val h = RunHistory(FileHistoryStore(dir), FakeClock(), caps)
        assertFalse(h.append(link))
        assertTrue(h.append(send(4)))
        val lines = File(dir, FileHistoryStore.FILE).readLines()
        assertEquals(4, lines.size)
        assertEquals(1, lines.count { it.contains("\"k\":\"cap\"") })
        assertTrue(lines[3].contains("\"i\":3,\"k\":\"send\""))
    }

    @Test
    fun aTornLastLineIsEndedAndCounted(@TempDir dir: File) {
        val f = File(dir, FileHistoryStore.FILE)
        f.writeText("""{"v":1,"i":0,"k":"link","t":1,"up":1,"w":1,"ev":"state","state":"READY"}""" + "\n" + """{"v":1,"i":1,"k":"li""")
        val h = RunHistory(FileHistoryStore(dir), FakeClock())
        h.append(link)
        val lines = f.readLines()
        assertEquals(3, lines.size)
        assertTrue(lines[2].contains("\"i\":2,"), "the torn line keeps its index slot")
    }

    @Test
    fun anUnreadableFileWritesNothing() {
        val store = MemoryHistoryStore(readable = false)
        val h = RunHistory(store, FakeClock())
        assertFalse(h.append(link))
        assertEquals(0, store.lines.size)
    }
}
