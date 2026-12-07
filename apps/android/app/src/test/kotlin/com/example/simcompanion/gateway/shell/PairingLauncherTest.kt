package com.example.simcompanion.gateway.shell

import android.app.Application
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.gateway.link.LinkTestController.Mode
import com.example.simcompanion.gateway.link.PairingLauncher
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

/**
 * The shell's Pair (D17 step U6): [PairingLauncher] runs `MainActivity.beginPairing`'s sequence, which the plan requires
 * to stay the same in both copies. Step by step over a recording [PairingLauncher.Steps] (a host test cannot make the
 * Keystore-sealed pairing): without the Bluetooth permissions only the error; otherwise the pairing is made first (so
 * the session started next authenticates with it), then an LK1 SESSION start when nothing runs, a restart to SESSION
 * when a running test does not use the pairing's keys (the echo test, a fixture-key session), nothing when the paired
 * session already runs, and the pairing window opens last, in every case; a running session's idle pause ends only
 * from the window's callback, so only once the window is open (main's a9515b7: `MainActivity.beginPairing` passes
 * `GatewayPairing.begin` the same callback), and not when no window opens. On the real controller: the no-permission
 * case, and each step's mapping that a host test can reach (the SESSION start through LinkTestService, the controller's
 * running state and restart rule). PairingLauncherPauseTest runs the whole sequence on the real controller, session and
 * pairing up to the ended pause.
 */
@RunWith(RobolectricTestRunner::class)
class PairingLauncherTest {
    private val app: Application get() = RuntimeEnvironment.getApplication()

    private class Recorder(
        val permissions: Boolean = true,
        override val isRunning: Boolean = false,
        val needsRestart: Boolean = false,
        /** False: the flow refuses Begin (a paired gateway), so no window opens and its callback never runs. */
        val windowOpens: Boolean = true,
    ) : PairingLauncher.Steps {
        val calls = mutableListOf<String>()
        override fun hasPermissions() = permissions
        override fun reportError(reason: String) {
            calls += "error: $reason"
        }
        override fun pairingForUse(): PairingLauncher.Window {
            calls += "pairing"
            return PairingLauncher.Window { opened ->
                calls += "window"
                if (windowOpens) opened()
            }
        }
        override fun sessionNeedsRestartForPairing() = isRunning && needsRestart
        override fun startService(mode: Mode) {
            calls += "start $mode"
        }
        override fun restart(mode: Mode) {
            calls += "restart $mode"
        }
        override fun resumeDiscoveryNow(why: String) {
            calls += "resume: $why"
        }
    }

    private fun run(steps: Recorder): List<String> = steps.also { PairingLauncher.begin(it) }.calls

    @Test
    fun withoutBluetoothPermissionsOnlyTheError() {
        assertEquals(listOf("error: Bluetooth permissions not granted"), run(Recorder(permissions = false)))
        assertEquals(listOf("error: Bluetooth permissions not granted"), run(Recorder(permissions = false, isRunning = true)))
    }

    private val resume = "resume: pairing window opened"

    @Test
    fun nothingRunningStartsAnLk1SessionAndOpensTheWindow() {
        assertEquals(listOf("pairing", "start SESSION", "window", resume), run(Recorder()))
    }

    @Test
    fun aTestWithoutThePairingsKeysIsRestartedAsASession() {
        assertEquals(listOf("pairing", "restart SESSION", "window", resume),
            run(Recorder(isRunning = true, needsRestart = true)))
    }

    @Test
    fun thePairedSessionKeepsRunningAndTheWindowOpens() {
        assertEquals(listOf("pairing", "window", resume), run(Recorder(isRunning = true, needsRestart = false)))
    }

    @Test
    fun aPairThatOpensNoWindowLeavesThePauseAlone() {
        assertEquals(listOf("pairing", "window"), run(Recorder(isRunning = true, windowOpens = false)))
        assertEquals(listOf("pairing", "start SESSION", "window"), run(Recorder(windowOpens = false)))
    }

    private fun newProcess() {
        LinkTestController::class.java.getDeclaredField("instance").apply { isAccessible = true }.set(null, null)
    }

    @Before
    fun setUp() = newProcess()

    @After
    fun tearDown() {
        LinkTestController.get(app).stop()
        newProcess()
    }

    private fun serviceStarts(): List<String?> =
        generateSequence { shadowOf(app).nextStartedService }.map { it.getStringExtra("mode") }.toList()

    @Test
    fun onTheControllerWithoutPermissionsNothingElseHappens() {
        shadowOf(app).denyPermissions(*LinkTestController.REQUIRED_PERMISSIONS)
        val controller = LinkTestController.get(app)
        PairingLauncher.begin(app, controller)
        assertEquals("Bluetooth permissions not granted", controller.state.value.lastError)
        assertNull("no pairing was made", controller.pairing)
        assertFalse(controller.isRunning)
        assertEquals(emptyList<String?>(), serviceStarts())
    }

    @Test
    fun theControllerStepsMapOntoTheController() {
        shadowOf(app).grantPermissions(*LinkTestController.REQUIRED_PERMISSIONS)
        val controller = LinkTestController.get(app)
        val steps = PairingLauncher.ControllerSteps(app, controller)
        assertTrue(steps.hasPermissions())
        assertFalse(steps.isRunning)

        // The SESSION start goes through LinkTestService (its gate allows it here with the debug opt-in, since a host
        // test has no pairing keys).
        controller.allowUnauthenticated = true
        steps.startService(Mode.SESSION)
        assertEquals(listOf<String?>("SESSION"), serviceStarts())

        // A running echo test is the controller's running state; with no pairing there are no keys to restart for.
        assertTrue(controller.start(Mode.ECHO))
        assertTrue(steps.isRunning)
        assertEquals(controller.sessionNeedsRestartForPairing(), steps.sessionNeedsRestartForPairing())

        steps.reportError("a synthetic error")
        assertEquals("a synthetic error", controller.state.value.lastError)
    }
}
