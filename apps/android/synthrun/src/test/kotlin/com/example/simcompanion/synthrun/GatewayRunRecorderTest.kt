package com.example.simcompanion.synthrun

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

/** The gateway's debug history recorder without the series (BAT-1 design section 4.2). */
class GatewayRunRecorderTest {
    private class Rig {
        val store = MemoryHistoryStore()
        val clock = RunHistoryTest.FakeClock(t = 10_000, up = 9_000, w = 1_796_546_700_000)
        val history = RunHistory(store, clock)
        val pending = ArrayDeque<Runnable>()
        val logged = mutableListOf<String>()
        var facts = PowerFacts(
            deep = true, light = false, screen = false, saver = false, plug = Plug.NONE, charging = false, pct = 91,
            bucket = 10, optExempt = false, bgRestricted = false, dbg = false,
        )
        var powerReads = 0
        val recorder = GatewayRunRecorder(
            history, { powerReads++; facts }, { pending.addLast(it) }, versionCode = 7, clock = clock,
            linkFacts = { LinkFacts("SUBSCRIBED", "READY", 2, "NOISE_PAIRED_KEYS") }, log = { logged += it },
        )

        fun runBackground() {
            while (pending.isNotEmpty()) pending.removeFirst().run()
        }

        fun kinds(): List<String> = store.lines.map { Regex("\"k\":\"([a-z_]+)\"").find(it)!!.groupValues[1] }
    }

    @Test
    fun aProcessRecordComesBeforeTheFirstTappedRecordOnce() {
        val r = Rig()
        r.recorder.onLogLine("LK1 state READY")
        r.recorder.onLogLine("central disconnected")
        assertEquals(listOf("proc", "link", "link"), r.kinds())
        assertTrue(r.store.lines[0].endsWith(""""why":"first","vc":7,"boot_w":1796546690000}""" + "\n"))
    }

    @Test
    fun droppedLinesWriteNothing() {
        val r = Rig()
        r.recorder.onLogLine("LK1 pairing confirmation code 123456")
        r.recorder.onLogLine("error: Bluetooth permissions not granted")
        assertEquals(0, r.store.lines.size)
        assertEquals(0, r.pending.size)
    }

    @Test
    fun aSendGetsAPowerRecordReadOffTheCallingThread() {
        val r = Rig()
        r.recorder.onLogLine("SYNTH queued seq=3 t=10000 session_ms=1912003")
        assertEquals(0, r.powerReads, "no power read on the caller's thread (the link thread)")
        assertEquals(listOf("proc", "send"), r.kinds())
        r.recorder.onLogLine("SYNTH acked seq=3 after_ms=85")
        r.runBackground()
        assertEquals(1, r.powerReads)
        assertEquals(listOf("proc", "send", "ack", "pw"), r.kinds())
        // A refusal with a seq gets one too; a refusal without one and an ack get none.
        r.recorder.onLogLine("SYNTH not sent seq=4: the link refused it")
        r.recorder.onLogLine("SYNTH refused: no LK1 session running")
        r.runBackground()
        assertEquals(listOf("proc", "send", "ack", "pw", "send", "send", "pw"), r.kinds())
        assertTrue(r.store.lines.last().contains("\"k\":\"pw\"") && r.store.lines.last().contains("\"seq\":4,"))
    }

    @Test
    fun thePowerRecordCarriesDozePlugAndDebugger() {
        val r = Rig()
        r.facts = r.facts.copy(deep = false, light = true, plug = Plug.USB, charging = true, dbg = true, bucket = 40)
        r.recorder.onLogLine("SYNTH queued seq=1001 t=10000 session_ms=5")
        r.runBackground()
        assertTrue(
            r.store.lines.last().endsWith(
                """"seq":1001,"deep":false,"light":true,"screen":false,"saver":false,"plug":"usb","charging":true,"pct":91,"bucket":40,"opt_exempt":false,"bg_restricted":false,"dbg":true}""" + "\n",
            ),
            r.store.lines.last(),
        )
        assertEquals(Plug.NONE, Plug.ofPlugged(0))
        assertEquals(Plug.AC, Plug.ofPlugged(1))
        assertEquals(Plug.USB, Plug.ofPlugged(2))
        assertEquals(Plug.WIRELESS, Plug.ofPlugged(4))
        assertEquals(Plug.DOCK, Plug.ofPlugged(8))
        assertEquals(Plug.OTHER, Plug.ofPlugged(3))
    }

    /** The records the recorder and the history write themselves have the keys, in order, of the shared fixture. */
    @Test
    fun theRecordsItWritesHaveTheSharedFixturesKeys() {
        val r = Rig()
        r.recorder.onLogLine("SYNTH queued seq=3 t=10000 session_ms=1912003")
        r.runBackground()
        r.recorder.newHistory()
        val capped = MemoryHistoryStore()
        val small = RunHistory(capped, r.clock, Caps(softRecords = 1, hardRecords = 4))
        repeat(2) { small.append(Rec("link", "ev" to "state", "state" to "READY")) }
        repeat(3) { small.append(Rec("ack", "seq" to 1L, "res" to "ended")) }
        val written = (r.store.previous + r.store.lines + capped.lines).map { Fixture.form(it) }
        val fixture = Fixture.records("gw").filter { it.status == "written" }.map { Fixture.form(it.json) }.toSet()
        for (kind in listOf("proc", "pw", "begin", "cap")) {
            val mine = written.filter { it.first == kind }
            assertTrue(mine.isNotEmpty(), "the test wrote a $kind record")
            for (f in mine) assertTrue(f in fixture, "$f is a row of records.tsv")
        }
    }

    @Test
    fun aNewHistoryBeginsWithTheLinkFactsAndANewProcessRecord() {
        val r = Rig()
        r.recorder.onLogLine("LK1 state READY")
        r.recorder.onLogLine("LK1 state DEGRADED")
        assertEquals(3, r.recorder.newHistory())
        r.recorder.onLogLine("LK1 state READY")
        assertEquals(listOf("begin", "proc", "link"), r.kinds())
        assertTrue(r.store.lines[0].contains(""""i":0,"k":"begin""""))
        assertTrue(r.store.lines[0].endsWith(""""why":"adb","phase":"SUBSCRIBED","state":"READY","ready_n":2,"auth":"NOISE_PAIRED_KEYS"}""" + "\n"))
        assertEquals(3, r.store.previous.size, "the previous generation kept")
        assertEquals(listOf("SYNTH history new prev=3"), r.logged)
        // The recorder's own line is not a record.
        r.recorder.onLogLine(r.logged.single())
        assertEquals(3, r.store.lines.size)
    }

    @Test
    fun aNewHistoryThatCannotRotateWritesNoBeginAndSaysSo() {
        val r = Rig()
        r.recorder.onLogLine("LK1 state READY")
        r.store.rotatable = false
        assertNull(r.recorder.newHistory())
        r.recorder.onLogLine("LK1 state DEGRADED")
        assertEquals(listOf("proc", "link", "link"), r.kinds())
        assertTrue(r.store.lines[2].contains(""""i":2,"k":"link""""), "the current file goes on with its index")
        assertEquals(listOf("SYNTH history new failed (the file was not rotated)"), r.logged)
        r.recorder.onLogLine(r.logged.single())
        assertEquals(3, r.store.lines.size, "the recorder's own line is not a record")
    }
}
