package com.example.simcompanion.gateway

import android.app.Application
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothGattServer
import android.bluetooth.BluetoothManager
import android.content.Intent
import android.os.HandlerThread
import android.os.SystemClock
import com.example.simcompanion.gateway.link.GattServerTransport
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.gateway.pairing.FakeAndroidKeyStore
import com.example.simcompanion.gateway.pairing.storeSyntheticGatewayTrust
import com.example.simcompanion.protocol.LinkFraming
import com.example.simcompanion.protocol.NoiseMode
import com.example.simcompanion.protocol.PairingState
import java.time.Duration
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf

/**
 * The gateway's Pair, from MainActivity to the running session (ADR-0005 amendment 2026-12-06, step 6, PROPOSED; LINK.md
 * 5.1 "Idle restart"): Pair (here the debug launch extra `sc_pairing_open`, which runs the same beginPairing as the
 * button) passes GatewayPairing.begin a callback that, once the window opened, ends the running session's idle pause
 * after a refused handshake (LinkTestController.resumeDiscoveryNow). A Pair that opens no window (a paired gateway: the
 * flow ignores Begin) leaves the pause to run its full 500 ms. The real MainActivity, LinkTestController (its own link
 * thread `sc-gatt`), GatewayLinkSession, GattServerTransport over Robolectric's Bluetooth, and GatewayPairing over the
 * app's KeystoreSealer; only the Keystore provider is the test's [FakeAndroidKeyStore], with a synthetic stored record
 * ([storeSyntheticGatewayTrust]). The refused handshakes never reach the secure-session library (no pin for RECONNECT,
 * no window for PAIRING), which the JVM does not load. The tests run the development debug variant, so BuildConfig.DEBUG
 * is true and the debug-only extra is honoured (as in MainActivityLaunchCommandsTest). Host-tested only (Robolectric).
 */
@RunWith(RobolectricTestRunner::class)
class MainActivityPairTest {
    private val app: Application get() = RuntimeEnvironment.getApplication()
    private val adapter: BluetoothAdapter get() = app.getSystemService(BluetoothManager::class.java).adapter

    @Before
    fun setUp() {
        // The development screens' launch extras and link test: development and lab builds only, never a product
        // channel (D21, D42; the product shell has its own tests).
        assumeTrue(!BuildConfig.PRODUCT)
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

    private fun GattServerTransport.advertisingWanted(): Boolean =
        GattServerTransport::class.java.getDeclaredField("advertisingWanted").apply { isAccessible = true }.get(this) as Boolean

    /**
     * The stored pairing's LK1 session, started by the controller, after one refused handshake [message1] from a central
     * that then leaves: the session is in its 500 ms idle pause. [body] runs with it; the session is stopped after.
     */
    private fun inAnIdlePause(message1: ByteArray, refusal: String, body: Paused.() -> Unit) {
        val controller = LinkTestController.get(app) // finds the stored trust: the pairing is made from it
        assertNotNull("the controller made the pairing from the stored trust", controller.pairing)
        val linkThread: HandlerThread
        try {
            assertTrue(controller.start(LinkTestController.Mode.SESSION))
            linkThread = controller.peek("thread") as HandlerThread
            val paused = Paused(controller, linkThread)
            with(paused) {
                linkIdle()
                val start = "start: GATT server, LK1 session, Noise handshake (stored gateway key"
                assertTrue(log().joinToString("\n"), log().any { it.startsWith(start) })
                serviceAdded()
                assertTrue("the session advertises: ${log()}", tr.advertisingWanted())
                refusedHandshake(message1)
                assertTrue(log().joinToString("\n"), log().contains("LK1 handshake failed: $refusal"))
                assertTrue(log().joinToString("\n"), log().contains("LK1 waiting for a new connection in 500 ms (failure 1 in a row)"))
                assertFalse("paused", tr.advertisingWanted())
                body()
            }
        } finally {
            val t = controller.peek("thread") as HandlerThread?
            controller.stop()
            t?.join(5_000)
        }
        assertFalse("the link thread ended", linkThread.isAlive)
    }

    private inner class Paused(val controller: LinkTestController, linkThread: HandlerThread) {
        private val looper = linkThread.looper
        /** Made on the link thread once the controller started: read after the first [linkIdle]. */
        val tr by lazy { controller.peek("transport") as GattServerTransport }
        private val server by lazy {
            GattServerTransport::class.java.getDeclaredField("server").apply { isAccessible = true }.get(tr) as BluetoothGattServer
        }
        private val callback by lazy { shadowOf(server).gattServerCallback }
        private val central = adapter.getRemoteDevice(ByteArray(6)) // a placeholder device, no real address

        /** The clock when the handshake was refused (the pause started); the activity's launch moves the clock on. */
        var failedAt = 0L
            private set

        /** Milliseconds since the refusal. */
        fun sinceFailure(): Long = SystemClock.uptimeMillis() - failedAt

        fun linkIdle() = shadowOf(looper).idle()
        fun linkIdleFor(ms: Long) = shadowOf(looper).idleFor(Duration.ofMillis(ms))
        fun log() = controller.state.value.log

        fun serviceAdded() {
            callback.onServiceAdded(BluetoothGatt.GATT_SUCCESS, server.getService(GattServerTransport.SERVICE))
            linkIdle()
        }

        /** A central connects, subscribes and writes [message1], which the gateway refuses (no record, the drop); it leaves. */
        fun refusedHandshake(message1: ByteArray) {
            val service = server.getService(GattServerTransport.SERVICE)
            shadowOf(server).notifyConnection(central)
            linkIdle()
            val cccd = service.getCharacteristic(GattServerTransport.GATEWAY_TO_COMPANION).getDescriptor(GattServerTransport.CCCD)
            callback.onDescriptorWriteRequest(central, 1, cccd, false, true, 0, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE)
            linkIdle()
            val toGateway = service.getCharacteristic(GattServerTransport.COMPANION_TO_GATEWAY)
            for (unit in LinkFraming.encode(LinkFraming.Channel.CONTROL, 0, message1, GattServerTransport.DEFAULT_ATT_MTU - 3)) {
                callback.onCharacteristicWriteRequest(central, 1, toGateway, false, false, 0, unit)
            }
            linkIdle()
            failedAt = SystemClock.uptimeMillis()
            shadowOf(server).notifyDisconnection(central)
            linkIdle()
            serviceAdded() // the drop's service change: registered again
        }

        /** The person at the gateway taps Pair (the same beginPairing as the button). */
        fun pair() {
            val launch = Intent(app, MainActivity::class.java).putExtra(MainActivity.EXTRA_PAIRING_OPEN, true)
            Robolectric.buildActivity(MainActivity::class.java, launch).setup()
            linkIdle()
        }

        fun pauseEndedLines() = log().filter { it.startsWith("LK1 idle pause ended") }
    }

    /** A KK message 1 from an iPhone that still pins this gateway: the mode byte, then bytes the gateway never reads. */
    private val reconnectMessage1 = byteArrayOf(NoiseMode.RECONNECT.wire.toByte()) + ByteArray(48) { 0x55 }

    /** A PAIRING message 1 with no window open: refused before any key is read. */
    private val pairingMessage1 = byteArrayOf(NoiseMode.PAIRING.wire.toByte()) + ByteArray(48) { 0x55 }

    @Test
    fun pairEndsTheRunningSessionsIdlePauseOnceTheWindowIsOpen() {
        storeSyntheticGatewayTrust(app, peer = null) // unpaired: the iPhone that still pins this gateway is refused
        inAnIdlePause(reconnectMessage1, "cannot run RECONNECT") {
            assertEquals(emptyList<String>(), pauseEndedLines())
            pair()
            assertEquals(PairingState.PENDING_LOCAL_CONSENT, controller.pairing!!.ui.value.state)
            assertNotNull("the window is open", controller.pairing!!.ui.value.qrText)
            assertEquals(listOf("LK1 idle pause ended (pairing window opened) after 1 failure(s) in a row"), pauseEndedLines())
            assertTrue("within the 500 ms pause: ${sinceFailure()} ms", sinceFailure() < 500)
            assertTrue("advertising again at once, not 500 ms after the failure", tr.advertisingWanted())
        }
    }

    @Test
    fun aPairThatOpensNoWindowLeavesThePauseToRunOut() {
        storeSyntheticGatewayTrust(app, peer = ByteArray(32) { 0x33 }) // paired: the flow ignores Begin
        inAnIdlePause(pairingMessage1, "cannot run PAIRING: no pairing window") {
            pair()
            assertEquals(PairingState.PAIRED, controller.pairing!!.ui.value.state)
            assertNull("no window, no QR", controller.pairing!!.ui.value.qrText)
            assertTrue(log().joinToString("\n"), log().contains("LK1 pairing: Begin ignored in PAIRED"))
            assertEquals(emptyList<String>(), pauseEndedLines())
            linkIdleFor(499 - sinceFailure())
            assertFalse("the pause runs its full 500 ms: ${log()}", tr.advertisingWanted())
            linkIdleFor(1)
            assertTrue("advertising again at the pause's end", tr.advertisingWanted())
            assertEquals(emptyList<String>(), pauseEndedLines())
        }
    }
}
