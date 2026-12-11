package com.example.simcompanion.gateway

import android.app.Application
import android.content.Intent
import android.os.Bundle
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.gateway.synthrun.DebugSyntheticRun
import com.example.simcompanion.gateway.synthrun.FakeSeriesHost
import com.example.simcompanion.gateway.synthrun.SeriesTestSupport
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.shadows.ShadowAlarmManager

/**
 * The timed series' launch extras (`sc_synthetic_series`, `sc_synthetic_series_stop`; debug builds only) act once per
 * launch, like every other launch extra of MainActivity (CLAUDE.md): at a fresh launch and at each `am start` into the
 * running activity, never again when the activity is recreated or relaunched from Recents with the old intent. A
 * repeated arm would supersede the running series and restart its plan; a repeated stop would end a series armed since.
 */
@RunWith(RobolectricTestRunner::class)
class MainActivitySeriesExtrasTest {
    private val app: Application get() = RuntimeEnvironment.getApplication()
    private val host = FakeSeriesHost()

    @Before
    fun setUp() {
        // The development screens' launch extras and link test: development and lab builds only, never a product
        // channel (D21, D42; the product shell has its own tests).
        assumeTrue(!BuildConfig.PRODUCT)
        SeriesTestSupport.newProcess()
        ShadowAlarmManager.setCanScheduleExactAlarms(true)
        shadowOf(app).grantPermissions(*LinkTestController.REQUIRED_PERMISSIONS)
        LinkTestController.get(app).syntheticRun = DebugSyntheticRun(app, host)
    }

    @After
    fun tearDown() = SeriesTestSupport.newProcess()

    private fun arm() = Intent(app, MainActivity::class.java).putExtra(DebugSyntheticRun.EXTRA_SERIES, "settle=120;gaps=60")
    private fun stop() = Intent(app, MainActivity::class.java).putExtra(DebugSyntheticRun.EXTRA_SERIES_STOP, true)
    private fun armed() = SeriesTestSupport.logged("SYNTH series armed ").size
    private fun ends(text: String) = SeriesTestSupport.logged("SYNTH series end ").count { it.endsWith(text) }

    @Test
    fun theArmExtraActsOncePerLaunch() {
        val ac = Robolectric.buildActivity(MainActivity::class.java, arm()).setup()
        assertEquals(1, armed())
        assertEquals(1, SeriesTestSupport.alarms(app).scheduledAlarms.size)
        ac.recreate() // a configuration change
        assertEquals("nothing again from the launch's intent", 1, armed())
        // A restore after process death, then a relaunch from Recents with the task's base intent.
        val saved = Bundle()
        ac.pause().saveInstanceState(saved).stop().destroy()
        Robolectric.buildActivity(MainActivity::class.java, arm()).setup(saved).apply { get().finish() }.pause().stop().destroy()
        Robolectric.buildActivity(MainActivity::class.java, arm().addFlags(Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY)).setup()
        assertEquals("nothing from a restore or from Recents", 1, armed())
        assertEquals(0, ends("superseded"))
        // The next am start into the running activity arms again (and supersedes the running series).
        val running = Robolectric.buildActivity(MainActivity::class.java, Intent(app, MainActivity::class.java)).setup()
        running.newIntent(arm())
        assertEquals(2, armed())
        assertEquals(1, ends("superseded"))
        assertEquals(1, SeriesTestSupport.alarms(app).scheduledAlarms.size)
    }

    @Test
    fun theStopExtraStopsTheSeries() {
        val ac = Robolectric.buildActivity(MainActivity::class.java, arm()).setup()
        ac.newIntent(stop())
        assertEquals(1, ends("stopped"))
        assertEquals(0, SeriesTestSupport.alarms(app).scheduledAlarms.size)
        // A series armed after the stop is not stopped by a recreation that still has the stop's intent.
        ac.newIntent(arm())
        assertEquals(2, armed())
        ac.recreate()
        assertEquals(1, ends("stopped"))
        assertEquals("nor re-armed", 2, armed())
        assertEquals(1, SeriesTestSupport.alarms(app).scheduledAlarms.size)
    }
}
