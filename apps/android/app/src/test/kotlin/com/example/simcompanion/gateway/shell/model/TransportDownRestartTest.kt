package com.example.simcompanion.gateway.shell.model

import android.app.Application
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothManager
import android.content.Intent
import android.os.Handler
import android.os.Looper
import com.example.simcompanion.gateway.link.GattServerTransport
import com.example.simcompanion.gateway.link.GattServerTransportAdapterPowerTest
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.gateway.link.LinkTestController.Auth
import com.example.simcompanion.gateway.link.LinkTestController.Mode
import com.example.simcompanion.gateway.link.LinkTestController.Phase
import com.example.simcompanion.protocol.PairingState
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
import org.robolectric.annotation.Config
import java.time.Duration

/**
 * Review AND-R3-1, on the real process-wide [LinkTestController] and its real [GattServerTransport]: a paired session
 * that already advertised, whose Bluetooth goes off and on and whose GATT server then cannot be opened again (all four
 * tries refused), stays in phase ADVERTISING; the transport's error names Stop/Start as the only recovery. The Home hero
 * must then offer that restart ([GatewayStatus.LINK_FAILED], [GatewayStatus.Action.RESTART_LINK]) instead of "Waiting for
 * your iPhone / The link is on" with no action, and the restart must clear it.
 *
 * Host only (Robolectric; the refused opens are scripted by [GattServerTransportAdapterPowerTest.ScriptedManager]).
 * Robolectric's advertiser reports no start, so the platform's "advertising started" is given to the controller's
 * transport listener directly. A host test cannot make a Keystore-sealed pairing, so the session runs with the debug
 * opt-in instead of the stored pairing's keys, as in LinkFailedRestartTest, and the hero's status reads it as the stored
 * pairing's session ([status]). Nothing here has run on a phone.
 */
@RunWith(RobolectricTestRunner::class)
@Config(shadows = [GattServerTransportAdapterPowerTest.ScriptedManager::class])
class TransportDownRestartTest {
    private val app: Application get() = RuntimeEnvironment.getApplication()
    private val adapter: BluetoothAdapter get() = app.getSystemService(BluetoothManager::class.java).adapter
    private lateinit var controller: LinkTestController

    private fun newProcess() {
        LinkTestController::class.java.getDeclaredField("instance").apply { isAccessible = true }.set(null, null)
    }

    @Before
    fun setUp() {
        newProcess()
        shadowOf(app).grantPermissions(*LinkTestController.REQUIRED_PERMISSIONS)
        shadowOf(adapter).setState(BluetoothAdapter.STATE_ON)
        controller = LinkTestController.get(app)
        controller.pairingStateForStart = { null }
        controller.allowUnauthenticated = true // a debug build's opt-in: no Keystore pairing on the host
    }

    @After
    fun tearDown() {
        GattServerTransportAdapterPowerTest.ScriptedManager.onOpen = null
        val running = controller.isRunning
        controller.stop()
        if (running) waitFor("the stop") { controller.state.value.phase == Phase.STOPPED }
        newProcess()
    }

    private val startLines: Int get() = controller.state.value.log.count { it.startsWith("start: GATT server") }

    /** The link thread is a real thread; the clock moves on so that its delayed tries come due. */
    private fun waitFor(what: String, condition: () -> Boolean) {
        val until = System.currentTimeMillis() + 20_000
        while (!condition()) {
            assertTrue("timed out waiting for $what: ${controller.state.value.log}", System.currentTimeMillis() < until)
            shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(250))
            Thread.sleep(5)
        }
    }

    private fun <T> field(owner: Any, name: String): T? {
        @Suppress("UNCHECKED_CAST")
        return owner.javaClass.getDeclaredField(name).apply { isAccessible = true }.get(owner) as T?
    }

    private fun transport(): GattServerTransport? = field(controller, "transport")

    /** Runs [block] on the controller's link thread, where every transport event is delivered. */
    private fun onLinkThread(block: () -> Unit) {
        val h: Handler = field(controller, "handler")!!
        h.post(block)
    }

    private fun adapterState(state: Int) {
        shadowOf(adapter).setState(state)
        app.sendBroadcast(Intent(BluetoothAdapter.ACTION_STATE_CHANGED).putExtra(BluetoothAdapter.EXTRA_STATE, state))
    }

    /**
     * The hero's status for the controller's state, read as the stored pairing's session: the host session runs with the
     * debug opt-in (no Keystore pairing on the host), which the hero would call a development test.
     */
    private fun status(): GatewayStatus = GatewayStatus.of(
        GatewayStatus.Inputs(
            bluetoothPermissions = controller.hasPermissions(),
            bluetoothOn = adapter.isEnabled,
            pairing = PairingState.PAIRED,
            verifying = false,
            link = controller.state.value.also { assertEquals(Auth.NONE, it.auth) }.copy(auth = Auth.NOISE_PAIRED_KEYS),
        ),
    )

    @Test
    fun aSessionWhoseServerCannotReopenAfterBluetoothCameBackOffersTheRestart() {
        assertTrue(controller.start(Mode.SESSION))
        waitFor("the transport") { transport() != null }
        // The platform reports advertising started (Robolectric's advertiser reports nothing): the session advertises.
        val listener: GattServerTransport.Listener = field(controller, "listener")!!
        onLinkThread { listener.onAdvertising(true, null) }
        waitFor("advertising") { controller.state.value.phase == Phase.ADVERTISING }
        assertEquals("a running session not READY yet waits", GatewayStatus.WAITING, status())

        // Bluetooth goes off, then on, and the GATT server cannot be opened on any of the four tries.
        adapterState(BluetoothAdapter.STATE_OFF)
        waitFor("adapter off") { controller.state.value.log.any { it.startsWith("adapter off: link lost") } }
        var opens = 0
        GattServerTransportAdapterPowerTest.ScriptedManager.onOpen = { opens++; false }
        adapterState(BluetoothAdapter.STATE_ON)
        waitFor("the last try") { controller.state.value.transportDown }
        assertEquals(4, opens)
        val s = controller.state.value
        assertEquals("the phase stays where it was (only a STARTING start becomes FAILED)", Phase.ADVERTISING, s.phase)
        assertTrue("${s.lastError}", s.lastError!!.endsWith("Stop/Start is the manual recovery"))
        assertTrue(controller.isRunning)

        // The hero no longer says "The link is on": it offers the restart (stop, then start).
        assertEquals(GatewayStatus.LINK_FAILED, status())
        assertEquals(GatewayStatus.Action.RESTART_LINK, status().action)

        // What TURN_ON_LINK would do changes nothing (the link thread is held).
        assertTrue(controller.start(Mode.SESSION))
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(1, startLines)

        // RESTART_LINK: stop, then start; the new start opens a server and begins without the flag.
        GattServerTransportAdapterPowerTest.ScriptedManager.onOpen = null
        controller.restart(Mode.SESSION)
        waitFor("the second start") { startLines == 2 }
        waitFor("the second start's transport") { controller.state.value.phase != Phase.STOPPED && transport() != null }
        assertFalse(controller.state.value.transportDown)
        assertTrue("no longer the failed status: ${status()}", status() != GatewayStatus.LINK_FAILED)
    }

    @Test
    fun theNextAdapterCycleClearsTheFlagWhenItsTriesBegin() {
        assertTrue(controller.start(Mode.SESSION))
        waitFor("the transport") { transport() != null }
        val listener: GattServerTransport.Listener = field(controller, "listener")!!
        onLinkThread { listener.onAdvertising(true, null) }
        waitFor("advertising") { controller.state.value.phase == Phase.ADVERTISING }
        adapterState(BluetoothAdapter.STATE_OFF)
        waitFor("adapter off") { controller.state.value.log.any { it.startsWith("adapter off: link lost") } }
        GattServerTransportAdapterPowerTest.ScriptedManager.onOpen = { false }
        adapterState(BluetoothAdapter.STATE_ON)
        waitFor("the last try") { controller.state.value.transportDown }

        // Bluetooth off and on once more, and this time the server opens: the transport serves again, no restart needed.
        GattServerTransportAdapterPowerTest.ScriptedManager.onOpen = null
        adapterState(BluetoothAdapter.STATE_OFF)
        adapterState(BluetoothAdapter.STATE_ON)
        waitFor("the server opened again") { controller.state.value.log.last() == "adapter on: GATT server opened again" }
        assertFalse(controller.state.value.transportDown)
        assertEquals(GatewayStatus.WAITING, status())
    }
}
