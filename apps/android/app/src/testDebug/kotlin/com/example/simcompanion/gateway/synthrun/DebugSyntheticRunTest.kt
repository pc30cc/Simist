package com.example.simcompanion.gateway.synthrun

import android.app.Application
import android.content.Intent
import android.os.BatteryManager
import com.example.simcompanion.gateway.link.LinkSnapshot
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.synthrun.FileHistoryStore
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
}
