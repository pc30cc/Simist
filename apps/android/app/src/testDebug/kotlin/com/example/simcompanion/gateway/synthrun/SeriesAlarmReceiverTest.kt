package com.example.simcompanion.gateway.synthrun

import android.Manifest
import android.app.Application
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.synthrun.FileHistoryStore
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.shadows.ShadowAlarmManager
import java.io.File

/**
 * The timed series' alarm receiver (docs/lab/BAT-1-design.md 3.1, owner decision D26), Robolectric: the alarm's broadcast
 * reaches the debug manifest's receiver, which keeps the broadcast's wake (`goAsync()`) only until the event was handed
 * to the link, finishes it once, never starts the session or its service, and is not exported.
 */
@RunWith(RobolectricTestRunner::class)
class SeriesAlarmReceiverTest {
    private val app: Application get() = RuntimeEnvironment.getApplication()
    private val historyFile: File get() = File(app.noBackupFilesDir, FileHistoryStore.FILE)

    @Before
    fun setUp() {
        SeriesTestSupport.newProcess()
        ShadowAlarmManager.setCanScheduleExactAlarms(true)
        // With the Bluetooth permissions a service start would go through: a receiver that started it would show.
        shadowOf(app).grantPermissions(*LinkTestController.REQUIRED_PERMISSIONS)
    }

    @After
    fun tearDown() = SeriesTestSupport.newProcess()

    private fun arm(host: FakeSeriesHost, plan: String): DebugSyntheticRun =
        DebugSyntheticRun(app, host) { it.run() }.also { it.onLaunch(Intent().putExtra(DebugSyntheticRun.EXTRA_SERIES, plan)) }

    /** The manifest's receiver as Robolectric registered it (one instance per process). */
    private fun receiver(): SeriesAlarmReceiver =
        shadowOf(app).registeredReceivers.map { it.broadcastReceiver }.filterIsInstance<SeriesAlarmReceiver>().single()

    @Test
    fun anAlarmWithoutASessionStartsNothing() {
        arm(FakeSeriesHost(), "settle=60;gaps=60")
        SeriesTestSupport.newProcess() // the alarm starts a new process: its controller runs no test, has no link thread
        val controller = LinkTestController.get(app)
        SeriesTestSupport.fireNext(app)
        assertNull("no LinkTestService start", shadowOf(app).nextStartedService)
        assertEquals(LinkTestController.Phase.IDLE, controller.state.value.phase)
        assertEquals(1, SeriesTestSupport.logged("SYNTH not sent seq=1001: no LK1 session running").size)
        val lines = historyFile.readLines()
        val refused = lines.single { it.contains(""""k":"send"""") }
        assertTrue(refused, refused.endsWith(""""seq":1001,"res":"refused","why":"no_session"}"""))
        assertTrue("the alarm's process says so", lines.any { it.contains(""""k":"proc"""") && it.contains(""""why":"alarm"""") })
        assertEquals("the series goes on", 1, SeriesTestSupport.alarms(app).scheduledAlarms.size)
        assertTrue(receiver().let { shadowOf(it).wentAsync() })
    }

    @Test
    fun goAsyncIsFinishedOnce() {
        val host = FakeSeriesHost(handOffAtOnce = false)
        LinkTestController.get(app).syntheticRun = arm(host, "settle=60;gaps=60")
        SeriesTestSupport.fireNext(app)
        val r = receiver()
        assertTrue(shadowOf(r).wentAsync())
        val pending = shadowOf(shadowOf(r).originalPendingResult).future
        assertEquals(listOf(1001), host.seqs)
        assertFalse("kept until the link thread took the event", pending.isDone)
        host.handOffs.removeFirst()()
        assertTrue("finished once sendOne returned", pending.isDone)
        // The guard finds it finished: a second finish() would throw on the main looper.
        SeriesTestSupport.passTheGuard()
        assertTrue(historyFile.readLines().none { it.contains(""""k":"guard"""") })
    }

    @Test
    fun theGuardFinishesAWakeTheLinkThreadNeverReleased() {
        val host = FakeSeriesHost(handOffAtOnce = false)
        LinkTestController.get(app).syntheticRun = arm(host, "settle=60;gaps=60")
        SeriesTestSupport.fireNext(app)
        val pending = shadowOf(shadowOf(receiver()).originalPendingResult).future
        assertFalse(pending.isDone)
        SeriesTestSupport.passTheGuard()
        assertTrue(pending.isDone)
        assertTrue(historyFile.readLines().last().endsWith(""""seq":1001}"""))
        host.handOffs.removeFirst()() // late: nothing more is finished
    }

    @Test
    fun theReceiverIsNotExported() {
        val info = app.packageManager.getReceiverInfo(ComponentName(app, SeriesAlarmReceiver::class.java), 0)
        assertFalse(info.exported)
        val requested = app.packageManager.getPackageInfo(app.packageName, PackageManager.GET_PERMISSIONS)
            .requestedPermissions!!.toList()
        assertTrue(Manifest.permission.SCHEDULE_EXACT_ALARM in requested)
        assertFalse(Manifest.permission.USE_EXACT_ALARM in requested)
    }

    @Test
    fun anotherIntentIsIgnored() {
        LinkTestController.get(app).syntheticRun = arm(FakeSeriesHost(), "settle=60")
        val before = historyFile.readLines().size
        SeriesAlarmReceiver().onReceive(app, Intent(app, SeriesAlarmReceiver::class.java))
        SeriesAlarmReceiver().onReceive(app, Intent("other").putExtra(SeriesAlarmReceiver.EXTRA_INDEX, 1))
        assertEquals(before, historyFile.readLines().size)
    }
}
