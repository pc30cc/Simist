package com.example.simcompanion.gateway.synthrun

import android.app.AlarmManager
import android.app.Application
import android.content.Intent
import android.os.BatteryManager
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import com.example.simcompanion.gateway.link.LinkSnapshot
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.synthrun.FileHistoryStore
import com.example.simcompanion.synthrun.FileSeriesStateStore
import com.example.simcompanion.synthrun.HistoryStore
import com.example.simcompanion.synthrun.Opened
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.shadows.ShadowAlarmManager
import org.robolectric.shadows.ShadowLog
import java.io.File

/**
 * The debug build's BAT-1 history (docs/lab/BAT-1-design.md 4.2), Robolectric: where its file lives, that only typed
 * records reach it, the power and debugger facts after an event, and its launch extra. Debug variants only (src/testDebug):
 * a release build has no such class.
 */
@RunWith(RobolectricTestRunner::class)
class DebugSyntheticRunTest {
    private val app: Application get() = RuntimeEnvironment.getApplication()
    private val historyFile: File get() = File(app.noBackupFilesDir, FileHistoryStore.FILE)
    private val snapshot = LinkSnapshot(LinkTestController.Phase.SUBSCRIBED, "READY", 2, LinkTestController.Auth.NOISE_PAIRED_KEYS)

    private fun newProcess() {
        LinkTestController::class.java.getDeclaredField("instance").apply { isAccessible = true }.set(null, null)
    }

    /** The run with its background reads done at once (DebugSyntheticRun's own thread in the app). */
    private fun run() = DebugSyntheticRun(app, { snapshot }) { it.run() }

    private fun battery(plugged: Int, level: Int = 64, status: Int = BatteryManager.BATTERY_STATUS_DISCHARGING) {
        @Suppress("DEPRECATION")
        app.sendStickyBroadcast(
            Intent(Intent.ACTION_BATTERY_CHANGED).putExtra(BatteryManager.EXTRA_PLUGGED, plugged)
                .putExtra(BatteryManager.EXTRA_LEVEL, level).putExtra(BatteryManager.EXTRA_SCALE, 100)
                .putExtra(BatteryManager.EXTRA_STATUS, status),
        )
    }

    @Before
    fun setUp() = newProcess()

    @After
    fun tearDown() = newProcess()

    @Test
    fun theDebugControllerHasTheHistory() {
        assertTrue(LinkTestController.get(app).syntheticRun is DebugSyntheticRun)
    }

    @Test
    fun theHistoryFileIsInNoBackupFilesDirAndHoldsRecordsOnly() {
        val controller = LinkTestController.get(app)
        controller.note("LK1 state READY")
        controller.note("LK1 pairing confirmation code 123456")
        controller.reportError("Bluetooth permissions not granted")
        val lines = historyFile.readLines()
        assertEquals(2, lines.size)
        assertTrue(lines[0], lines[0].startsWith("""{"v":1,"i":0,"k":"proc","""))
        assertTrue(lines[1], lines[1].startsWith("""{"v":1,"i":1,"k":"link","""))
        assertTrue(lines[1], lines[1].endsWith(""""ev":"state","state":"READY"}"""))
        assertFalse(historyFile.readText().contains("123456"))
        assertFalse(historyFile.readText().contains("permissions"))
        assertEquals(app.noBackupFilesDir.canonicalFile, historyFile.parentFile!!.canonicalFile)
    }

    @Test
    fun anEventGetsThePowerAndDebuggerFactsOnBattery() {
        battery(plugged = 0, level = 64)
        val r = run()
        r.onLogLine("SYNTH queued seq=1 t=5000 session_ms=1200")
        val pw = historyFile.readLines().last()
        assertTrue(pw, pw.contains(""""k":"pw","""))
        assertTrue(pw, pw.contains(""""seq":1,"""))
        assertTrue(pw, pw.contains(""""plug":"none","charging":false,"pct":64,"""))
        assertTrue(pw, pw.endsWith(""""dbg":false}"""))
    }

    @Test
    fun anEventOnUsbPowerSaysSo() {
        battery(plugged = BatteryManager.BATTERY_PLUGGED_USB, status = BatteryManager.BATTERY_STATUS_CHARGING)
        run().onLogLine("SYNTH queued seq=2 t=5000 session_ms=1200")
        val pw = historyFile.readLines().last()
        assertTrue(pw, pw.contains(""""plug":"usb","charging":true,"""))
    }

    @Test
    fun theNewHistoryExtraStartsANewFileOnlyWhenAsked() {
        val r = run()
        r.onLogLine("LK1 state READY")
        r.onLaunch(Intent())
        r.onLaunch(Intent().putExtra(DebugSyntheticRun.EXTRA_HISTORY_NEW, false))
        assertFalse(File(app.noBackupFilesDir, FileHistoryStore.PREVIOUS_FILE).exists())
        r.onLaunch(Intent().putExtra(DebugSyntheticRun.EXTRA_HISTORY_NEW, true))
        assertEquals(2, File(app.noBackupFilesDir, FileHistoryStore.PREVIOUS_FILE).readLines().size)
        val lines = historyFile.readLines()
        assertTrue(lines[0], lines[0].endsWith(""""why":"adb","phase":"SUBSCRIBED","state":"READY","ready_n":2,"auth":"NOISE_PAIRED_KEYS"}"""))
        assertTrue(lines[1], lines[1].contains(""""k":"proc""""))
        assertTrue(ShadowLog.getLogsForTag(LinkTestController.TAG).any { it.msg == "SYNTH history new prev=2" })
    }

    /** A history whose store throws on every call (a RuntimeException from the file layer or below). */
    private class ThrowingStore : HistoryStore {
        override fun open(): Opened? = throw IllegalStateException("synthetic")
        override fun append(line: ByteArray): Boolean = throw IllegalStateException("synthetic")
        override fun rotate(): Boolean = throw IllegalStateException("synthetic")
    }

    private fun logged(msg: String) = ShadowLog.getLogsForTag(LinkTestController.TAG).count { it.msg == msg }

    @Test
    fun aThrowingHistoryNeverThrowsIntoTheLoggingCaller() {
        val r = DebugSyntheticRun(app, { snapshot }, ThrowingStore()) { it.run() }
        r.onLogLine("LK1 state READY")
        r.onLogLine("SYNTH queued seq=1 t=5000 session_ms=1200")
        r.onLogLine("LK1 pairing confirmation code 123456") // dropped by the whitelist: no record, nothing thrown
        assertEquals(2, logged("SYNTH history: a record was not written (IllegalStateException)"))
        assertFalse(historyFile.exists())
    }

    @Test
    fun aThrowingNewHistoryNeverThrowsIntoTheLaunch() {
        val r = DebugSyntheticRun(app, { snapshot }, ThrowingStore()) { it.run() }
        r.onLaunch(Intent().putExtra(DebugSyntheticRun.EXTRA_HISTORY_NEW, true))
        assertEquals(1, logged("SYNTH history: no new history (IllegalStateException)"))
        // The same when the link facts for the `begin` record cannot be read; the file history then goes on.
        val noFacts = DebugSyntheticRun(app, { throw UnsupportedOperationException("synthetic") }) { it.run() }
        noFacts.onLogLine("LK1 state READY")
        noFacts.onLaunch(Intent().putExtra(DebugSyntheticRun.EXTRA_HISTORY_NEW, true))
        assertEquals(1, logged("SYNTH history: no new history (UnsupportedOperationException)"))
        noFacts.onLogLine("LK1 state DEGRADED")
        assertTrue(historyFile.readLines().last().endsWith(""""ev":"state","state":"DEGRADED"}"""))
        assertEquals(0, logged("SYNTH history new prev=2"))
    }

    // ---- The timed series (design section 3, owner decision D26) ----

    private fun armExtra(plan: String) = Intent().putExtra(DebugSyntheticRun.EXTRA_SERIES, plan)

    /** A run whose host has an authenticated READY session, installed in the controller so that its alarms reach it. */
    private fun seriesRun(host: FakeSeriesHost = FakeSeriesHost()): DebugSyntheticRun =
        DebugSyntheticRun(app, host) { it.run() }.also { LinkTestController.get(app).syntheticRun = it }

    @Test
    fun everyEventIsAnExactAllowWhileIdleElapsedWakeupAlarm() {
        ShadowAlarmManager.setCanScheduleExactAlarms(true)
        val host = FakeSeriesHost()
        val r = seriesRun(host)
        val armedAt = SystemClock.elapsedRealtime()
        r.onLaunch(armExtra("settle=60;gaps=60,120"))
        assertEquals(1, SeriesTestSupport.logged("SYNTH series armed id=1 events=3 first_in_ms=60000 exact=yes").size)
        val alarms = SeriesTestSupport.alarms(app)
        assertEquals(armedAt + 60_000, alarms.peekNextScheduledAlarm()!!.triggerAtMs)
        for (k in 1..3) {
            val pending = alarms.scheduledAlarms
            assertEquals("one alarm pending at a time", 1, pending.size)
            val a = pending.single()
            assertEquals(AlarmManager.ELAPSED_REALTIME_WAKEUP, a.type)
            assertTrue("allow-while-idle", a.isAllowWhileIdle)
            assertEquals("exact, never a window", ShadowAlarmManager.WINDOW_EXACT, a.windowLengthMs)
            val pi = shadowOf(a.operation)
            assertTrue(pi.isBroadcast)
            assertTrue("FLAG_IMMUTABLE", pi.isImmutable)
            assertEquals(SeriesAlarmReceiver.REQUEST_CODE, pi.requestCode)
            assertEquals(k, pi.savedIntent.getIntExtra(SeriesAlarmReceiver.EXTRA_INDEX, -1))
            assertEquals(1, pi.savedIntent.getIntExtra(SeriesAlarmReceiver.EXTRA_SERIES, -1))
            SeriesTestSupport.fireNext(app)
        }
        assertEquals(listOf(1001, 1002, 1003), host.seqs)
        assertTrue("none after the last event", alarms.scheduledAlarms.isEmpty())
        assertEquals(1, SeriesTestSupport.logged("SYNTH series end id=1: done").size)
    }

    @Test
    fun theArmIsRefusedWhileExactAlarmsAreNotAllowed() {
        ShadowAlarmManager.setCanScheduleExactAlarms(false)
        val r = seriesRun()
        r.onLaunch(armExtra(SeriesPlanText.D0))
        assertTrue("never an inexact alarm", SeriesTestSupport.alarms(app).scheduledAlarms.isEmpty())
        assertEquals(1, SeriesTestSupport.logged("SYNTH series refused: exact alarms not allowed").size)
        val arm = historyFile.readLines().last()
        assertTrue(arm, arm.contains(""""k":"arm","""))
        assertTrue(arm, arm.contains(""""exact":false,"refused":"exact_not_allowed","""))
        assertFalse(File(app.noBackupFilesDir, FileSeriesStateStore.FILE).exists())
    }

    @Test
    fun theArmIsRefusedWithoutAnAuthenticatedReadySession() {
        ShadowAlarmManager.setCanScheduleExactAlarms(true)
        val r = seriesRun(FakeSeriesHost(ready = false))
        r.onLaunch(armExtra(SeriesPlanText.D0))
        r.onLaunch(Intent().putExtra(DebugSyntheticRun.EXTRA_SERIES, 5)) // not a string: an invalid plan
        assertTrue(SeriesTestSupport.alarms(app).scheduledAlarms.isEmpty())
        assertEquals(1, SeriesTestSupport.logged("SYNTH series refused: no LK1 session running").size)
        assertEquals(1, SeriesTestSupport.logged("SYNTH series refused: plan invalid (malformed)").size)
    }

    @Test
    fun theSeriesStateIsInNoBackupFilesDirAndHoldsNumbersOnly() {
        ShadowAlarmManager.setCanScheduleExactAlarms(true)
        seriesRun().onLaunch(armExtra(SeriesPlanText.D0))
        val state = File(app.noBackupFilesDir, FileSeriesStateStore.FILE)
        val text = state.readText()
        assertTrue(text, Regex("""^\{"v":1,"id":1,"plan":"settle=120;gaps=60,120,300","next":1,"next_t":-?\d+,"active":true,"armed_t":-?\d+,"boot_w":-?\d+,"last_t":-?\d+\}\n$""").matches(text))
        assertEquals(app.noBackupFilesDir.canonicalFile, state.parentFile!!.canonicalFile)
    }

    @Test
    fun theStopExtraCancelsTheAlarmAndEndsTheSeries() {
        ShadowAlarmManager.setCanScheduleExactAlarms(true)
        val r = seriesRun()
        r.onLaunch(armExtra(SeriesPlanText.D0))
        assertEquals(1, SeriesTestSupport.alarms(app).scheduledAlarms.size)
        r.onLaunch(Intent().putExtra(DebugSyntheticRun.EXTRA_SERIES_STOP, true))
        assertTrue(SeriesTestSupport.alarms(app).scheduledAlarms.isEmpty())
        assertTrue(historyFile.readLines().last().endsWith(""""series":1,"why":"stopped"}"""))
        r.onLaunch(Intent().putExtra(DebugSyntheticRun.EXTRA_SERIES_STOP, true))
        assertEquals(1, SeriesTestSupport.logged("SYNTH series stop: no series active").size)
    }

    @Test
    fun observersAreRegisteredOnlyWhileASeriesIsActive() {
        ShadowAlarmManager.setCanScheduleExactAlarms(true)
        val r = seriesRun()
        assertFalse(r.power.isRegistered)
        app.sendBroadcast(Intent(Intent.ACTION_SCREEN_OFF))
        shadowOf(Looper.getMainLooper()).idle()
        r.onLaunch(armExtra(SeriesPlanText.D0))
        assertTrue(r.power.isRegistered)
        app.sendBroadcast(Intent(Intent.ACTION_SCREEN_OFF))
        // Robolectric's power manager sends ACTION_DEVICE_IDLE_MODE_CHANGED itself, as the system does.
        shadowOf(app.getSystemService(PowerManager::class.java)).setIsDeviceIdleMode(true)
        app.sendBroadcast(Intent(Intent.ACTION_POWER_DISCONNECTED))
        shadowOf(Looper.getMainLooper()).idle()
        val evs = { historyFile.readLines().filter { it.contains(""""k":"power"""") }.map { it.substringAfter(""""ev":"""") } }
        assertEquals(listOf("screen_off\"}", "deep_on\"}", "plug_off\"}"), evs())
        r.onLaunch(Intent().putExtra(DebugSyntheticRun.EXTRA_SERIES_STOP, true))
        assertFalse(r.power.isRegistered)
        app.sendBroadcast(Intent(Intent.ACTION_SCREEN_ON))
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(3, evs().size)
    }

    /** The plans of SeriesPlan, spelled out so that a test reads as the adb command would. */
    private object SeriesPlanText {
        const val D0 = "settle=120;gaps=60,120,300"
    }
}
