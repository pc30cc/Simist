package com.example.simcompanion.gateway.link

import android.app.Application
import android.content.Intent
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment

/**
 * BAT-1 (docs/lab/BAT-1-design.md 3.5, 4.2): the controller hands each line it logs to the debug run once, after
 * logging it, whichever path logged it (a note from outside, the controller's own lines, an error). The run here is a
 * fake; DebugSyntheticRunTest (src/testDebug) covers the debug build's own run.
 */
@RunWith(RobolectricTestRunner::class)
class LinkTestControllerTapTest {
    private class FakeRun : SyntheticRun {
        val lines = mutableListOf<String>()
        override fun onLogLine(line: String) {
            lines += line
        }
        override fun onLaunch(intent: Intent) = Unit
    }

    private val app: Application get() = RuntimeEnvironment.getApplication()

    private fun newProcess() {
        LinkTestController::class.java.getDeclaredField("instance").apply { isAccessible = true }.set(null, null)
    }

    @Before
    fun setUp() = newProcess()

    @After
    fun tearDown() = newProcess()

    @Test
    fun logPassesEachLineToTheRunOnce() {
        val controller = LinkTestController.get(app)
        val run = FakeRun()
        controller.syntheticRun = run
        controller.note("LK1 state READY")
        controller.reportError("Bluetooth permissions not granted")
        controller.sendSyntheticEvents(1) // no session: the controller's own refusal line
        assertEquals(
            listOf("LK1 state READY", "error: Bluetooth permissions not granted", "SYNTH refused: no LK1 session running"),
            run.lines,
        )
        // The same lines, in the same order, as the screen's log: nothing is added, dropped or changed for the run.
        assertEquals(run.lines, controller.state.value.log.takeLast(3))
    }

    @Test
    fun withoutARunTheControllerLogsAsBefore() {
        val controller = LinkTestController.get(app)
        controller.syntheticRun = null // a release build
        controller.note("LK1 state READY")
        assertEquals("LK1 state READY", controller.state.value.log.last())
    }
}
