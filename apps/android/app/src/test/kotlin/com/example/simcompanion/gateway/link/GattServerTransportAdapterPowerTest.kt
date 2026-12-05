package com.example.simcompanion.gateway.link

import android.app.Application
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattServer
import android.bluetooth.BluetoothGattServerCallback
import android.bluetooth.BluetoothGattService
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.le.AdvertiseCallback
import android.bluetooth.le.AdvertiseData
import android.bluetooth.le.AdvertiseSettings
import android.bluetooth.le.BluetoothLeAdvertiser
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import com.example.simcompanion.gateway.link.GattServerTransport.AdapterStep
import java.time.Duration
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertNull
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
import org.robolectric.annotation.RealObject
import org.robolectric.shadows.ShadowBluetoothGattServer
import org.robolectric.shadows.ShadowBluetoothLeAdvertiser
import org.robolectric.shadows.ShadowBluetoothManager
import org.robolectric.util.reflector.Direct
import org.robolectric.util.reflector.ForType
import org.robolectric.util.reflector.Reflector.reflector

/**
 * The gateway's own Bluetooth adapter going off and on (device run 20261205-125741 B4): before this, the transport heard
 * nothing at off, kept its dead GATT server and central, ran resetService on the dead server at the next send, and never
 * advertised again after Bluetooth came back; only Stop/Start recovered it. Host tests only (Robolectric): none of this
 * has run on the phones yet.
 */
@RunWith(RobolectricTestRunner::class)
@Config(shadows = [GattServerTransportAdapterPowerTest.ScriptedManager::class, GattServerTransportAdapterPowerTest.ScriptedServer::class, GattServerTransportAdapterPowerTest.ScriptedAdvertiser::class])
class GattServerTransportAdapterPowerTest {
    /** Robolectric's manager, but [onOpen] runs at each openGattServer first; false makes it return null. */
    @Implements(BluetoothManager::class)
    class ScriptedManager : ShadowBluetoothManager() {
        companion object {
            var onOpen: (() -> Boolean)? = null
        }

        @Implementation
        override fun openGattServer(context: Context?, callback: BluetoothGattServerCallback?, transport: Int): BluetoothGattServer? =
            if (onOpen?.invoke() == false) null else super.openGattServer(context, callback, transport)

        @Implementation
        override fun openGattServer(context: Context?, callback: BluetoothGattServerCallback?, transport: Int, eattSupport: Boolean): BluetoothGattServer? =
            if (onOpen?.invoke() == false) null else super.openGattServer(context, callback, transport, eattSupport)
    }

    /** Robolectric's server, but addService is refused [refuseAddService] times (each such server is kept in [refused]). */
    @Implements(BluetoothGattServer::class)
    class ScriptedServer : ShadowBluetoothGattServer() {
        companion object {
            var refuseAddService = 0
            val refused = mutableListOf<ScriptedServer>()
        }

        @Implementation
        override fun addService(service: BluetoothGattService?): Boolean {
            if (refuseAddService > 0) {
                refuseAddService--
                refused += this
                return false
            }
            return super.addService(service)
        }
    }

    /**
     * Robolectric's advertiser, but startAdvertising throws while [throwOnStart] (the adapter left ON in between).
     * Otherwise the framework's own BluetoothLeAdvertiser.startAdvertising runs, then Robolectric's recorder, as without
     * this shadow: a callback still registered with the platform is refused with ADVERTISE_FAILED_ALREADY_STARTED
     * ([theFrameworkAdvertiserRunsUnlessARefusalIsScripted]). ShadowBluetoothLeAdvertiser.startAdvertising only records
     * (a filter, not an implementation), so an override that just called super skipped the framework in every test here.
     */
    @Implements(BluetoothLeAdvertiser::class)
    class ScriptedAdvertiser : ShadowBluetoothLeAdvertiser() {
        companion object {
            var throwOnStart = false
        }

        @RealObject
        private lateinit var realAdvertiser: BluetoothLeAdvertiser

        @Implementation
        override fun startAdvertising(settings: AdvertiseSettings?, data: AdvertiseData?, callback: AdvertiseCallback?) {
            if (throwOnStart) throw IllegalStateException("BT Adapter is not turned ON")
            reflector(Framework::class.java, realAdvertiser).startAdvertising(settings, data, callback)
            super.startAdvertising(settings, data, callback)
        }

        /** The framework's own method, past this shadow. */
        @ForType(BluetoothLeAdvertiser::class)
        interface Framework {
            @Direct
            fun startAdvertising(settings: AdvertiseSettings?, data: AdvertiseData?, callback: AdvertiseCallback?)
        }
    }

    private val app: Application get() = RuntimeEnvironment.getApplication()
    private val adapter: BluetoothAdapter get() = app.getSystemService(BluetoothManager::class.java).adapter

    private class Recorder : GattServerTransport.Listener {
        val lines = mutableListOf<String>()
        override fun onAdvertising(active: Boolean, errorCode: Int?) { if (errorCode != null) lines += "advertising failed $errorCode" }
        override fun onCentralConnected() { lines += "central connected" }
        override fun onSubscribed(enabled: Boolean) { lines += "subscribed $enabled" }
        override fun onMtu(mtu: Int) {}
        override fun onCentralDisconnected() { lines += "central disconnected" }
        override fun onTransportError(reason: String) { lines += "error: $reason" }
        override fun onNote(line: String) { if (!line.contains("hold the link")) lines += line }
    }

    @Before
    fun bluetoothOn() {
        shadowOf(app).grantPermissions(*LinkTestController.REQUIRED_PERMISSIONS)
        shadowOf(adapter).setState(BluetoothAdapter.STATE_ON)
    }

    @After
    fun unscript() {
        ScriptedManager.onOpen = null
        ScriptedServer.refuseAddService = 0
        ScriptedServer.refused.clear()
        ScriptedAdvertiser.throwOnStart = false
    }

    private fun idle() = shadowOf(Looper.getMainLooper()).idle()

    private fun idleFor(ms: Long) = shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(ms))

    /** The adapter changes state and the broadcast is sent, but not yet delivered (it waits on the main looper). */
    private fun adapterStateQueued(state: Int) {
        shadowOf(adapter).setState(state)
        app.sendBroadcast(Intent(BluetoothAdapter.ACTION_STATE_CHANGED).putExtra(BluetoothAdapter.EXTRA_STATE, state))
    }

    private fun followsTheAdapter(): Boolean =
        shadowOf(app).hasReceiverForIntent(Intent(BluetoothAdapter.ACTION_STATE_CHANGED))

    /** The adapter changes state and the system tells every registered receiver. */
    private fun adapterState(state: Int) {
        shadowOf(adapter).setState(state)
        app.sendBroadcast(Intent(BluetoothAdapter.ACTION_STATE_CHANGED).putExtra(BluetoothAdapter.EXTRA_STATE, state))
        idle()
    }

    // The transport keeps its server and advertising flag private; the test reads them (no seam in production code).
    private fun GattServerTransport.peek(name: String): Any? =
        GattServerTransport::class.java.getDeclaredField(name).apply { isAccessible = true }.get(this)

    private fun GattServerTransport.server(): BluetoothGattServer? = peek("server") as BluetoothGattServer?
    private fun GattServerTransport.advertisingAsked(): Boolean = peek("advertising") as Boolean
    private fun GattServerTransport.central(): Any? = peek("central")

    /** The platform reports the LK1 service registered on [server]. */
    private fun serviceAdded(server: BluetoothGattServer) {
        shadowOf(server).gattServerCallback.onServiceAdded(BluetoothGatt.GATT_SUCCESS, server.getService(GattServerTransport.SERVICE))
        idle()
    }

    private fun started(rec: Recorder, autoAdvertise: Boolean): GattServerTransport {
        val tr = GattServerTransport(app, Handler(Looper.getMainLooper()), rec, autoAdvertise = autoAdvertise)
        assertTrue(tr.start(LinkTestController.discoveryInfo()))
        serviceAdded(tr.server()!!)
        return tr
    }

    @Test
    fun decisionGoesDownOnceAndComesUpOnce() {
        val on = BluetoothAdapter.STATE_ON
        val off = BluetoothAdapter.STATE_OFF
        val turningOff = BluetoothAdapter.STATE_TURNING_OFF
        val turningOn = BluetoothAdapter.STATE_TURNING_ON
        assertEquals(AdapterStep.GO_DOWN, GattServerTransport.adapterStep(turningOff, bluetoothOn = true, closed = false))
        assertEquals(AdapterStep.GO_DOWN, GattServerTransport.adapterStep(off, bluetoothOn = true, closed = false))
        assertEquals(AdapterStep.IGNORE, GattServerTransport.adapterStep(off, bluetoothOn = false, closed = false)) // OFF after TURNING_OFF
        assertEquals(AdapterStep.IGNORE, GattServerTransport.adapterStep(turningOn, bluetoothOn = false, closed = false))
        assertEquals(AdapterStep.COME_UP, GattServerTransport.adapterStep(on, bluetoothOn = false, closed = false))
        assertEquals(AdapterStep.IGNORE, GattServerTransport.adapterStep(on, bluetoothOn = true, closed = false))
        assertEquals(AdapterStep.IGNORE, GattServerTransport.adapterStep(BluetoothAdapter.ERROR, bluetoothOn = true, closed = false))
        for (state in listOf(on, off, turningOff, turningOn)) {
            for (bluetoothOn in listOf(true, false)) {
                assertEquals(AdapterStep.IGNORE, GattServerTransport.adapterStep(state, bluetoothOn, closed = true))
            }
        }
    }

    @Test
    fun adapterOffWithACentralDropsItAtOnceAndAdapterOnServesAgain() {
        val rec = Recorder()
        val tr = started(rec, autoAdvertise = false)
        tr.setAdvertising(true) // the LK1 driver's discovery
        assertTrue(tr.advertisingAsked())
        val first = tr.server()!!
        val central = adapter.getRemoteDevice(ByteArray(6)) // a placeholder device, no real address
        shadowOf(first).notifyConnection(central)
        idle()
        assertEquals(listOf("central connected"), rec.lines)
        assertFalse("no advertising while a central is connected", tr.advertisingAsked())

        adapterState(BluetoothAdapter.STATE_TURNING_OFF)
        assertEquals(
            listOf("central connected", "adapter off: link lost, GATT server closed (central=yes)", "central disconnected"),
            rec.lines,
        )
        assertTrue(shadowOf(first).isClosed)
        assertNull(tr.server())
        adapterState(BluetoothAdapter.STATE_OFF)
        assertEquals("OFF after TURNING_OFF changes nothing", 3, rec.lines.size)

        // While off: the driver's requests are recorded, nothing is asked of the platform, and dropping the central (the
        // driver's closeConnection) finds none, so resetService never runs on the dead server.
        tr.setAdvertising(false)
        tr.setAdvertising(true)
        tr.disconnectCentral()
        assertFalse(tr.advertisingAsked())
        assertEquals(3, rec.lines.size)

        adapterState(BluetoothAdapter.STATE_TURNING_ON)
        assertNull(tr.server())
        adapterState(BluetoothAdapter.STATE_ON)
        assertEquals("adapter on: GATT server opened again", rec.lines.last())
        val second = tr.server()
        assertNotNull(second)
        assertNotSame(first, second)
        assertNotNull(second!!.getService(GattServerTransport.SERVICE))
        assertFalse("not before the service is registered", tr.advertisingAsked())
        serviceAdded(second)
        assertTrue("advertising again without Stop/Start", tr.advertisingAsked())
        assertFalse(rec.lines.any { it.startsWith("error") || it.startsWith("advertising failed") || it.contains("registered again") })
        tr.close()
    }

    @Test
    fun adapterOffWhileAdvertisingClearsTheAdvertisingFlag() {
        // LT1 echo mode advertises whenever no central is connected; the flag set before off must not block advertising
        // after on (no onStartFailure comes when the adapter goes off), and the callback must be released from the
        // framework's advertiser at off, else its start at ON is refused (ADVERTISE_FAILED_ALREADY_STARTED).
        val rec = Recorder()
        val tr = started(rec, autoAdvertise = true)
        assertTrue(tr.advertisingAsked())
        adapterState(BluetoothAdapter.STATE_OFF)
        assertEquals(listOf("adapter off: link lost, GATT server closed (central=no)"), rec.lines)
        assertFalse(tr.advertisingAsked())
        adapterState(BluetoothAdapter.STATE_ON)
        serviceAdded(tr.server()!!)
        assertTrue(tr.advertisingAsked())
        assertEquals(listOf("adapter off: link lost, GATT server closed (central=no)", "adapter on: GATT server opened again"), rec.lines)
        tr.close()
    }

    @Test
    fun afterCloseTheAdapterIsNotFollowed() {
        val rec = Recorder()
        val tr = started(rec, autoAdvertise = true)
        assertTrue(followsTheAdapter())
        tr.close()
        assertFalse("the receiver is unregistered at close", followsTheAdapter())
        adapterState(BluetoothAdapter.STATE_OFF)
        adapterState(BluetoothAdapter.STATE_ON)
        assertTrue(rec.lines.isEmpty())
        assertNull(tr.server())
    }

    @Test
    fun aStartThatFailsDoesNotFollowTheAdapter() {
        shadowOf(adapter).setState(BluetoothAdapter.STATE_OFF)
        val rec = Recorder()
        val tr = GattServerTransport(app, Handler(Looper.getMainLooper()), rec, autoAdvertise = true)
        assertFalse(tr.start(LinkTestController.discoveryInfo()))
        assertEquals(listOf("error: Bluetooth is off"), rec.lines) // unchanged: Stop/Start after turning Bluetooth on
        assertFalse(followsTheAdapter())
        tr.close()
    }

    @Test
    fun stopWhileBluetoothIsOffClosesCleanly() {
        val rec = Recorder()
        val tr = started(rec, autoAdvertise = false)
        adapterState(BluetoothAdapter.STATE_OFF)
        tr.close()
        assertFalse(followsTheAdapter())
        adapterState(BluetoothAdapter.STATE_ON)
        assertEquals(listOf("adapter off: link lost, GATT server closed (central=no)"), rec.lines)
        assertNull(tr.server())
    }

    // ---- Review of 7dc4431 (minor findings), still host-tested only ----

    @Test
    fun theAdapterTurningOffWhileStartRunsIsNotMissed() {
        // The adapter goes off after start() found it on, while the server is being opened. start() used to follow the
        // adapter only after that, so this broadcast was missed and the dead server kept, as in B4.
        ScriptedManager.onOpen = {
            ScriptedManager.onOpen = null
            adapterStateQueued(BluetoothAdapter.STATE_TURNING_OFF)
            true
        }
        val rec = Recorder()
        val tr = GattServerTransport(app, Handler(Looper.getMainLooper()), rec, autoAdvertise = true)
        assertTrue(tr.start(LinkTestController.discoveryInfo()))
        idle()
        assertEquals(listOf("adapter off: link lost, GATT server closed (central=no)"), rec.lines)
        assertNull(tr.server())
        adapterState(BluetoothAdapter.STATE_OFF)
        adapterState(BluetoothAdapter.STATE_ON)
        assertEquals("adapter on: GATT server opened again", rec.lines.last())
        serviceAdded(tr.server()!!)
        assertTrue(tr.advertisingAsked())
        tr.close()
    }

    @Test
    fun eventsOfTheClosedServerAreDroppedAfterAdapterOff() {
        val rec = Recorder()
        val tr = started(rec, autoAdvertise = false)
        tr.setAdvertising(true)
        val first = tr.server()!!
        val oldCallback = shadowOf(first).gattServerCallback
        val oldService = first.getService(GattServerTransport.SERVICE)
        val central = adapter.getRemoteDevice(ByteArray(6)) // a placeholder device, no real address
        // The old server reports a connection that is queued behind the TURNING_OFF broadcast: it runs after adapterOff.
        adapterStateQueued(BluetoothAdapter.STATE_TURNING_OFF)
        oldCallback.onConnectionStateChange(central, BluetoothGatt.GATT_SUCCESS, BluetoothProfile.STATE_CONNECTED)
        idle()
        assertEquals(listOf("adapter off: link lost, GATT server closed (central=no)"), rec.lines)
        assertNull(tr.central())
        adapterState(BluetoothAdapter.STATE_ON)
        val second = tr.server()!!
        assertNotSame("each server has its own callback", oldCallback, shadowOf(second).gattServerCallback)
        // Late events of the old server: its service registration and a connection change nothing on the new one.
        oldCallback.onServiceAdded(BluetoothGatt.GATT_SUCCESS, oldService)
        oldCallback.onConnectionStateChange(central, BluetoothGatt.GATT_SUCCESS, BluetoothProfile.STATE_CONNECTED)
        idle()
        assertFalse("not advertising before the new server's own service is registered", tr.advertisingAsked())
        assertNull(tr.central())
        // The new server's events are served as before.
        serviceAdded(second)
        assertTrue(tr.advertisingAsked())
        shadowOf(second).notifyConnection(central)
        idle()
        assertEquals(central, tr.central())
        assertEquals(listOf("adapter off: link lost, GATT server closed (central=no)", "adapter on: GATT server opened again", "central connected"), rec.lines)
        tr.close()
        // After close nothing of either server is served.
        shadowOf(second).notifyDisconnection(central)
        idle()
        assertEquals(3, rec.lines.size)
    }

    @Test
    fun aServerRefusedAtAdapterOnIsTriedAgainAfter1And2Seconds() {
        val rec = Recorder()
        val tr = started(rec, autoAdvertise = true)
        adapterState(BluetoothAdapter.STATE_OFF)
        var opens = 0
        ScriptedManager.onOpen = {
            opens++
            if (opens == 2) ScriptedServer.refuseAddService = 1 // the 2nd try opens a server but its service is refused
            opens != 1 // the 1st try: openGattServer returns null
        }
        adapterState(BluetoothAdapter.STATE_ON)
        assertEquals(1, opens)
        assertNull(tr.server())
        assertEquals("adapter on: GATT server not opened (openGattServer returned null; attempt 1 of 4), next attempt in 1000 ms", rec.lines.last())
        idleFor(999)
        assertEquals(1, opens)
        idleFor(1)
        assertEquals(2, opens)
        assertEquals("adapter on: GATT server not opened (addService refused; attempt 2 of 4), next attempt in 2000 ms", rec.lines.last())
        assertTrue("the half-open server is closed before the next try", ScriptedServer.refused.single().isClosed)
        assertNull(tr.server())
        idleFor(2_000)
        assertEquals(3, opens)
        assertEquals("adapter on: GATT server opened again (attempt 3 of 4)", rec.lines.last())
        serviceAdded(tr.server()!!)
        assertTrue("advertising again without Stop/Start", tr.advertisingAsked())
        idleFor(60_000)
        assertEquals("no try after one succeeded", 3, opens)
        assertFalse(rec.lines.any { it.startsWith("error") })
        tr.close()
    }

    @Test
    fun afterTheLastRefusedTryStopStartIsNamedAsTheRecovery() {
        val rec = Recorder()
        val tr = started(rec, autoAdvertise = true)
        adapterState(BluetoothAdapter.STATE_OFF)
        var opens = 0
        ScriptedManager.onOpen = { opens++; false }
        adapterState(BluetoothAdapter.STATE_ON)
        idleFor(1_000 + 2_000 + 4_000)
        assertEquals(4, opens)
        assertEquals(
            listOf(
                "adapter off: link lost, GATT server closed (central=no)",
                "adapter on: GATT server not opened (openGattServer returned null; attempt 1 of 4), next attempt in 1000 ms",
                "adapter on: GATT server not opened (openGattServer returned null; attempt 2 of 4), next attempt in 2000 ms",
                "adapter on: GATT server not opened (openGattServer returned null; attempt 3 of 4), next attempt in 4000 ms",
                "error: adapter on: GATT server not opened (openGattServer returned null; attempt 4 of 4): Stop/Start is the manual recovery",
            ),
            rec.lines,
        )
        idleFor(600_000)
        assertEquals(4, opens)
        // The next off/on cycle tries again from the start.
        ScriptedManager.onOpen = null
        adapterState(BluetoothAdapter.STATE_OFF)
        adapterState(BluetoothAdapter.STATE_ON)
        assertEquals("adapter on: GATT server opened again", rec.lines.last())
        tr.close()
    }

    @Test
    fun aWaitingTryIsDroppedWhenBluetoothGoesOffOrTheTransportCloses() {
        val rec = Recorder()
        val tr = started(rec, autoAdvertise = true)
        adapterState(BluetoothAdapter.STATE_OFF)
        var opens = 0
        ScriptedManager.onOpen = { opens++; false }
        adapterState(BluetoothAdapter.STATE_ON) // try 1 refused; try 2 waits 1 s
        idleFor(500)
        adapterState(BluetoothAdapter.STATE_OFF)
        idleFor(10_000)
        assertEquals("off ends the wait", 1, opens)
        adapterState(BluetoothAdapter.STATE_ON) // a new cycle: try 1 refused; try 2 waits 1 s
        assertEquals(2, opens)
        adapterState(BluetoothAdapter.STATE_OFF)
        adapterState(BluetoothAdapter.STATE_ON) // and again at once: only this cycle's tries run
        assertEquals(3, opens)
        idleFor(1_000)
        assertEquals("one chain of tries, not two", 4, opens)
        tr.close()
        idleFor(60_000)
        assertEquals("close ends the wait", 4, opens)
    }

    @Test
    fun aDisconnectReportedBeforeTheOffBroadcastLogsNoAdvertisingError() {
        // The old server reports the central's disconnect while the adapter is already TURNING_OFF, before the broadcast
        // arrives: the driver asks for discovery at once, and there is no advertiser then. That is not "BLE advertising
        // not supported".
        val rec = Recorder()
        val tr = started(rec, autoAdvertise = false)
        tr.setAdvertising(true)
        val first = tr.server()!!
        val central = adapter.getRemoteDevice(ByteArray(6)) // a placeholder device, no real address
        shadowOf(first).notifyConnection(central)
        idle()
        shadowOf(adapter).setState(BluetoothAdapter.STATE_TURNING_OFF) // the broadcast has not arrived yet
        shadowOf(first).notifyDisconnection(central)
        idle()
        assertEquals(listOf("central connected", "central disconnected", "advertising not started: Bluetooth is TURNING_OFF"), rec.lines)
        assertFalse(tr.advertisingAsked())
        adapterState(BluetoothAdapter.STATE_TURNING_OFF)
        adapterState(BluetoothAdapter.STATE_OFF)
        adapterState(BluetoothAdapter.STATE_ON)
        serviceAdded(tr.server()!!)
        assertTrue("advertising once the new server is ready", tr.advertisingAsked())
        assertFalse(rec.lines.any { it.startsWith("error") })
        tr.close()
    }

    @Test
    fun anAdvertiserThatRefusesBecauseTheAdapterLeftOnIsNotFatal() {
        // The adapter leaves ON between the state check and startAdvertising: the platform throws IllegalStateException.
        ScriptedAdvertiser.throwOnStart = true
        val rec = Recorder()
        val tr = started(rec, autoAdvertise = true) // onServiceAdded starts advertising
        assertFalse("the flag is reset, so a later request can start it", tr.advertisingAsked())
        assertEquals(listOf("advertising not started: refused by the platform (IllegalStateException)"), rec.lines)
        ScriptedAdvertiser.throwOnStart = false
        tr.setAdvertising(true)
        assertTrue(tr.advertisingAsked())
        assertFalse(rec.lines.any { it.startsWith("error") })
        tr.close()
    }

    // ---- Review of 1a4b447, still host-tested only ----

    @Test
    fun theFrameworkAdvertiserRunsUnlessARefusalIsScripted() {
        // This class's set-up: ScriptedAdvertiser must leave startAdvertising to the framework, whose registration of the
        // callback (until stopAdvertising) is what a transport that keeps its callback across off/on runs into at ON.
        val advertiser = adapter.bluetoothLeAdvertiser!!
        val failures = mutableListOf<Int>()
        val callback = object : AdvertiseCallback() {
            override fun onStartFailure(errorCode: Int) { failures += errorCode }
        }
        val settings = AdvertiseSettings.Builder().setConnectable(true).build()
        val data = AdvertiseData.Builder().build()
        advertiser.startAdvertising(settings, data, callback)
        idle()
        assertEquals(emptyList<Int>(), failures)
        advertiser.startAdvertising(settings, data, callback)
        idle()
        assertEquals(listOf(AdvertiseCallback.ADVERTISE_FAILED_ALREADY_STARTED), failures)
        advertiser.stopAdvertising(callback)
        advertiser.startAdvertising(settings, data, callback)
        idle()
        assertEquals("stopAdvertising released the callback", listOf(AdvertiseCallback.ADVERTISE_FAILED_ALREADY_STARTED), failures)
        advertiser.stopAdvertising(callback)
    }
}
