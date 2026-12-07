package com.example.simcompanion.gateway.link

import android.app.Application
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothGattServer
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothStatusCodes
import android.os.Handler
import com.example.simcompanion.gateway.BuildConfig
import com.example.simcompanion.gateway.link.LinkTestController.Mode
import com.example.simcompanion.protocol.LinkPolicy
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
import org.robolectric.annotation.Implementation
import org.robolectric.annotation.Implements
import org.robolectric.shadows.ShadowBluetoothGattServer
import org.robolectric.shadows.ShadowLog

/**
 * LinkTestController's forwarding of its GATT server's central events to the LK1 session (EV-B04-BG-3 F12 option B;
 * LINK.md 5.1 "Gateway link up"), the path a device takes: the platform's callbacks reach the controller's real
 * [GattServerTransport] (Robolectric's GATT server), which calls the controller's listener on the link thread, which
 * calls the session. GatewayLinkSessionTest calls the session directly. Without the forwarding of the central's
 * connection the gateway tells link up only at the subscription again: a central that connects during the back-off
 * starts no attempt until it subscribes, and one that goes before subscribing is no failed connect.
 *
 * The session runs without authentication (the debug build's opt-in, no keys): nothing here needs a handshake. The
 * controller's lines are read from the log (Robolectric keeps all of them; the screen keeps only the last 60).
 */
@RunWith(RobolectricTestRunner::class)
@Config(shadows = [LinkTestControllerLinkUpTest.AcceptingServer::class])
class LinkTestControllerLinkUpTest {
    /**
     * Robolectric's server, but a notification is accepted (the framework's own call has no Bluetooth service here and
     * returns an error, which the transport reports as a transport error). Its sent callback never comes, so the
     * session's first record stays the only one in flight; nothing here reads it.
     */
    @Implements(BluetoothGattServer::class)
    class AcceptingServer : ShadowBluetoothGattServer() {
        @Implementation
        fun notifyCharacteristicChanged(
            device: BluetoothDevice,
            characteristic: BluetoothGattCharacteristic,
            confirm: Boolean,
            value: ByteArray,
        ): Int = BluetoothStatusCodes.SUCCESS
    }

    private val app: Application get() = RuntimeEnvironment.getApplication()
    private val adapter: BluetoothAdapter get() = app.getSystemService(BluetoothManager::class.java).adapter
    private lateinit var controller: LinkTestController

    /** The controller is process-wide, and Robolectric keeps static state between tests. */
    private fun newProcess() {
        LinkTestController::class.java.getDeclaredField("instance").apply { isAccessible = true }.set(null, null)
    }

    @Before
    fun setUp() {
        newProcess()
        shadowOf(app).grantPermissions(*LinkTestController.REQUIRED_PERMISSIONS)
        shadowOf(adapter).setState(BluetoothAdapter.STATE_ON)
        controller = LinkTestController.get(app)
        assertTrue("the development debug variant", BuildConfig.DEBUG)
    }

    @After
    fun tearDown() {
        controller.stop()
        newProcess()
    }

    // The controller keeps its link thread and transport private; the test reads them (no seam in production code).
    private fun <T> Any.peek(type: Class<*>, name: String): T {
        @Suppress("UNCHECKED_CAST")
        return type.getDeclaredField(name).apply { isAccessible = true }.get(this) as T
    }

    private fun linkHandler(): Handler = controller.peek(LinkTestController::class.java, "handler")

    private fun server(): BluetoothGattServer =
        controller.peek<GattServerTransport>(LinkTestController::class.java, "transport")
            .peek(GattServerTransport::class.java, "server")

    /** Runs what the link thread has queued now (the transport re-posts every platform callback there). */
    private fun idleLink() = shadowOf(linkHandler().looper).idle()

    /** Every line the controller logged, in order. */
    private fun lines(): List<String> = ShadowLog.getLogsForTag(LinkTestController.TAG).map { it.msg }

    private fun linesSince(from: Int): List<String> = lines().drop(from)

    private fun connect(server: BluetoothGattServer, central: BluetoothDevice) {
        shadowOf(server).notifyConnection(central)
        idleLink()
    }

    private fun subscribe(server: BluetoothGattServer, central: BluetoothDevice) {
        val cccd = server.getService(GattServerTransport.SERVICE)
            .getCharacteristic(GattServerTransport.GATEWAY_TO_COMPANION).getDescriptor(GattServerTransport.CCCD)
        shadowOf(server).gattServerCallback.onDescriptorWriteRequest(
            central, 1, cccd, false, true, 0, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE,
        )
        idleLink()
    }

    private fun disconnect(server: BluetoothGattServer, central: BluetoothDevice) {
        shadowOf(server).notifyDisconnection(central)
        idleLink()
    }

    /**
     * A started session whose first central connected, subscribed and went: the driver is in RECONNECTING, in the
     * back-off of attempt 1 (its timer not yet run). Returns the server and the central.
     */
    private fun sessionInTheBackOff(): Pair<BluetoothGattServer, BluetoothDevice> {
        controller.pairingStateForStart = { null }
        controller.allowUnauthenticated = true // the debug build's opt-in: no keys are needed
        assertTrue(controller.start(Mode.SESSION))
        idleLink()
        val server = server()
        val service = server.getService(GattServerTransport.SERVICE)
        shadowOf(server).gattServerCallback.onServiceAdded(BluetoothGatt.GATT_SUCCESS, service)
        idleLink()
        val central = adapter.getRemoteDevice(ByteArray(6)) // a placeholder device, no real address
        connect(server, central)
        subscribe(server, central)
        disconnect(server, central)
        assertTrue(lines().toString(), lines().any { it.startsWith("LK1 reconnect attempt 1/6 in ") })
        assertEquals(lines().toString(), "LK1 state RECONNECTING", lines().last())
        return server to central
    }

    @Test
    fun aCentralsConnectionDuringTheBackOffIsLinkUpBeforeItSubscribes() {
        val (server, central) = sessionInTheBackOff()
        val from = lines().size
        connect(server, central)
        val connected = linesSince(from)
        val at = connected.indexOf("central connected (connection 2)")
        assertTrue(connected.toString(), at >= 0)
        // The driver hears the connection at once: the attempt starts now and its limit counts from the connection.
        assertEquals(
            connected.toString(),
            listOf(
                "LK1 reconnect attempt 1: central connected during the back-off, the attempt starts now",
                "LK1 central connected: it must subscribe within ${LinkPolicy.GATT_SETUP_TIMEOUT_MS} ms",
            ),
            connected.drop(at + 1),
        )
        // Its subscription is taken by that attempt, not closed in the back-off.
        val subscribedFrom = lines().size
        subscribe(server, central)
        val subscribed = linesSince(subscribedFrom)
        assertTrue(subscribed.toString(), subscribed.first().startsWith("notifications enabled ("))
        assertTrue(subscribed.toString(), "LK1 state AUTHENTICATING" in subscribed)
        assertFalse(subscribed.toString(), subscribed.any { "closed" in it })
    }

    @Test
    fun aCentralThatGoesBeforeSubscribingIsAFailedConnect() {
        val (server, central) = sessionInTheBackOff()
        connect(server, central)
        val from = lines().size
        disconnect(server, central)
        val gone = linesSince(from)
        assertEquals(
            gone.toString(),
            listOf("central disconnected", "LK1 reconnect attempt 1: the central disconnected before subscribing"),
            gone.take(2),
        )
        assertTrue(gone.toString(), gone.any { it.startsWith("LK1 reconnect attempt 2/6 in ") })
    }
}
