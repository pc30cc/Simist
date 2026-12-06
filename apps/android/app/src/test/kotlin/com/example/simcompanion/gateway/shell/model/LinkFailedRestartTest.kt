package com.example.simcompanion.gateway.shell.model

import android.app.Application
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothManager
import android.os.Looper
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.gateway.link.LinkTestController.Mode
import com.example.simcompanion.gateway.link.LinkTestController.Phase
import com.example.simcompanion.protocol.PairingState
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf

/**
 * The Home hero's action after a failed start (D17 preview, D21; review finding U5-R3), on the real process-wide
 * [LinkTestController]: a start whose GATT server cannot open leaves the controller FAILED and still holding its link
 * thread, so a plain start (what `LinkTestService.start` runs in `onStartCommand`) returns early and changes nothing,
 * while [LinkTestController.restart] (what [GatewayStatus.Action.RESTART_LINK] stands for) stops and really starts again.
 *
 * Host only (Robolectric): the start fails here because the adapter is off when it runs, then Bluetooth is turned on.
 * A host test cannot make a Keystore-sealed pairing, so the session runs with the debug opt-in instead of the stored
 * pairing's keys; the controller's start and restart path is the same. Nothing here has run on a phone.
 */
@RunWith(RobolectricTestRunner::class)
class LinkFailedRestartTest {
    private val app: Application get() = RuntimeEnvironment.getApplication()
    private val adapter: BluetoothAdapter get() = app.getSystemService(BluetoothManager::class.java).adapter
    private lateinit var controller: LinkTestController

    /** The controller is process-wide, and Robolectric keeps static state between tests (as LinkTestControllerStartTest). */
    private fun newProcess() {
        LinkTestController::class.java.getDeclaredField("instance").apply { isAccessible = true }.set(null, null)
    }

    @Before
    fun setUp() {
        newProcess()
        shadowOf(app).grantPermissions(*LinkTestController.REQUIRED_PERMISSIONS)
        controller = LinkTestController.get(app)
        controller.pairingStateForStart = { null }
        controller.allowUnauthenticated = true // a debug build's opt-in: no Keystore pairing on the host
    }

    @After
    fun tearDown() {
        val running = controller.isRunning
        controller.stop()
        // The link thread closes the transport before the next test makes a new controller.
        if (running) waitFor("the stop") { controller.state.value.phase == Phase.STOPPED }
        newProcess()
    }

    private val startLines: Int get() = controller.state.value.log.count { it.startsWith("start: GATT server") }

    /** The link thread is a real thread; the main looper (where restart's start runs) is idled while waiting. */
    private fun waitFor(what: String, condition: () -> Boolean) {
        val until = System.currentTimeMillis() + 10_000
        while (!condition()) {
            assertTrue("timed out waiting for $what: ${controller.state.value.log}", System.currentTimeMillis() < until)
            shadowOf(Looper.getMainLooper()).idle()
            Thread.sleep(5)
        }
    }

    private fun status(): GatewayStatus = GatewayStatus.of(
        GatewayStatus.Inputs(
            bluetoothPermissions = controller.hasPermissions(),
            bluetoothOn = adapter.isEnabled,
            pairing = PairingState.PAIRED,
            verifying = false,
            link = controller.state.value,
        ),
    )

    @Test
    fun aFailedStartIsRestartedByItsActionAndNotByAPlainStart() {
        shadowOf(adapter).setState(BluetoothAdapter.STATE_OFF)
        assertTrue(controller.start(Mode.SESSION))
        waitFor("the failed start") { controller.state.value.phase == Phase.FAILED }
        assertTrue("a failed start keeps its link thread", controller.isRunning)
        assertEquals(1, startLines)

        // Bluetooth comes back: the hero no longer says Bluetooth is off; it says the link did not start, and offers a
        // restart, not "Turn on link".
        shadowOf(adapter).setState(BluetoothAdapter.STATE_ON)
        assertEquals(GatewayStatus.LINK_FAILED, status())
        assertEquals(GatewayStatus.Action.RESTART_LINK, status().action)

        // What TURN_ON_LINK's LinkTestService.start would do (onStartCommand calls start): true, and nothing happens.
        assertTrue(controller.start(Mode.SESSION))
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals("a plain start does not start again", 1, startLines)
        assertEquals(Phase.FAILED, controller.state.value.phase)
        assertEquals(GatewayStatus.LINK_FAILED, status())

        // What RESTART_LINK does: stop, then start; the new start opens the GATT server now that Bluetooth is on.
        controller.restart(Mode.SESSION)
        waitFor("the second start") { startLines == 2 }
        assertTrue(controller.state.value.log.toString(), controller.state.value.log.contains("stopped"))
        waitFor("the second start's transport") { controller.state.value.phase != Phase.STOPPED }
        assertTrue("the link thread runs again", controller.isRunning)
        assertTrue("${controller.state.value}", controller.state.value.phase != Phase.FAILED)
        assertTrue("no longer the failed status: ${status()}", status() != GatewayStatus.LINK_FAILED)
    }
}
