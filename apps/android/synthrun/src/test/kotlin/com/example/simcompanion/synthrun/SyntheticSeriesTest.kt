package com.example.simcompanion.synthrun

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

/**
 * The timed series' state machine (BAT-1 design sections 3.1-3.3, owner decision D26): arm, fire, next, end and stale,
 * its refusals, its one exact alarm, its wake and the records it writes. Clock, alarm, link, state and timer are fakes.
 */
class SyntheticSeriesTest {
    private class FakeAlarms : AlarmPort {
        var exact = true
        var throwOnSet = false
        var pending: Triple<Long, Int, Int>? = null
        val set = mutableListOf<Triple<Long, Int, Int>>()
        var cancels = 0

        /** A set while another alarm was still pending (the one request code would replace it): never expected. */
        var replaced = 0

        override fun exactAllowed(): Boolean = exact

        override fun set(atElapsedMs: Long, series: Int, index: Int) {
            if (throwOnSet) throw SecurityException("no exact alarms")
            if (pending != null) replaced++
            val a = Triple(atElapsedMs, series, index)
            set += a
            pending = a
        }

        override fun cancel() {
            cancels++
            pending = null
        }
    }

    private class CountingWake : Wake {
        var releases = 0
        override fun release() {
            releases++
        }
    }

    private class Rig(val debug: Boolean = true) {
        val store = MemoryHistoryStore()
        val clock = RunHistoryTest.FakeClock(t = 1_000_000, up = 900_000, w = 1_796_546_700_000)
        val alarms = FakeAlarms()
        val states = MemorySeriesStateStore()
        val logged = mutableListOf<String>()
        val background = ArrayDeque<Runnable>()
        val timers = mutableListOf<Pair<Long, () -> Unit>>()
        val observerCalls = mutableListOf<Boolean>()
        var facts = LinkFacts("SUBSCRIBED", "READY", 1, "NOISE_PAIRED_KEYS", session = true)

        /** The link thread: null when this process has none (sendOne posts nothing). */
        var linkThread: Boolean = true
        var handOffAtOnce = true
        var sendThrows = false
        val sends = mutableListOf<Int>()
        val handOffs = ArrayDeque<() -> Unit>()
        val power = PowerFacts(
            deep = true, light = false, screen = false, saver = false, plug = Plug.NONE, charging = false, pct = 80,
            bucket = 10, optExempt = false, bgRestricted = false, dbg = false,
        )

        lateinit var recorder: GatewayRunRecorder
        lateinit var series: SyntheticSeries

        init {
            newProcess()
        }

        /** A new gateway process: a new history object over the same file, a new recorder and series; same state file. */
        fun newProcess() {
            recorder = GatewayRunRecorder(
                RunHistory(store, clock), { power }, { background.addLast(it) }, versionCode = 7, clock = clock,
                linkFacts = { facts }, log = { logged += it },
            )
            series = SyntheticSeries(
                recorder, alarms,
                { seq, done ->
                    if (sendThrows) throw IllegalStateException("link thread gone")
                    if (!linkThread) {
                        false
                    } else {
                        sends += seq
                        if (handOffAtOnce) done() else handOffs.addLast(done)
                        true
                    }
                },
                states, { facts }, clock, { d, task -> timers += d to task }, debug, { observerCalls += it }, { logged += it },
            )
        }

        fun advance(ms: Long) {
            clock.t += ms
            clock.up += ms
            clock.w += ms
        }

        /** The pending alarm goes off [lateMs] after its time: it is no longer pending when its broadcast arrives. */
        fun fireNext(lateMs: Long = 0, wake: CountingWake = CountingWake()): CountingWake {
            val (at, s, k) = alarms.pending!!
            alarms.pending = null
            advance(at - clock.t + lateMs)
            series.onAlarm(s, k, wake)
            return wake
        }

        fun runBackground() {
            while (background.isNotEmpty()) background.removeFirst().run()
        }

        fun runTimers() {
            val due = timers.toList()
            timers.clear()
            due.forEach { it.second() }
        }

        fun kinds(lines: List<String> = store.lines): List<String> = lines.map { kindOf(it) }
        fun records(kind: String): List<String> = store.lines.filter { kindOf(it) == kind }
    }

    companion object {
        fun kindOf(line: String): String = Regex("\"k\":\"([a-z_]+)\"").find(line)!!.groupValues[1]
        fun field(line: String, key: String): String? = Regex("\"$key\":(\"[^\"]*\"|\\[[^\\]]*\\]|[^,}]+)").find(line)?.groupValues?.get(1)
    }

    @Test
    fun aReleaseBuildArmsNothing() {
        val r = Rig(debug = false)
        assertFalse(r.series.arm(SeriesPlan.D0))
        assertEquals(emptyList<Triple<Long, Int, Int>>(), r.alarms.set)
        assertEquals(0, r.states.saves)
        assertEquals(listOf("SYNTH series refused: release build"), r.logged)
        assertEquals("\"release_build\"", field(r.records("arm").single(), "refused"))
        assertEquals(emptyList<Boolean>(), r.observerCalls)
    }

    @Test
    fun armWithoutAnAuthenticatedReadySessionIsRefusedAndRecorded() {
        val r = Rig()
        r.facts = LinkFacts("IDLE", null, 0, "NONE", session = false)
        assertFalse(r.series.arm(SeriesPlan.D0))
        r.facts = LinkFacts("SUBSCRIBED", "CONNECTING", 0, "NOISE_PAIRED_KEYS", session = true)
        assertFalse(r.series.arm(SeriesPlan.D0))
        r.facts = LinkFacts("SUBSCRIBED", "READY", 1, "NONE", session = true)
        assertFalse(r.series.arm(SeriesPlan.D0))
        assertFalse(r.series.arm("settle=30"))
        assertEquals(
            listOf(
                "SYNTH series refused: no LK1 session running",
                "SYNTH series refused: no authenticated READY session",
                "SYNTH series refused: no authenticated READY session",
                "SYNTH series refused: plan invalid (settle_out_of_range)",
            ),
            r.logged,
        )
        val arms = r.records("arm")
        assertEquals(listOf("\"no_session\"", "\"no_ready_session\"", "\"no_ready_session\"", "\"plan_invalid\""), arms.map { field(it, "refused") })
        assertTrue(arms[0].endsWith(""""phase":"IDLE","state":"none","ready_n":0,"auth":"NONE"}""" + "\n"), arms[0])
        // An invalid plan is recorded without its numbers.
        assertTrue(arms[3].contains(""""settle_s":0,"gaps_s":[],"""), arms[3])
        assertEquals(emptyList<Triple<Long, Int, Int>>(), r.alarms.set)
        assertEquals(0, r.states.saves)
        assertEquals(listOf("proc", "arm", "arm", "arm", "arm"), r.kinds(), "a refusal rotates nothing and sends nothing")
        assertEquals(emptyList<Int>(), r.sends)
    }

    @Test
    fun armWithoutExactAlarmsIsRefusedNeverInexact() {
        val r = Rig()
        r.alarms.exact = false
        assertFalse(r.series.arm(SeriesPlan.D0))
        assertEquals(listOf("SYNTH series refused: exact alarms not allowed"), r.logged)
        val arm = r.records("arm").single()
        assertEquals("false", field(arm, "exact"))
        assertEquals("\"exact_not_allowed\"", field(arm, "refused"))
        assertEquals(emptyList<Triple<Long, Int, Int>>(), r.alarms.set)
        assertNull(r.states.state)
    }

    @Test
    fun anAlarmTheSystemRefusesEndsTheSeriesAtTheArm() {
        val r = Rig()
        r.alarms.throwOnSet = true
        assertFalse(r.series.arm(SeriesPlan.D0))
        assertEquals("\"exact_not_allowed\"", field(r.records("end").single(), "why"))
        assertFalse(r.states.state!!.active)
        assertEquals(listOf(true, false), r.observerCalls)
    }

    @Test
    fun everyEventGetsOneAlarmAtItsTime() {
        val r = Rig()
        val t0 = r.clock.t
        assertTrue(r.series.arm(SeriesPlan.D0))
        assertEquals("SYNTH series armed id=1 events=4 first_in_ms=120000 exact=yes", r.logged.last())
        val fires = mutableListOf<Long>()
        repeat(4) {
            r.fireNext(lateMs = 250)
            fires += r.clock.t
        }
        assertEquals(
            listOf(
                Triple(t0 + 120_000, 1, 1), Triple(fires[0] + 60_000, 1, 2), Triple(fires[1] + 120_000, 1, 3),
                Triple(fires[2] + 300_000, 1, 4),
            ),
            r.alarms.set,
        )
        assertEquals(listOf(1001, 1002, 1003, 1004), r.sends)
        assertNull(r.alarms.pending, "nothing pending after the last event")
        assertEquals("\"done\"", field(r.records("end").single(), "why"))
        assertFalse(r.states.state!!.active)
        assertEquals(listOf(true, true, true, true, true, false), r.observerCalls)
        assertEquals(listOf("proc", "arm", "fire", "next", "fire", "next", "fire", "next", "fire", "end"), r.kinds())
    }

    @Test
    fun nothingIsSentOrScheduledBetweenEvents() {
        val r = Rig()
        assertTrue(r.series.arm(SeriesPlan.D0))
        r.fireNext()
        val sends = r.sends.size
        val alarms = r.alarms.set.size
        // Time passes, the link logs, the system changes, the guard runs: no send, no alarm, no timer, no wake.
        r.advance(30_000)
        r.recorder.onLogLine("LK1 state DEGRADED")
        r.series.onPower(PowerEvent.SCREEN_OFF)
        r.runTimers()
        r.runBackground()
        assertEquals(sends, r.sends.size)
        assertEquals(alarms, r.alarms.set.size)
        assertEquals(0, r.timers.size)
        assertEquals(emptyList<String>(), r.records("guard"))
        // One guard timer per fire, none else.
        r.fireNext()
        assertEquals(listOf(SyntheticSeries.GUARD_MS), r.timers.map { it.first })
    }

    @Test
    fun onlyOneAlarmIsEverPending() {
        val r = Rig()
        assertTrue(r.series.arm(SeriesPlan.BAT1))
        r.fireNext()
        r.fireNext()
        assertTrue(r.series.arm(SeriesPlan.D0), "a new arm supersedes the running series")
        r.fireNext()
        r.series.stop()
        assertEquals(0, r.alarms.replaced)
        assertNull(r.alarms.pending)
    }

    @Test
    fun theFireRecordKeepsThePlannedAndTheActualTime() {
        val r = Rig()
        assertTrue(r.series.arm(SeriesPlan.D0))
        val planned = r.alarms.pending!!.first
        r.fireNext(lateMs = 411)
        val fire = r.records("fire").single()
        assertEquals("1", field(fire, "series"))
        assertEquals("1001", field(fire, "seq"))
        assertEquals("$planned", field(fire, "planned_t"))
        assertEquals("411", field(fire, "late_ms"))
        assertEquals("${planned + 411}", field(fire, "t"))
        assertTrue(r.logged.contains("SYNTH series fire id=1 seq=1001 late_ms=411"))
    }

    @Test
    fun aLateFireStillLeavesTheWholeGapBeforeTheNext() {
        val r = Rig()
        assertTrue(r.series.arm(SeriesPlan.D0))
        r.fireNext(lateMs = 30_000)
        val fired = r.clock.t
        assertEquals(fired + 60_000, r.alarms.pending!!.first, "the gap counts from the actual fire, never from the plan")
        assertEquals("60000", field(r.records("next").single(), "in_ms"))
        assertEquals("1002", field(r.records("next").single(), "seq"))
        assertEquals(fired + 60_000, r.states.state!!.nextT)
    }

    @Test
    fun theNextAlarmIsSetAtTheFireNotAtTheOutcome() {
        val r = Rig()
        r.handOffAtOnce = false
        assertTrue(r.series.arm(SeriesPlan.D0))
        r.fireNext()
        assertEquals(Triple(r.clock.t + 60_000, 1, 2), r.alarms.pending, "set before the link thread took the event")
        assertEquals(listOf("proc", "arm", "fire", "next"), r.kinds())
    }

    @Test
    fun aRefusedEventDoesNotEndTheSeries() {
        val r = Rig()
        assertTrue(r.series.arm(SeriesPlan.D0))
        r.linkThread = false
        val wake = r.fireNext()
        assertEquals(1, wake.releases)
        assertTrue(r.logged.contains("SYNTH not sent seq=1001: no LK1 session running"))
        val refused = r.records("send").single()
        assertTrue(refused.endsWith(""""seq":1001,"res":"refused","why":"no_session"}""" + "\n"), refused)
        r.runBackground()
        assertEquals("1001", field(r.records("pw").single(), "seq"), "the refusal gets its pw like a tapped one")
        assertEquals(Triple(r.clock.t + 60_000, 1, 2), r.alarms.pending, "the series goes on")
        r.linkThread = true
        r.fireNext()
        assertEquals(listOf(1002), r.sends, "1001 is never sent again")
        // A send that throws on the way to the link thread is refused the same way.
        r.sendThrows = true
        r.fireNext()
        assertEquals("\"refused\"", field(r.records("send").last(), "res"))
        assertEquals("1003", field(r.records("send").last(), "seq"))
        assertTrue(r.states.state!!.active)
    }

    @Test
    fun theWakeIsReleasedOnceAfterTheSendOnly() {
        val r = Rig()
        r.handOffAtOnce = false
        assertTrue(r.series.arm(SeriesPlan.D0))
        val wake = r.fireNext()
        assertEquals(0, wake.releases, "held until sendOne returned on the link thread")
        r.handOffs.removeFirst()()
        assertEquals(1, wake.releases)
        r.runTimers()
        assertEquals(1, wake.releases, "the guard finds it released")
        assertEquals(emptyList<String>(), r.records("guard"))
        // At once (the link thread returned before the fire's end): released once, at the fire's end.
        r.handOffAtOnce = true
        val second = r.fireNext()
        assertEquals(1, second.releases)
        r.runTimers()
        assertEquals(1, second.releases)
    }

    @Test
    fun theGuardReleasesAWakeTheSendNeverReleased() {
        val r = Rig()
        r.handOffAtOnce = false
        assertTrue(r.series.arm(SeriesPlan.D0))
        val wake = r.fireNext()
        assertEquals(0, wake.releases)
        r.runTimers()
        assertEquals(1, wake.releases)
        assertEquals("1001", field(r.records("guard").single(), "seq"))
        assertTrue(r.logged.contains("SYNTH series wake released by its 5 s guard"))
        r.handOffs.removeFirst()()
        assertEquals(1, wake.releases, "a late hand-off releases nothing more")
    }

    @Test
    fun aStaleAlarmSendsNothing() {
        val r = Rig()
        assertTrue(r.series.arm(SeriesPlan.D0))
        val pending = r.alarms.pending
        val wake = CountingWake()
        r.series.onAlarm(1, 3, wake)
        r.series.onAlarm(7, 1, wake)
        assertEquals(2, wake.releases)
        assertEquals(emptyList<Int>(), r.sends)
        assertEquals(pending, r.alarms.pending, "the real alarm stays")
        assertEquals(listOf("\"index\":3", "\"index\":1"), r.records("stale").map { "\"index\":" + field(it, "index") })
        assertTrue(r.logged.contains("SYNTH series alarm ignored: not the current series"))
        // After a stop, its alarm (had it already been delivered) is stale too.
        r.series.stop()
        r.series.onAlarm(1, 1, wake)
        assertEquals(emptyList<Int>(), r.sends)
        assertEquals(3, r.records("stale").size)
        assertEquals(0, r.timers.size, "a stale alarm sets no guard")
    }

    @Test
    fun anAlarmInANewProcessUsesTheStoredStateAndRecordsTheProcess() {
        val r = Rig()
        assertTrue(r.series.arm(SeriesPlan.D0))
        r.fireNext()
        val before = r.store.lines.size
        r.newProcess() // the process died between events; its alarm stays with the system
        r.fireNext(lateMs = 900)
        val mine = r.store.lines.drop(before)
        assertEquals(listOf("proc", "fire", "next"), r.kinds(mine))
        assertTrue(mine[0].contains(""""why":"alarm","vc":7,"""), mine[0])
        assertEquals(listOf(1001, 1002), r.sends)
        assertEquals(Triple(r.clock.t + 120_000, 1, 3), r.alarms.pending)
        assertEquals(emptyList<String>(), r.records("end"))
        assertEquals(listOf(true, true, true), r.observerCalls, "the new process registers its observers again")
    }

    @Test
    fun stopCancelsTheAlarmAndRecordsTheEnd() {
        val r = Rig()
        assertTrue(r.series.arm(SeriesPlan.D0))
        r.fireNext()
        r.series.stop()
        assertNull(r.alarms.pending)
        assertEquals(1, r.alarms.cancels)
        assertEquals("\"stopped\"", field(r.records("end").single(), "why"))
        assertTrue(r.logged.contains("SYNTH series end id=1: stopped"))
        assertFalse(r.states.state!!.active)
        assertEquals(false, r.observerCalls.last())
        r.series.stop()
        assertEquals("SYNTH series stop: no series active", r.logged.last())
        assertEquals(1, r.records("end").size)
    }

    @Test
    fun aNewArmSupersedesAndRotatesTheHistory() {
        val r = Rig()
        assertTrue(r.series.arm(SeriesPlan.D0))
        r.fireNext()
        assertTrue(r.series.arm(SeriesPlan.BAT1))
        assertEquals(listOf("proc", "arm", "fire", "next", "end"), r.kinds(r.store.previous))
        assertEquals("\"superseded\"", field(r.store.previous.last(), "why"))
        assertEquals(listOf("proc", "arm"), r.kinds())
        assertEquals("2", field(r.store.lines[1], "series"))
        assertTrue(r.logged.contains("SYNTH history new prev=5"))
        assertTrue(r.store.lines[1].contains(""""settle_s":900,"gaps_s":[60,300,900,1800,3600,60,300,900,3600,7200],"exact":true,"refused":null,"""))
        r.fireNext()
        assertEquals(listOf(1001, 2001), r.sends)
    }

    @Test
    fun seqNumbersAreIdTimesThousandPlusIndex() {
        val r = Rig()
        val plan = (SeriesPlan.parse(SeriesPlan.D0) as SeriesPlan.Parsed.Ok).plan
        r.states.save(SeriesState(5, plan, 5, 0, false, 0, 0, 0))
        assertTrue(r.series.arm("settle=60;gaps=60,60"))
        repeat(3) { r.fireNext() }
        assertEquals(listOf(6001, 6002, 6003), r.sends)
        r.states.save(SeriesState(99, plan, 5, 0, false, 0, 0, 0))
        assertTrue(r.series.arm("settle=60"))
        r.fireNext()
        assertEquals(1001, r.sends.last(), "the id goes round after 99")
    }

    @Test
    fun aRecordAfterABootEndsTheSeriesAsRestarted() {
        val r = Rig()
        assertTrue(r.series.arm(SeriesPlan.D0))
        r.fireNext()
        // A reboot: elapsedRealtime starts again and the alarm is gone.
        r.alarms.pending = null
        r.clock.t = 50_000
        r.clock.up = 40_000
        r.clock.w += 60_000
        r.newProcess()
        r.recorder.onLogLine("LK1 state READY")
        assertEquals(listOf("proc", "end", "link"), r.kinds().takeLast(3))
        assertEquals("\"gateway_restarted\"", field(r.records("end").single(), "why"))
        assertTrue(r.logged.contains("SYNTH series end id=1: gateway restarted"))
        assertFalse(r.states.state!!.active)
        assertEquals(false, r.observerCalls.last())
        // Its alarm, had it survived, is stale now.
        r.series.onAlarm(1, 2, CountingWake())
        assertEquals(listOf(1001), r.sends)
    }

    @Test
    fun aBootSeenOnlyByTheWallClockEndsTheSeriesToo() {
        val r = Rig()
        assertTrue(r.series.arm(SeriesPlan.D0))
        r.fireNext()
        // elapsedRealtime is past the last fire, but the boot's wall time moved by more than a minute: a new boot.
        r.advance(10_000)
        r.clock.w += 2 * SyntheticSeries.RESTART_WALL_MS
        r.newProcess()
        r.series.onAlarm(1, 2, CountingWake())
        assertEquals("\"gateway_restarted\"", field(r.records("end").single(), "why"))
        assertTrue(r.records("proc").last().contains("\"why\":\"alarm\""))
        assertEquals(listOf(1001), r.sends)
        // A process restart within the same boot (wall clock within a minute) keeps the series.
        val s = Rig()
        assertTrue(s.series.arm(SeriesPlan.D0))
        s.advance(5_000)
        s.clock.w += 30_000
        s.newProcess()
        s.fireNext()
        assertEquals(emptyList<String>(), s.records("end"))
        assertEquals(listOf(1001), s.sends)
    }

    @Test
    fun aSeriesWhoseNextAlarmCannotBeExactEnds() {
        val r = Rig()
        assertTrue(r.series.arm(SeriesPlan.D0))
        r.alarms.exact = false // "Alarms & reminders" turned off during the run
        r.fireNext()
        assertEquals(listOf(1001), r.sends, "the event of the alarm that did fire is sent")
        assertEquals(1, r.alarms.set.size, "no alarm of any kind after it")
        assertNull(r.alarms.pending)
        assertEquals("\"exact_not_allowed\"", field(r.records("end").single(), "why"))
        assertTrue(r.logged.contains("SYNTH series end id=1: exact alarms not allowed"))
        assertFalse(r.states.state!!.active)
    }

    @Test
    fun powerEventsAreRecorded() {
        val r = Rig()
        assertTrue(r.series.arm(SeriesPlan.D0))
        r.series.onPower(PowerEvent.PLUG_OFF)
        r.series.onPower(PowerEvent.SCREEN_OFF)
        assertEquals(listOf("\"plug_off\"", "\"screen_off\""), r.records("power").map { field(it, "ev") })
    }

    @Test
    fun theLongestArmRecordFitsTheRecordLimit() {
        val r = Rig()
        r.facts = LinkFacts("SUBSCRIBED", "DEGRADED", 123_456, "NOISE_PAIRED_KEYS", session = true)
        assertTrue(r.series.arm("settle=3600;gaps=" + List(23) { 3600 }.joinToString(",")))
        assertTrue(r.store.lines.last().length <= Caps.MAX_RECORD_BYTES)
        r.alarms.exact = false
        assertFalse(r.series.arm("settle=3600;gaps=" + List(23) { 3600 }.joinToString(",")))
        assertTrue(r.store.lines.last().length <= Caps.MAX_RECORD_BYTES)
    }

    /** Every record the series writes has the keys, in order, of a `series` row of the shared fixture, and each row is written. */
    @Test
    fun theRecordsItWritesHaveTheSharedFixturesKeys() {
        val written = mutableListOf<String>()
        val r = Rig()
        r.handOffAtOnce = false
        assertTrue(r.series.arm(SeriesPlan.BAT1))
        r.series.onPower(PowerEvent.SCREEN_OFF)
        r.fireNext()
        r.runTimers() // guard
        r.series.onAlarm(1, 9, CountingWake()) // stale
        r.series.stop()
        r.alarms.exact = false
        r.series.arm(SeriesPlan.D0) // refused
        written += r.store.previous + r.store.lines
        val q = Rig()
        assertTrue(q.series.arm("settle=60"))
        q.newProcess()
        q.linkThread = false
        q.fireNext() // proc{alarm}, refused send, end done
        q.runBackground()
        assertTrue(q.series.arm("settle=60"))
        q.clock.t = 10
        q.newProcess()
        q.recorder.onLogLine("LK1 state READY") // end gateway_restarted
        written += q.store.previous + q.store.lines
        val forms = written.map { Fixture.form(it) }
        val fixture = Fixture.records("gw").filter { it.status == "series" }.map { Fixture.form(it.json) }
        val seriesKinds = setOf("arm", "fire", "next", "end", "stale", "guard", "power")
        for (f in forms.filter { it.first in seriesKinds }) assertTrue(f in fixture, "$f is a series row of records.tsv")
        for (f in fixture) assertTrue(f in forms, "the series writes $f")
        val refusedSend = written.single { kindOf(it) == "send" }
        assertTrue(Fixture.form(refusedSend) in fixture)
        val words = written.filter { kindOf(it) == "end" }.map { field(it, "why") }.toSet()
        assertEquals(setOf("\"stopped\"", "\"done\"", "\"gateway_restarted\""), words)
    }
}
