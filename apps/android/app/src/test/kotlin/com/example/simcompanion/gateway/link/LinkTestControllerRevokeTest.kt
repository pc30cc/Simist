package com.example.simcompanion.gateway.link

import android.app.Application
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothGattServer
import android.bluetooth.BluetoothManager
import android.os.HandlerThread
import com.example.simcompanion.gateway.pairing.FakeAndroidKeyStore
import com.example.simcompanion.gateway.pairing.storeSyntheticGatewayTrust
import com.example.simcompanion.protocol.NoiseHandshakeEngine
import com.example.simcompanion.protocol.NoiseKeyring
import com.example.simcompanion.protocol.NoiseMode
import com.example.simcompanion.protocol.PairingState
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf

/**
 * The gateway app's half of Revoke on Unpair (ADR-0007 decision 10 amendment, PROPOSED, awaiting the owner: DECISIONS
 * D20; LINK.md 5.1 "Revoke on Unpair"): Unpair while PAIRED applies SEND_REVOKE (GatewayPairing), which posts the
 * controller's Revoke to the link handler ahead of CLOSE_SESSION's close, and the controller hands it to the running
 * session only when that session authenticates with the stored pairing's keyring, never with other keys (debug fixture
 * keys). The real LinkTestController (its own link thread `sc-gatt`), GatewayLinkSession, GattServerTransport over
 * Robolectric's Bluetooth, and GatewayPairing over the app's KeystoreSealer; only the Keystore provider is the test's
 * [FakeAndroidKeyStore], with a synthetic stored record ([storeSyntheticGatewayTrust]).
 *
 * The secure-session library is not loaded on the JVM, so no session here reaches READY: a central connects and
 * subscribes, and the session waits for its handshake. The driver then sends no Revoke and logs `Revoke not sent: no
 * authenticated READY session`; that line shows the Revoke reached the session, and its place before `session closed by
 * this side` shows it was handled before the close. The driver's sealed send in READY and its order before the Close
 * are LinkDriverTest's. The Unpair button's own wiring (and its confirmation) is not host-tested. Host-tested only
 * (Robolectric).
 */
@RunWith(RobolectricTestRunner::class)
class LinkTestControllerRevokeTest {
    private val app: Application get() = RuntimeEnvironment.getApplication()
    private val adapter: BluetoothAdapter get() = app.getSystemService(BluetoothManager::class.java).adapter

    @Before
    fun setUp() {
        FakeAndroidKeyStore.install()
        noProcess()
        shadowOf(app).grantPermissions(*LinkTestController.REQUIRED_PERMISSIONS)
        shadowOf(adapter).setState(BluetoothAdapter.STATE_ON)
    }

    @After
    fun tearDown() {
        noProcess()
        FakeAndroidKeyStore.uninstall()
    }

    /** LinkTestController is process-wide ([LinkTestController.get]); Robolectric keeps static state between tests. */
    private fun noProcess() {
        LinkTestController::class.java.getDeclaredField("instance").apply { isAccessible = true }.set(null, null)
    }

    private fun LinkTestController.peek(name: String): Any? =
        LinkTestController::class.java.getDeclaredField(name).apply { isAccessible = true }.get(this)

    /** Debug fixture keys that are not the stored pairing's (a stub: it can run no handshake). */
    private object OtherKeys : NoiseKeyring {
        override fun initiatorMode() = NoiseMode.RECONNECT
        override fun newHandshake(mode: NoiseMode, initiator: Boolean, prologue: ByteArray): NoiseHandshakeEngine? = null
        override fun pairingBinding(): ByteArray? = null
    }

    /**
     * The controller's LK1 session, started on its link thread, with a central connected and subscribed (the session waits
     * for message 1, so the driver has a connection to close). [body] runs with it; the session is stopped after.
     */
    private fun withConnectedSession(controller: LinkTestController, body: Running.() -> Unit) {
        val linkThread: HandlerThread
        try {
            assertTrue(controller.start(LinkTestController.Mode.SESSION))
            linkThread = controller.peek("thread") as HandlerThread
            with(Running(controller, linkThread)) {
                linkIdle()
                serviceAdded()
                connectAndSubscribe()
                body()
            }
        } finally {
            val t = controller.peek("thread") as HandlerThread?
            controller.stop()
            t?.join(5_000)
        }
        assertFalse("the link thread ended", linkThread.isAlive)
    }

    private inner class Running(val controller: LinkTestController, linkThread: HandlerThread) {
        private val looper = linkThread.looper
        private val tr by lazy { controller.peek("transport") as GattServerTransport }
        private val server by lazy {
            GattServerTransport::class.java.getDeclaredField("server").apply { isAccessible = true }.get(tr) as BluetoothGattServer
        }
        private val callback by lazy { shadowOf(server).gattServerCallback }

        fun linkIdle() = shadowOf(looper).idle()
        fun log() = controller.state.value.log

        fun serviceAdded() {
            callback.onServiceAdded(BluetoothGatt.GATT_SUCCESS, server.getService(GattServerTransport.SERVICE))
            linkIdle()
        }

        fun connectAndSubscribe() {
            val central = adapter.getRemoteDevice(ByteArray(6)) // a placeholder device, no real address
            shadowOf(server).notifyConnection(central)
            linkIdle()
            val cccd = server.getService(GattServerTransport.SERVICE)
                .getCharacteristic(GattServerTransport.GATEWAY_TO_COMPANION).getDescriptor(GattServerTransport.CCCD)
            callback.onDescriptorWriteRequest(central, 1, cccd, false, true, 0, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE)
            linkIdle()
        }
    }

    private val reachedTheDriver = "LK1 Revoke not sent: no authenticated READY session"
    private val otherKeys = "LK1 Revoke not sent: the running session does not use the stored pairing"
    private val closed = "LK1 session closed by this side"

    @Test
    fun unpairWhilePairedHandsTheRevokeToTheStoredPairingsSessionBeforeItsClose() {
        storeSyntheticGatewayTrust(app, peer = ByteArray(32) { 0x33 }) // paired
        val controller = LinkTestController.get(app) // finds the stored trust: the pairing is made from it
        val pairing = controller.pairing
        assertNotNull("the controller made the pairing from the stored trust", pairing)
        assertEquals(PairingState.PAIRED, pairing!!.ui.value.state)
        withConnectedSession(controller) {
            val start = "start: GATT server, LK1 session, Noise handshake (stored gateway key"
            assertTrue(log().joinToString("\n"), log().any { it.startsWith(start) })
            assertFalse(log().joinToString("\n"), log().contains(closed))

            pairing.unpair()
            linkIdle()
            val lines = log()
            val all = lines.joinToString("\n")
            assertTrue(all, lines.contains("LK1 pairing PAIRED -> REVOKED (SEND_REVOKE, FORGET_PEER, CLOSE_SESSION)"))
            val revoke = lines.indexOf(reachedTheDriver)
            val close = lines.indexOf(closed)
            assertTrue("the Revoke reached the stored pairing's session:\n$all", revoke >= 0)
            assertTrue("CLOSE_SESSION closed it:\n$all", close >= 0)
            assertTrue("the Revoke was handled before the close:\n$all", revoke < close)
            assertFalse(all, lines.contains(otherKeys))
            assertEquals("one Revoke", 1, lines.count { it == reachedTheDriver })
        }
    }

    @Test
    fun unpairHandsNoRevokeToASessionOnOtherKeys() {
        storeSyntheticGatewayTrust(app, peer = ByteArray(32) { 0x33 }) // paired, but the session runs on fixture keys
        val controller = LinkTestController.get(app)
        val pairing = controller.pairing
        assertNotNull(pairing)
        assertEquals(PairingState.PAIRED, pairing!!.ui.value.state)
        controller.useNoise(OtherKeys, "keys (test stub)")
        withConnectedSession(controller) {
            assertTrue(log().joinToString("\n"), log().contains("start: GATT server, LK1 session, Noise handshake (debug fixture keys)"))

            pairing.unpair()
            linkIdle()
            val lines = log()
            val all = lines.joinToString("\n")
            assertTrue(all, lines.contains("LK1 pairing PAIRED -> REVOKED (SEND_REVOKE, FORGET_PEER, CLOSE_SESSION)"))
            assertTrue("the controller kept the Revoke from that session:\n$all", lines.contains(otherKeys))
            assertFalse("the session never got it:\n$all", lines.contains(reachedTheDriver))
            assertTrue("CLOSE_SESSION still closed it:\n$all", lines.contains(closed))
        }
    }
}
