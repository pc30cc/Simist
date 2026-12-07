package com.example.simcompanion.gateway.link

import android.app.Application
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothGattServer
import android.bluetooth.BluetoothGattServerCallback
import android.bluetooth.BluetoothGattService
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.BluetoothStatusCodes
import android.bluetooth.le.AdvertiseCallback
import android.bluetooth.le.AdvertiseData
import android.bluetooth.le.AdvertiseSettings
import android.bluetooth.le.AdvertisingSetCallback
import android.bluetooth.le.BluetoothLeAdvertiser
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import com.example.simcompanion.gateway.link.GattServerTransport.AdapterStep
import com.example.simcompanion.gateway.link.GattServerTransport.Companion.DRAIN_BEFORE_DISCONNECT_MS
import com.example.simcompanion.protocol.LinkFraming
import com.example.simcompanion.protocol.LinkIndication
import com.example.simcompanion.protocol.LinkPolicy
import com.example.simcompanion.protocol.LinkState
import com.example.simcompanion.protocol.NoiseHandshakeEngine
import com.example.simcompanion.protocol.NoiseKeyring
import com.example.simcompanion.protocol.NoiseLinkAuthenticator
import com.example.simcompanion.protocol.NoiseMode
import com.example.simcompanion.protocol.TransportOverflowException
import java.time.Duration
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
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

    /**
     * Robolectric's server, but addService is refused [refuseAddService] times (each such server is kept in [refused]).
     * [calls] records cancelConnection, removeService, addService and each notification asked ("notify"), in the order
     * they were asked, on any server. A notification is accepted (SUCCESS) unless [notifyResults] holds the next answer.
     */
    @Implements(BluetoothGattServer::class)
    class ScriptedServer : ShadowBluetoothGattServer() {
        companion object {
            var refuseAddService = 0
            val refused = mutableListOf<ScriptedServer>()
            val calls = mutableListOf<String>()
            val notifyResults = ArrayDeque<Int>()
        }

        @Implementation
        fun notifyCharacteristicChanged(device: BluetoothDevice?, characteristic: BluetoothGattCharacteristic?, confirm: Boolean, value: ByteArray?): Int {
            calls += "notify"
            return notifyResults.removeFirstOrNull() ?: BluetoothStatusCodes.SUCCESS
        }

        @Implementation
        override fun addService(service: BluetoothGattService?): Boolean {
            calls += "addService"
            if (refuseAddService > 0) {
                refuseAddService--
                refused += this
                return false
            }
            return super.addService(service)
        }

        @Implementation
        override fun removeService(service: BluetoothGattService?): Boolean {
            calls += "removeService"
            return super.removeService(service)
        }

        @Implementation
        override fun cancelConnection(device: BluetoothDevice?) {
            calls += "cancelConnection"
            super.cancelConnection(device)
        }
    }

    /**
     * Robolectric's advertiser, but startAdvertising throws while [throwOnStart] (the adapter left ON in between).
     * Otherwise the framework's own BluetoothLeAdvertiser.startAdvertising runs, then Robolectric's recorder, as without
     * this shadow: a callback still registered with the platform is refused with ADVERTISE_FAILED_ALREADY_STARTED
     * ([theFrameworkAdvertiserRunsUnlessARefusalIsScripted]). ShadowBluetoothLeAdvertiser.startAdvertising only records
     * (a filter, not an implementation), so an override that just called super skipped the framework in every test here.
     * Two more scripted cases, each set by one test only: [throwAfterRegistering] (the framework registered the callback,
     * then its own adapter check in startAdvertisingSet threw) and [leakBeforeStart] (the callback is already registered
     * when the start runs, so the framework itself refuses it as already started). [starts] counts the starts asked.
     */
    @Implements(BluetoothLeAdvertiser::class)
    class ScriptedAdvertiser : ShadowBluetoothLeAdvertiser() {
        companion object {
            var throwOnStart = false
            var throwAfterRegistering = false
            var leakBeforeStart = 0
            var starts = 0
        }

        @RealObject
        private lateinit var realAdvertiser: BluetoothLeAdvertiser

        @Implementation
        override fun startAdvertising(settings: AdvertiseSettings?, data: AdvertiseData?, callback: AdvertiseCallback?) {
            starts++
            if (throwOnStart) throw IllegalStateException("BT Adapter is not turned ON")
            val framework = reflector(Framework::class.java, realAdvertiser)
            if (leakBeforeStart > 0) {
                leakBeforeStart--
                framework.startAdvertising(settings, data, callback) // registers it: the start below is refused
            }
            framework.startAdvertising(settings, data, callback)
            super.startAdvertising(settings, data, callback)
            if (throwAfterRegistering) throw IllegalStateException("BT Adapter is not turned ON")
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
        /** Runs after an error is recorded, as the LT1 echo test's listener asks for the drop there. */
        var onError: (() -> Unit)? = null
        override fun onAdvertising(active: Boolean, errorCode: Int?) { if (errorCode != null) lines += "advertising failed $errorCode" }
        override fun onCentralConnected() { lines += "central connected" }
        override fun onSubscribed(enabled: Boolean) { lines += "subscribed $enabled" }
        override fun onMtu(mtu: Int) {}
        override fun onCentralDisconnected() { lines += "central disconnected" }
        override fun onTransportError(reason: String) { lines += "error: $reason"; onError?.invoke() }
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
        ScriptedServer.calls.clear()
        ScriptedServer.notifyResults.clear()
        ScriptedAdvertiser.throwOnStart = false
        ScriptedAdvertiser.throwAfterRegistering = false
        ScriptedAdvertiser.leakBeforeStart = 0
        ScriptedAdvertiser.starts = 0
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

    /** The platform refuses the LK1 service queued on [server] (addService had returned true). */
    private fun serviceRefused(server: BluetoothGattServer) {
        shadowOf(server).gattServerCallback.onServiceAdded(BluetoothGatt.GATT_FAILURE, server.getService(GattServerTransport.SERVICE))
        idle()
    }

    private fun GattServerTransport.advertiseCallback(): AdvertiseCallback = peek("advertiseCallback") as AdvertiseCallback

    /** The framework advertiser's own registrations (its private map; the transport has to keep it clean). */
    @Suppress("UNCHECKED_CAST")
    private fun registrations(): Map<AdvertiseCallback, AdvertisingSetCallback> =
        BluetoothLeAdvertiser::class.java.getDeclaredField("mLegacyAdvertisers").apply { isAccessible = true }
            .get(adapter.bluetoothLeAdvertiser!!) as Map<AdvertiseCallback, AdvertisingSetCallback>

    /** [tr]'s callback is registered with the framework advertiser, so a start with it is refused as already started. */
    private fun registered(tr: GattServerTransport): Boolean = registrations().containsKey(tr.advertiseCallback())

    /**
     * The platform reports [tr]'s start failed with [status]: through the framework's own legacy wrapper, as the stack's
     * answer reaches it. That wrapper posts onStartFailure and keeps the callback registered.
     */
    private fun startFailureReported(tr: GattServerTransport, status: Int) {
        registrations().getValue(tr.advertiseCallback()).onAdvertisingSetStarted(null, 0, status)
        idle()
    }

    /** [tr]'s callback is left registered with the framework (by a path not known here) while [tr] does not advertise. */
    private fun leftRegistered(tr: GattServerTransport) {
        adapter.bluetoothLeAdvertiser!!.startAdvertising(AdvertiseSettings.Builder().setConnectable(true).build(), AdvertiseData.Builder().build(), tr.advertiseCallback())
        idle()
        assertTrue(registered(tr))
        assertFalse(tr.advertisingAsked())
    }

    private fun started(rec: Recorder, autoAdvertise: Boolean, maxQueuedUnits: Int = GattServerTransport.MAX_QUEUED_UNITS): GattServerTransport {
        val tr = GattServerTransport(app, Handler(Looper.getMainLooper()), rec, autoAdvertise = autoAdvertise, maxQueuedUnits = maxQueuedUnits)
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
    fun aCentralThatDoesNotSubscribeIsDroppedAfterTheGattSetupLimit() {
        // EV-B04-BG-3 F12: the guard was a literal 10 s from STATE_CONNECTED; it is now LK1's gatt_setup limit (20 s),
        // the same window the iPhone's driver gives service discovery and subscribing after its link is up.
        assertEquals(LinkPolicy.GATT_SETUP_TIMEOUT_MS.toLong(), GattServerTransport.SUBSCRIBE_TIMEOUT_MS)
        val rec = Recorder()
        val tr = started(rec, autoAdvertise = false)
        val central = adapter.getRemoteDevice(ByteArray(6)) // a placeholder device, no real address
        shadowOf(tr.server()!!).notifyConnection(central)
        idle()
        assertEquals(listOf("central connected"), rec.lines)
        idleFor(LinkPolicy.GATT_SETUP_TIMEOUT_MS - 1L)
        assertEquals("not before the limit", listOf("central connected"), rec.lines)
        idleFor(1)
        assertEquals("central did not subscribe within 20000 ms: disconnecting it", rec.lines.last())
        tr.close()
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
        assertTrue("the service is lost for good (D17 review AND-R3-1)", tr.serviceLost)
        idleFor(600_000)
        assertEquals(4, opens)
        // The next off/on cycle tries again from the start.
        ScriptedManager.onOpen = null
        adapterState(BluetoothAdapter.STATE_OFF)
        adapterState(BluetoothAdapter.STATE_ON)
        assertEquals("adapter on: GATT server opened again", rec.lines.last())
        assertFalse("new tries began", tr.serviceLost)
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

    // ---- Review of eff2ab9, still host-tested only ----

    private val offLine = "adapter off: link lost, GATT server closed (central=no)"
    private val onLine = "adapter on: GATT server opened again"

    @Test
    fun aReportedStartFailureReleasesTheRegistrationSoTheNextStartAdvertises() {
        // A: the framework's legacy wrapper reports the failure and keeps the callback registered; only stopAdvertising
        // releases it. Kept, every later start (the driver's next discovery, a central leaving) was refused with
        // ADVERTISE_FAILED_ALREADY_STARTED and the gateway stayed dark until Stop/Start.
        val rec = Recorder()
        val tr = started(rec, autoAdvertise = false)
        tr.setAdvertising(true)
        assertTrue(registered(tr))
        startFailureReported(tr, AdvertiseCallback.ADVERTISE_FAILED_TOO_MANY_ADVERTISERS)
        assertFalse(tr.advertisingAsked())
        assertFalse("released after the reported failure", registered(tr))
        assertEquals(listOf("advertising failed 2", "advertising failed 2: platform registration released"), rec.lines)
        // The driver asks for discovery again: advertising starts, not refused as already started.
        tr.setAdvertising(true)
        idle()
        assertTrue(tr.advertisingAsked())
        assertTrue(registered(tr))
        // Another reported failure, then a central comes and leaves: advertising starts again when it leaves.
        startFailureReported(tr, AdvertiseCallback.ADVERTISE_FAILED_INTERNAL_ERROR)
        val central = adapter.getRemoteDevice(ByteArray(6)) // a placeholder device, no real address
        shadowOf(tr.server()!!).notifyConnection(central)
        idle()
        shadowOf(tr.server()!!).notifyDisconnection(central)
        idle()
        assertTrue("advertising again after the central left", tr.advertisingAsked())
        assertEquals(
            listOf(
                "advertising failed 2", "advertising failed 2: platform registration released",
                "advertising failed 4", "advertising failed 4: platform registration released",
                "central connected", "central disconnected",
            ),
            rec.lines,
        )
        assertEquals("one start per request, none refused", 3, ScriptedAdvertiser.starts)
        tr.close()
        assertFalse("released at close", registered(tr))
    }

    @Test
    fun aStartFailureDoesNotKeepTheGatewayDarkAfterTheNextOffOn() {
        // A, as found: a failed start at ON, then Bluetooth off and on (the B4 recovery). adapterOff released only through
        // stopAdvertising, which returned at once because the flag was already false, so the start at the next ON was
        // refused as already started too.
        val rec = Recorder()
        val tr = started(rec, autoAdvertise = true)
        adapterState(BluetoothAdapter.STATE_OFF)
        adapterState(BluetoothAdapter.STATE_ON)
        serviceAdded(tr.server()!!)
        assertTrue(tr.advertisingAsked())
        startFailureReported(tr, AdvertiseCallback.ADVERTISE_FAILED_INTERNAL_ERROR)
        assertFalse(tr.advertisingAsked())
        assertFalse(registered(tr))
        adapterState(BluetoothAdapter.STATE_OFF)
        adapterState(BluetoothAdapter.STATE_ON)
        serviceAdded(tr.server()!!)
        assertTrue("advertising once Bluetooth is back, without Stop/Start", tr.advertisingAsked())
        assertEquals(
            listOf(offLine, onLine, "advertising failed 4", "advertising failed 4: platform registration released", offLine, onLine),
            rec.lines,
        )
        tr.close()
    }

    @Test
    fun aRegistrationLeftBehindIsReleasedAtAdapterOffWhateverTheFlagSays() {
        val rec = Recorder()
        val tr = started(rec, autoAdvertise = false)
        tr.setAdvertising(true)
        tr.setAdvertising(false) // the driver stopped discovery: not advertising, the registration released
        assertFalse(registered(tr))
        leftRegistered(tr)
        adapterState(BluetoothAdapter.STATE_OFF)
        assertFalse("released at off although the transport was not advertising", registered(tr))
        adapterState(BluetoothAdapter.STATE_ON)
        serviceAdded(tr.server()!!)
        tr.setAdvertising(true)
        idle()
        assertTrue(tr.advertisingAsked())
        assertEquals(listOf(offLine, onLine), rec.lines)
        tr.close()
    }

    @Test
    fun anIllegalStateExceptionAfterTheFrameworkRegisteredTheCallbackReleasesIt() {
        // A, the small window: the framework registers the callback, then its own adapter check (startAdvertisingSet)
        // throws because the adapter left ON. The callback stayed registered and every later start was refused.
        ScriptedAdvertiser.throwAfterRegistering = true
        val rec = Recorder()
        val tr = started(rec, autoAdvertise = true) // onServiceAdded starts advertising
        assertEquals(listOf("advertising not started: refused by the platform (IllegalStateException)"), rec.lines)
        assertFalse(tr.advertisingAsked())
        assertFalse("released after the exception", registered(tr))
        ScriptedAdvertiser.throwAfterRegistering = false
        tr.setAdvertising(true)
        idle()
        assertTrue(tr.advertisingAsked())
        assertEquals("no failure reported", 1, rec.lines.size)
        tr.close()
    }

    @Test
    fun aRefusalAsAlreadyStartedIsReleasedAndStartedOnceMore() {
        // The transport never starts twice, so ADVERTISE_FAILED_ALREADY_STARTED means its callback was left registered
        // (by a path not known here): released, and the start tried once more.
        val rec = Recorder()
        val tr = started(rec, autoAdvertise = false)
        leftRegistered(tr)
        val before = ScriptedAdvertiser.starts
        tr.setAdvertising(true) // refused by the framework itself (posted)
        idle()
        assertTrue(tr.advertisingAsked())
        assertTrue(registered(tr))
        assertEquals(2, ScriptedAdvertiser.starts - before)
        assertEquals(listOf("advertising refused as already started: platform registration released, starting once more"), rec.lines)
        tr.close()
    }

    @Test
    fun aRefusalAsAlreadyStartedRightAfterTheOneMoreStartIsReportedNotRepeated() {
        ScriptedAdvertiser.leakBeforeStart = 1_000 // every start finds the callback registered again
        val rec = Recorder()
        val tr = started(rec, autoAdvertise = false)
        tr.setAdvertising(true)
        idleFor(60_000)
        assertEquals("one more start, never a loop", 2, ScriptedAdvertiser.starts)
        assertFalse(tr.advertisingAsked())
        val oneRound = listOf(
            "advertising refused as already started: platform registration released, starting once more",
            "advertising failed 3",
            "advertising failed 3: platform registration released",
        )
        assertEquals(oneRound, rec.lines)
        // The driver's next request is a new start: again at most one more.
        tr.setAdvertising(true)
        idleFor(60_000)
        assertEquals(4, ScriptedAdvertiser.starts)
        assertEquals(oneRound + oneRound, rec.lines)
        tr.close()
    }

    // ---- Review of 0b53efd, still host-tested only: the conditions on the one more start ----

    private val onceMore = "advertising refused as already started: platform registration released, starting once more"
    private val refusedLines = listOf("advertising failed 3", "advertising failed 3: platform registration released")

    @Test
    fun aRefusalAsAlreadyStartedIsNotStartedOnceMoreAfterDiscoveryWasTurnedOff() {
        // The refusal is posted: the driver can stop discovery before it arrives. Starting once more then would advertise
        // after discovery was turned off.
        val rec = Recorder()
        val tr = started(rec, autoAdvertise = false)
        leftRegistered(tr)
        val before = ScriptedAdvertiser.starts
        tr.setAdvertising(true) // refused by the framework itself (posted)
        tr.setAdvertising(false) // the driver's discovery stops before the refusal arrives
        idle()
        assertFalse("not advertising after discovery was turned off", tr.advertisingAsked())
        assertFalse(registered(tr))
        assertEquals("no start once more", 1, ScriptedAdvertiser.starts - before)
        assertEquals(refusedLines, rec.lines)
        // The driver's next discovery advertises: nothing is left registered.
        tr.setAdvertising(true)
        idle()
        assertTrue(tr.advertisingAsked())
        assertEquals(refusedLines, rec.lines)
        tr.close()
    }

    @Test
    fun aRefusalAsAlreadyStartedIsNotStartedOnceMoreWhileACentralIsConnected() {
        // A central connects before the posted refusal arrives: no advertising while it is connected, and advertising
        // starts when it leaves (still wanted, and nothing is left registered).
        val rec = Recorder()
        val tr = started(rec, autoAdvertise = false)
        leftRegistered(tr)
        val before = ScriptedAdvertiser.starts
        tr.setAdvertising(true) // refused by the framework itself (posted)
        val central = adapter.getRemoteDevice(ByteArray(6)) // a placeholder device, no real address
        shadowOf(tr.server()!!).notifyConnection(central) // before the refusal arrives
        idle()
        assertNotNull(tr.central())
        assertFalse("no advertising while a central is connected", tr.advertisingAsked())
        assertFalse(registered(tr))
        assertEquals("no start once more", 1, ScriptedAdvertiser.starts - before)
        assertEquals(listOf("central connected") + refusedLines, rec.lines)
        shadowOf(tr.server()!!).notifyDisconnection(central)
        idle()
        assertTrue("advertising again after the central left", tr.advertisingAsked())
        assertTrue(registered(tr))
        assertEquals(2, ScriptedAdvertiser.starts - before)
        assertEquals(listOf("central connected") + refusedLines + "central disconnected", rec.lines)
        tr.close()
    }

    @Test
    fun aRefusalAsAlreadyStartedIsNotStartedOnceMoreBeforeTheServiceIsRegistered() {
        // The refusal arrives after Bluetooth went off and on, while the new server's service is not registered yet:
        // advertising waits for onServiceAdded, as at every ON.
        val rec = Recorder()
        val tr = started(rec, autoAdvertise = false)
        leftRegistered(tr)
        val before = ScriptedAdvertiser.starts
        tr.setAdvertising(true) // refused by the framework itself (posted)
        adapterStateQueued(BluetoothAdapter.STATE_OFF) // both broadcasts are delivered before the refusal reaches the
        adapterStateQueued(BluetoothAdapter.STATE_ON) // transport (the framework posts it, the transport posts it again)
        idle()
        val second = tr.server()!!
        assertFalse("not before the service is registered", tr.advertisingAsked())
        assertEquals("no start once more", 1, ScriptedAdvertiser.starts - before)
        assertEquals(listOf(offLine, onLine) + refusedLines, rec.lines)
        serviceAdded(second)
        assertTrue("advertising once the service is registered", tr.advertisingAsked())
        assertEquals(2, ScriptedAdvertiser.starts - before)
        assertEquals(listOf(offLine, onLine) + refusedLines, rec.lines)
        tr.close()
    }

    @Test
    fun eachNewStartHasItsOwnOneMoreStart() {
        // "Never twice in a row", not "never again": once a start after a refusal as already started has succeeded, a
        // registration left behind later is released and started once more again, not reported as a failure.
        val rec = Recorder()
        val tr = started(rec, autoAdvertise = false)
        leftRegistered(tr)
        var before = ScriptedAdvertiser.starts
        tr.setAdvertising(true) // refused, then started once more
        idle()
        assertTrue(tr.advertisingAsked())
        assertEquals(2, ScriptedAdvertiser.starts - before)
        tr.setAdvertising(false)
        assertFalse(registered(tr))
        leftRegistered(tr) // left behind again, by a path not known here
        before = ScriptedAdvertiser.starts
        tr.setAdvertising(true) // refused again: a new start, so again one more start
        idle()
        assertTrue("advertising again", tr.advertisingAsked())
        assertTrue(registered(tr))
        assertEquals(2, ScriptedAdvertiser.starts - before)
        assertEquals(listOf(onceMore, onceMore), rec.lines)
        tr.close()
    }

    @Test
    fun aServiceRefusedLaterAtAdapterOnIsTriedAgain() {
        // B: addService returned true, then the platform refused the service in onServiceAdded. Reported as an error only,
        // the gateway never advertised after Bluetooth came back.
        val rec = Recorder()
        val tr = started(rec, autoAdvertise = true)
        adapterState(BluetoothAdapter.STATE_OFF)
        adapterState(BluetoothAdapter.STATE_ON)
        val second = tr.server()!!
        serviceRefused(second)
        assertTrue("the refused server is closed", shadowOf(second).isClosed)
        assertNull(tr.server())
        assertEquals("adapter on: GATT server not opened (onServiceAdded status 257; attempt 1 of 4), next attempt in 1000 ms", rec.lines.last())
        idleFor(999)
        assertNull(tr.server())
        idleFor(1)
        val third = tr.server()!!
        assertEquals("adapter on: GATT server opened again (attempt 2 of 4)", rec.lines.last())
        serviceAdded(third)
        assertTrue("advertising again without Stop/Start", tr.advertisingAsked())
        assertFalse(rec.lines.any { it.startsWith("error") })
        tr.close()
    }

    @Test
    fun afterTheLastServiceRefusedLaterStopStartIsNamedAsTheRecovery() {
        val rec = Recorder()
        val tr = started(rec, autoAdvertise = true)
        adapterState(BluetoothAdapter.STATE_OFF)
        adapterState(BluetoothAdapter.STATE_ON)
        serviceRefused(tr.server()!!) // try 1
        ScriptedServer.refuseAddService = 1 // try 2 refused at once: one count for both kinds of refusal
        idleFor(1_000)
        idleFor(2_000)
        serviceRefused(tr.server()!!) // try 3
        idleFor(4_000)
        serviceRefused(tr.server()!!) // try 4
        assertEquals(
            listOf(
                offLine,
                onLine,
                "adapter on: GATT server not opened (onServiceAdded status 257; attempt 1 of 4), next attempt in 1000 ms",
                "adapter on: GATT server not opened (addService refused; attempt 2 of 4), next attempt in 2000 ms",
                "adapter on: GATT server opened again (attempt 3 of 4)",
                "adapter on: GATT server not opened (onServiceAdded status 257; attempt 3 of 4), next attempt in 4000 ms",
                "adapter on: GATT server opened again (attempt 4 of 4)",
                "error: adapter on: GATT server not opened (onServiceAdded status 257; attempt 4 of 4): Stop/Start is the manual recovery",
            ),
            rec.lines,
        )
        assertNull(tr.server())
        assertTrue("the service is lost for good (D17 review AND-R3-1)", tr.serviceLost)
        idleFor(600_000)
        assertEquals("no try after the last", 8, rec.lines.size)
        assertNull(tr.server())
        // The next off/on cycle tries again from the start.
        adapterState(BluetoothAdapter.STATE_OFF)
        adapterState(BluetoothAdapter.STATE_ON)
        serviceAdded(tr.server()!!)
        assertTrue(tr.advertisingAsked())
        assertFalse(tr.serviceLost)
        assertEquals(listOf(offLine, onLine), rec.lines.takeLast(2))
        tr.close()
    }

    @Test
    fun aServiceRefusedLaterAtTheFirstStartIsReportedAsBefore() {
        // Decided: start() has already returned true; the refusal stays the error it was, with no retry (Stop/Start).
        var opens = 0
        ScriptedManager.onOpen = { opens++; true }
        val rec = Recorder()
        val tr = GattServerTransport(app, Handler(Looper.getMainLooper()), rec, autoAdvertise = true)
        assertTrue(tr.start(LinkTestController.discoveryInfo()))
        val first = tr.server()!!
        serviceRefused(first)
        assertEquals(listOf("error: onServiceAdded status 257"), rec.lines)
        idleFor(60_000)
        assertEquals(1, opens)
        assertSame(first, tr.server())
        assertFalse(tr.advertisingAsked())
        tr.close()
    }

    /** [central] subscribes to the gateway's notifications (its CCCD write on the gateway-to-companion characteristic). */
    private fun subscribe(server: BluetoothGattServer, central: BluetoothDevice) {
        val cccd = server.getService(GattServerTransport.SERVICE)
            .getCharacteristic(GattServerTransport.GATEWAY_TO_COMPANION).getDescriptor(GattServerTransport.CCCD)
        shadowOf(server).gattServerCallback.onDescriptorWriteRequest(
            central, 1, cccd, false, true, 0, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE,
        )
        idle()
    }

    /**
     * The drop of a refused central (LINK.md 6, the refusal contract before READY; ADR-0005 amendment 2026-12-06): the
     * driver's closeConnection reaches disconnectCentral, which asks the platform to cancel the central's connection
     * once and at once removes the LK1 service and registers it again, so a connected iPhone sees a service change
     * (`didModifyServices`, its lost link) even when the cancel does not drop it. Advertising waits until the central has
     * gone and the service is registered again, in either order. Host-tested only (Robolectric).
     */
    @Test
    fun aDroppedCentralSeesTheServiceChangeAtOnce() {
        val rec = Recorder()
        val tr = started(rec, autoAdvertise = false)
        tr.setAdvertising(true) // the LK1 driver's discovery
        val server = tr.server()!!
        val central = adapter.getRemoteDevice(ByteArray(6)) // a placeholder device, no real address
        for (serviceFirst in listOf(true, false)) {
            shadowOf(server).notifyConnection(central)
            idle()
            subscribe(server, central)
            assertFalse(tr.advertisingAsked())
            val before = rec.lines.size
            ScriptedServer.calls.clear()

            tr.disconnectCentral() // a refused handshake: the driver's closeConnection
            assertEquals("serviceFirst=$serviceFirst", listOf("cancelConnection", "removeService", "addService"), ScriptedServer.calls)
            assertTrue(shadowOf(server).isConnectionCancelled(central))
            assertEquals(
                listOf("disconnecting the central", "GATT service registered again so the central sees the change"),
                rec.lines.drop(before),
            )
            assertFalse("not while the central is connected", tr.advertisingAsked())
            if (serviceFirst) {
                serviceAdded(server)
                assertFalse("the central has not gone yet", tr.advertisingAsked())
                shadowOf(server).notifyDisconnection(central)
                idle()
            } else {
                shadowOf(server).notifyDisconnection(central)
                idle()
                assertFalse("the service is not registered again yet", tr.advertisingAsked())
                serviceAdded(server)
            }
            assertTrue("serviceFirst=$serviceFirst", tr.advertisingAsked())
            assertEquals("cancelled once", 1, ScriptedServer.calls.count { it == "cancelConnection" })
        }
        assertFalse(rec.lines.any { it.startsWith("error") || it.startsWith("advertising failed") })
        tr.close()
    }

    // ---- The bounded drain before a drop (ADR-0005 amendment 2026-12-06, item 5, PROPOSED), host-tested only ----

    /** What a drop asks of the platform, in order: the cancel, then the service change. */
    private val dropCalls = listOf("cancelConnection", "removeService", "addService")
    private val serviceChanged = "GATT service registered again so the central sees the change"

    private fun drainLine(units: Int) = "disconnecting the central once $units queued unit(s) are sent (at most 250 ms)"

    /** [central] connects to [server] and subscribes. */
    private fun connectAndSubscribe(server: BluetoothGattServer, central: BluetoothDevice) {
        shadowOf(server).notifyConnection(central)
        idle()
        subscribe(server, central)
    }

    /** A started transport in the LK1 driver's mode, discovery on, with [central] connected and subscribed. */
    private fun subscribedCentral(
        rec: Recorder,
        central: BluetoothDevice,
        maxQueuedUnits: Int = GattServerTransport.MAX_QUEUED_UNITS,
    ): GattServerTransport {
        val tr = started(rec, autoAdvertise = false, maxQueuedUnits = maxQueuedUnits)
        tr.setAdvertising(true)
        connectAndSubscribe(tr.server()!!, central)
        return tr
    }

    /** The central of a finished drop leaves and the service is registered again; then [central] comes back. */
    private fun reconnect(server: BluetoothGattServer, central: BluetoothDevice) {
        shadowOf(server).notifyDisconnection(central)
        idle()
        serviceAdded(server)
        connectAndSubscribe(server, central)
    }

    /**
     * No task is due on the main looper within the drain's bound once posted tasks have run: the only one left in these
     * tests is the subscribe watchdog, 10 s after the connection, not the bound, 250 ms after the drop was asked.
     */
    private fun boundRemoved(): Boolean {
        idle()
        val next = shadowOf(Looper.getMainLooper()).nextScheduledTaskTime
        return next == Duration.ZERO || next.toMillis() > SystemClock.uptimeMillis() + DRAIN_BEFORE_DISCONNECT_MS
    }

    /** The platform reports the notification in flight to [central] sent with [status]. */
    private fun notificationSent(server: BluetoothGattServer, central: BluetoothDevice, status: Int = BluetoothGatt.GATT_SUCCESS) {
        shadowOf(server).gattServerCallback.onNotificationSent(central, status)
        idle()
    }

    /**
     * Units queued before the drop (a sealed Close; or units of PAIRING message 2 when a message 3 came early) leave
     * before the service change: the drop waits for onNotificationSent to leave nothing queued or in flight, and at most
     * 250 ms.
     */
    @Test
    fun disconnectWaitsForQueuedNotificationsAtMost250Ms() {
        assertEquals(250L, DRAIN_BEFORE_DISCONNECT_MS)
        val rec = Recorder()
        val central = adapter.getRemoteDevice(ByteArray(6)) // a placeholder device, no real address
        val tr = subscribedCentral(rec, central)
        val server = tr.server()!!
        // A record of two units queued by the driver just before it dropped the connection: one in flight, one queued.
        tr.send(byteArrayOf(1))
        tr.send(byteArrayOf(2))
        assertEquals(1, tr.queuedUnits)
        ScriptedServer.calls.clear()
        val before = rec.lines.size

        tr.disconnectCentral()
        assertEquals("nothing dropped while units wait", emptyList<String>(), ScriptedServer.calls)
        assertEquals(listOf(drainLine(2)), rec.lines.drop(before))
        tr.disconnectCentral() // a request during the drain changes nothing
        notificationSent(server, central) // the first unit left: the second goes out
        assertEquals(listOf("notify"), ScriptedServer.calls)
        assertFalse("the central stays the connected one", tr.advertisingAsked())
        notificationSent(server, central) // the last unit left: the drop now
        assertEquals(listOf("notify") + dropCalls, ScriptedServer.calls)
        assertEquals(listOf(drainLine(2), "disconnecting the central (queued units sent)", serviceChanged), rec.lines.drop(before))
        idleFor(1_000)
        assertEquals("the bound drops nothing more", listOf("notify") + dropCalls, ScriptedServer.calls)
        assertEquals(3, rec.lines.size - before)

        // The bound: no notification is reported sent, so the drop comes at 250 ms.
        reconnect(server, central)
        tr.send(byteArrayOf(3))
        tr.send(byteArrayOf(4))
        ScriptedServer.calls.clear()
        val again = rec.lines.size
        tr.disconnectCentral()
        idleFor(DRAIN_BEFORE_DISCONNECT_MS - 1)
        assertEquals(emptyList<String>(), ScriptedServer.calls)
        idleFor(1)
        assertEquals(dropCalls, ScriptedServer.calls)
        assertEquals(
            listOf(drainLine(2), "disconnecting the central (250 ms passed, 2 unit(s) not sent)", serviceChanged),
            rec.lines.drop(again),
        )
        assertFalse(rec.lines.any { it.startsWith("error") || it.startsWith("advertising failed") })
        tr.close()
    }

    /**
     * The case the drain is expected to meet on the phones (not measured, device check D10): with the ATT MTU of 517
     * seen in LT1 a unit carries 512 bytes, so a sealed Close is one unit, handed to the platform at once. Nothing is
     * queued, but that unit is in flight: the drop waits for its onNotificationSent, and at most 250 ms.
     */
    @Test
    fun aDropWaitsForTheOneUnitInFlight() {
        val rec = Recorder()
        val central = adapter.getRemoteDevice(ByteArray(6)) // a placeholder device, no real address
        val tr = subscribedCentral(rec, central)
        val server = tr.server()!!
        ScriptedServer.calls.clear()
        tr.send(byteArrayOf(1)) // a one-unit record queued by the driver just before it dropped the connection
        assertEquals("handed to the platform at once", listOf("notify"), ScriptedServer.calls)
        assertEquals("nothing queued: the unit is in flight", 0, tr.queuedUnits)
        ScriptedServer.calls.clear()
        val before = rec.lines.size

        tr.disconnectCentral()
        assertEquals("nothing dropped while the unit is in flight", emptyList<String>(), ScriptedServer.calls)
        assertEquals(listOf(drainLine(1)), rec.lines.drop(before))
        assertFalse("the central stays the connected one", tr.advertisingAsked())
        notificationSent(server, central) // the unit left: the drop now
        assertEquals(dropCalls, ScriptedServer.calls)
        assertEquals(listOf(drainLine(1), "disconnecting the central (queued units sent)", serviceChanged), rec.lines.drop(before))
        assertTrue(boundRemoved())

        // The bound: the platform never reports the unit sent, so the drop comes at 250 ms.
        reconnect(server, central)
        tr.send(byteArrayOf(2))
        assertEquals(0, tr.queuedUnits)
        ScriptedServer.calls.clear()
        val again = rec.lines.size
        tr.disconnectCentral()
        idleFor(DRAIN_BEFORE_DISCONNECT_MS - 1)
        assertEquals(emptyList<String>(), ScriptedServer.calls)
        idleFor(1)
        assertEquals(dropCalls, ScriptedServer.calls)
        assertEquals(
            listOf(drainLine(1), "disconnecting the central (250 ms passed, 1 unit(s) not sent)", serviceChanged),
            rec.lines.drop(again),
        )
        assertFalse(rec.lines.any { it.startsWith("error") || it.startsWith("advertising failed") })
        tr.close()
    }

    /** Nothing queued (every refusal before a session exists), or nothing that can leave: the drop at once, as before. */
    @Test
    fun disconnectWithAnEmptyQueueIsImmediate() {
        val rec = Recorder()
        val central = adapter.getRemoteDevice(ByteArray(6)) // a placeholder device, no real address
        val tr = subscribedCentral(rec, central)
        val server = tr.server()!!
        tr.send(byteArrayOf(1))
        notificationSent(server, central) // sent: nothing queued or in flight
        ScriptedServer.calls.clear()
        val before = rec.lines.size
        tr.disconnectCentral()
        assertEquals(dropCalls, ScriptedServer.calls)
        assertEquals(listOf("disconnecting the central", serviceChanged), rec.lines.drop(before))
        idleFor(1_000)
        assertEquals(dropCalls, ScriptedServer.calls)
        assertEquals(2, rec.lines.size - before)

        // A central that is not subscribed: its queued unit cannot leave, so the drop is at once too.
        shadowOf(server).notifyDisconnection(central)
        idle()
        serviceAdded(server)
        shadowOf(server).notifyConnection(central)
        idle()
        tr.send(byteArrayOf(2))
        assertEquals(1, tr.queuedUnits)
        ScriptedServer.calls.clear()
        val again = rec.lines.size
        tr.disconnectCentral()
        assertEquals(dropCalls, ScriptedServer.calls)
        assertEquals(listOf("disconnecting the central", serviceChanged), rec.lines.drop(again))
        assertFalse(rec.lines.any { it.startsWith("error") })
        tr.close()
    }

    /** The central leaves during the drain: nothing to drop or change, and advertising resumes at once if wanted. */
    @Test
    fun aDrainEndsAtTheCentralsDisconnect() {
        val rec = Recorder()
        val central = adapter.getRemoteDevice(ByteArray(6)) // a placeholder device, no real address
        val tr = subscribedCentral(rec, central) // discovery wanted, as after a refused handshake
        val server = tr.server()!!
        tr.send(byteArrayOf(1))
        tr.send(byteArrayOf(2))
        ScriptedServer.calls.clear()
        val before = rec.lines.size
        tr.disconnectCentral()
        shadowOf(server).notifyDisconnection(central)
        idle()
        assertEquals("no cancel and no service change", emptyList<String>(), ScriptedServer.calls)
        assertTrue("advertising at once: the service was not changed", tr.advertisingAsked())
        assertEquals(listOf(drainLine(2), "the central disconnected during the drain", "central disconnected"), rec.lines.drop(before))
        // The next central connects within what was the drain's bound: the ended drain never drops it.
        val next = adapter.getRemoteDevice(byteArrayOf(0, 0, 0, 0, 0, 1)) // a placeholder device, no real address
        connectAndSubscribe(server, next)
        idleFor(1_000)
        assertEquals("the bound does nothing", emptyList<String>(), ScriptedServer.calls)
        assertEquals(listOf("central connected", "subscribed true"), rec.lines.drop(before + 3))
        assertEquals(next, tr.central())
        tr.close()
    }

    /** A notification that fails, or that the platform refuses, is reported as before and ends the drain with the drop. */
    @Test
    fun aDrainEndsAtANotificationFailure() {
        val rec = Recorder()
        val central = adapter.getRemoteDevice(ByteArray(6)) // a placeholder device, no real address
        val tr = subscribedCentral(rec, central)
        val server = tr.server()!!
        rec.onError = { tr.disconnectCentral() } // as the LT1 echo test's listener does
        tr.send(byteArrayOf(1))
        tr.send(byteArrayOf(2))
        ScriptedServer.calls.clear()
        val before = rec.lines.size
        tr.disconnectCentral()
        notificationSent(server, central, BluetoothGatt.GATT_FAILURE)
        assertEquals("dropped at once, and once", dropCalls, ScriptedServer.calls)
        assertEquals(
            listOf(drainLine(2), "error: notification failed with status ${BluetoothGatt.GATT_FAILURE}", "disconnecting the central (a notification failed)", serviceChanged),
            rec.lines.drop(before),
        )
        idleFor(1_000)
        assertEquals(dropCalls, ScriptedServer.calls)

        // The platform refuses the next notification (notifyCharacteristicChanged's answer).
        rec.onError = null
        reconnect(server, central)
        tr.send(byteArrayOf(3))
        tr.send(byteArrayOf(4))
        ScriptedServer.notifyResults.addLast(BluetoothStatusCodes.ERROR_UNKNOWN) // unit 4
        ScriptedServer.calls.clear()
        val again = rec.lines.size
        tr.disconnectCentral()
        notificationSent(server, central) // unit 3 left; unit 4 is refused
        assertEquals(listOf("notify") + dropCalls, ScriptedServer.calls)
        assertEquals(
            listOf(drainLine(2), "error: notifyCharacteristicChanged returned ${BluetoothStatusCodes.ERROR_UNKNOWN}", "disconnecting the central (a notification failed)", serviceChanged),
            rec.lines.drop(again),
        )
        idleFor(1_000)
        assertEquals(listOf("notify") + dropCalls, ScriptedServer.calls)
        tr.close()
    }

    /**
     * A notification fails with no drain running: the units left cannot arrive in order, so a drop asked from then on is
     * at once, as before. Asked after the failure was reported: an LK1 session whose driver is busy in its own turn when
     * the platform refuses a notification (inside a driver send), so the driver posts the link loss and its
     * closeConnection reaches disconnectCentral only later. Asked while the error is reported: the LT1 echo test's
     * listener, and an LK1 session whose driver is idle (a failure reported by onNotificationSent).
     */
    @Test
    fun aDropAskedAtANotificationFailureIsImmediate() {
        val rec = Recorder()
        val central = adapter.getRemoteDevice(ByteArray(6)) // a placeholder device, no real address
        val tr = subscribedCentral(rec, central)
        val server = tr.server()!!
        ScriptedServer.notifyResults.addLast(BluetoothStatusCodes.ERROR_UNKNOWN)
        ScriptedServer.calls.clear()
        val before = rec.lines.size
        tr.send(byteArrayOf(1)) // the driver's send: the platform refuses the notification; the unit stays queued
        assertEquals("the refusal alone drops nothing", listOf("notify"), ScriptedServer.calls)
        assertEquals(1, tr.queuedUnits)
        tr.disconnectCentral() // the session's closeConnection, from the driver's posted link loss
        assertEquals("at once, not after the bound", listOf("notify") + dropCalls, ScriptedServer.calls)
        assertEquals(
            listOf("error: notifyCharacteristicChanged returned ${BluetoothStatusCodes.ERROR_UNKNOWN}", "disconnecting the central", serviceChanged),
            rec.lines.drop(before),
        )
        assertFalse("a failed notification leaves the service registered (D17 review AND-R3-1)", tr.serviceLost)
        idleFor(1_000)
        assertEquals(listOf("notify") + dropCalls, ScriptedServer.calls)

        // The drop asked while the failure is reported.
        rec.onError = { tr.disconnectCentral() }
        reconnect(server, central)
        tr.send(byteArrayOf(2))
        tr.send(byteArrayOf(3))
        ScriptedServer.calls.clear()
        val again = rec.lines.size
        notificationSent(server, central, BluetoothGatt.GATT_FAILURE)
        assertEquals(dropCalls, ScriptedServer.calls)
        assertEquals(
            listOf("error: notification failed with status ${BluetoothGatt.GATT_FAILURE}", "disconnecting the central", serviceChanged),
            rec.lines.drop(again),
        )
        idleFor(1_000)
        assertEquals(dropCalls, ScriptedServer.calls)
        tr.close()
    }

    /**
     * A unit the transport could not queue (the queue full, or a unit larger than the payload limit): GatewayLinkSession's
     * ConnectionUnits.send logs `LK1 send failed` and asks for the drop with the connection still attached, so the
     * driver's later units would follow the gap. The drop is at once, as before the drain, whatever is still queued.
     */
    @Test
    fun aDropAskedAfterAUnitCouldNotBeQueuedIsImmediate() {
        val rec = Recorder()
        val central = adapter.getRemoteDevice(ByteArray(6)) // a placeholder device, no real address
        val tr = subscribedCentral(rec, central, maxQueuedUnits = 2)
        val server = tr.server()!!
        tr.send(byteArrayOf(1)) // in flight
        tr.send(byteArrayOf(2))
        tr.send(byteArrayOf(3)) // the queue is full
        assertThrows(TransportOverflowException::class.java) { tr.send(byteArrayOf(4)) }
        assertEquals(2, tr.queuedUnits)
        ScriptedServer.calls.clear()
        val before = rec.lines.size
        tr.disconnectCentral() // ConnectionUnits.send's drop after `LK1 send failed`
        assertEquals("at once, with three units unsent", dropCalls, ScriptedServer.calls)
        assertEquals(listOf("disconnecting the central", serviceChanged), rec.lines.drop(before))
        idleFor(1_000)
        assertEquals(dropCalls, ScriptedServer.calls)

        // A unit larger than the payload limit, with a unit queued and one in flight: the same.
        reconnect(server, central)
        tr.send(byteArrayOf(5))
        tr.send(byteArrayOf(6))
        assertThrows(IllegalArgumentException::class.java) { tr.send(ByteArray(tr.maxUnitBytes + 1)) }
        ScriptedServer.calls.clear()
        val again = rec.lines.size
        tr.disconnectCentral()
        assertEquals(dropCalls, ScriptedServer.calls)
        assertEquals(listOf("disconnecting the central", serviceChanged), rec.lines.drop(again))

        // The next central's units drain again: the mark belongs to the central it was set for.
        reconnect(server, central)
        tr.send(byteArrayOf(7))
        tr.send(byteArrayOf(8))
        ScriptedServer.calls.clear()
        val next = rec.lines.size
        tr.disconnectCentral()
        assertEquals(emptyList<String>(), ScriptedServer.calls)
        assertEquals(listOf(drainLine(2)), rec.lines.drop(next))
        assertFalse(rec.lines.any { it.startsWith("error") })
        tr.close()
    }

    /**
     * The central turns notifications off during the drain: nothing more can leave, so the drain ends with the drop at
     * once, as a drop asked of a central not subscribed is at once, not at the 250 ms bound.
     */
    @Test
    fun aDrainEndsWhenTheCentralTurnsNotificationsOff() {
        val rec = Recorder()
        val central = adapter.getRemoteDevice(ByteArray(6)) // a placeholder device, no real address
        val tr = subscribedCentral(rec, central)
        val server = tr.server()!!
        tr.send(byteArrayOf(1))
        tr.send(byteArrayOf(2)) // one unit in flight, one queued
        ScriptedServer.calls.clear()
        val before = rec.lines.size
        tr.disconnectCentral()
        assertEquals(emptyList<String>(), ScriptedServer.calls)
        val cccd = server.getService(GattServerTransport.SERVICE)
            .getCharacteristic(GattServerTransport.GATEWAY_TO_COMPANION).getDescriptor(GattServerTransport.CCCD)
        shadowOf(server).gattServerCallback.onDescriptorWriteRequest(
            central, 2, cccd, false, true, 0, BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE,
        )
        idle()
        assertEquals("dropped at once", dropCalls, ScriptedServer.calls)
        assertEquals(
            listOf(drainLine(2), "subscribed false", "disconnecting the central (the central turned notifications off)", serviceChanged),
            rec.lines.drop(before),
        )
        assertTrue("the bound is removed from the handler", boundRemoved())
        notificationSent(server, central) // the unit that was in flight: nothing more is sent
        idleFor(1_000)
        assertEquals("the bound drops nothing more", dropCalls, ScriptedServer.calls)
        assertEquals(4, rec.lines.size - before)
        assertFalse(rec.lines.any { it.startsWith("error") })
        tr.close()
    }

    /** Stop during the drain: its bound is removed, and nothing runs on the closed server. */
    @Test
    fun closeDuringADrainCancelsIt() {
        val rec = Recorder()
        val central = adapter.getRemoteDevice(ByteArray(6)) // a placeholder device, no real address
        val tr = subscribedCentral(rec, central)
        val server = tr.server()!!
        tr.send(byteArrayOf(1))
        tr.send(byteArrayOf(2))
        tr.disconnectCentral()
        ScriptedServer.calls.clear()
        val before = rec.lines.size
        tr.close()
        assertEquals("close's own cancel only", listOf("cancelConnection"), ScriptedServer.calls)
        assertTrue("the bound is removed from the handler", boundRemoved())
        shadowOf(server).gattServerCallback.onNotificationSent(central, BluetoothGatt.GATT_SUCCESS) // a late event
        idleFor(1_000)
        assertEquals(listOf("cancelConnection"), ScriptedServer.calls)
        assertEquals("nothing reported after close", before, rec.lines.size)
    }

    /** Bluetooth goes off during the drain: the link is gone, so only adapter off's own cancel, no service change. */
    @Test
    fun adapterOffDuringADrainEndsItWithNoServiceChange() {
        val rec = Recorder()
        val central = adapter.getRemoteDevice(ByteArray(6)) // a placeholder device, no real address
        val tr = subscribedCentral(rec, central)
        tr.send(byteArrayOf(1))
        tr.send(byteArrayOf(2))
        tr.disconnectCentral()
        ScriptedServer.calls.clear()
        val before = rec.lines.size
        adapterState(BluetoothAdapter.STATE_TURNING_OFF)
        assertEquals("adapter off's own cancel only", listOf("cancelConnection"), ScriptedServer.calls)
        assertTrue("the bound is removed from the handler", boundRemoved())
        idleFor(1_000)
        assertEquals(listOf("cancelConnection"), ScriptedServer.calls)
        assertEquals(listOf("adapter off: link lost, GATT server closed (central=yes)", "central disconnected"), rec.lines.drop(before))
        tr.close()
    }

    @Test
    fun aServiceRefusedWhenRegisteredAgainIsNotATryOfAdapterOn() {
        // Only a server's first onServiceAdded decides its try at ON; a refusal after resetService is reported as before.
        val rec = Recorder()
        val tr = started(rec, autoAdvertise = false)
        adapterState(BluetoothAdapter.STATE_OFF)
        adapterState(BluetoothAdapter.STATE_ON)
        val second = tr.server()!!
        serviceAdded(second)
        tr.setAdvertising(true)
        val central = adapter.getRemoteDevice(ByteArray(6)) // a placeholder device, no real address
        shadowOf(second).notifyConnection(central)
        idle()
        tr.disconnectCentral() // resetService: the service is removed and registered again
        assertEquals("GATT service registered again so the central sees the change", rec.lines.last())
        serviceRefused(second)
        assertEquals("error: onServiceAdded status 257", rec.lines.last())
        idleFor(60_000)
        assertSame("no new server", second, tr.server())
        tr.close()
    }

    @Test
    fun aStartRefusedByOpenGattServerDoesNotFollowTheAdapter() {
        ScriptedManager.onOpen = { false }
        val rec = Recorder()
        val tr = GattServerTransport(app, Handler(Looper.getMainLooper()), rec, autoAdvertise = true)
        assertFalse(tr.start(LinkTestController.discoveryInfo()))
        assertEquals(listOf("error: openGattServer returned null"), rec.lines)
        assertFalse(followsTheAdapter())
        ScriptedManager.onOpen = null
        adapterState(BluetoothAdapter.STATE_OFF)
        adapterState(BluetoothAdapter.STATE_ON)
        assertEquals("nothing opened at ON after a failed start", 1, rec.lines.size)
        assertNull(tr.server())
        tr.close()
    }

    @Test
    fun aStartRefusedByAddServiceClosesTheServerAndDoesNotFollowTheAdapter() {
        ScriptedServer.refuseAddService = 1
        val rec = Recorder()
        val tr = GattServerTransport(app, Handler(Looper.getMainLooper()), rec, autoAdvertise = true)
        assertFalse(tr.start(LinkTestController.discoveryInfo()))
        assertEquals(listOf("error: addService refused"), rec.lines)
        assertFalse(followsTheAdapter())
        assertTrue("the half-open server is closed at once", ScriptedServer.refused.single().isClosed)
        assertNull(tr.server())
        adapterState(BluetoothAdapter.STATE_OFF)
        adapterState(BluetoothAdapter.STATE_ON)
        assertEquals(1, rec.lines.size)
        assertNull(tr.server())
        tr.close()
    }

    @Test
    fun advertisingIsNotAttemptedWhileTheAdapterIsOffOrTurningOn() {
        // The adapter is already OFF, or already TURNING_ON again, before its broadcasts reached the transport.
        val rec = Recorder()
        val tr = started(rec, autoAdvertise = false)
        shadowOf(adapter).setState(BluetoothAdapter.STATE_OFF)
        tr.setAdvertising(true)
        shadowOf(adapter).setState(BluetoothAdapter.STATE_TURNING_ON)
        tr.setAdvertising(true)
        assertFalse(tr.advertisingAsked())
        assertEquals(listOf("advertising not started: Bluetooth is OFF", "advertising not started: Bluetooth is TURNING_ON"), rec.lines)
        shadowOf(adapter).setState(BluetoothAdapter.STATE_ON)
        tr.setAdvertising(true)
        idle()
        assertTrue(tr.advertisingAsked())
        assertEquals(2, rec.lines.size)
        tr.close()
    }

    // ---- The session's idle pause ends early only from the gateway's own UI (ADR-0005 amendment 2026-12-06, item 5) ----

    /** A GatewayLinkSession's log lines (`LK1 …`). */
    private class SessionLines : GatewayLinkSession.Events {
        val lines = mutableListOf<String>()
        override fun onStatus(state: LinkState, indication: LinkIndication?) {}
        override fun onReady(major: UInt, minor: UInt, sendLimit: UInt, authenticated: Boolean) {}
        override fun onLine(line: String) { lines += line }
    }

    /**
     * The transport's events reach [session] as LinkTestController's listener passes them on (a copy of it;
     * [onlyTheControllersResumeEndsTheRunningSessionsIdlePause] runs the controller's own); [rec] records them too. The
     * central's connection is the driver's link up since EV-B04-BG-3 F12 (LinkTestController.onCentralConnected).
     */
    private class ToSession(private val rec: Recorder) : GattServerTransport.Listener by rec {
        lateinit var session: GatewayLinkSession
        override fun onCentralConnected() { rec.onCentralConnected(); session.onCentralConnected() }
        override fun onSubscribed(enabled: Boolean) { rec.onSubscribed(enabled); session.onSubscribed(enabled) }
        override fun onCentralDisconnected() { rec.onCentralDisconnected(); session.onCentralDisconnected() }
        override fun onTransportError(reason: String) { rec.onTransportError(reason); session.onTransportError() }
    }

    private fun GattServerTransport.advertisingWanted(): Boolean = peek("advertisingWanted") as Boolean

    /** [central] writes [record] as one LF1 record, unit by unit, on the companion-to-gateway characteristic. */
    private fun write(server: BluetoothGattServer, central: BluetoothDevice, record: ByteArray) {
        val ch = server.getService(GattServerTransport.SERVICE).getCharacteristic(GattServerTransport.COMPANION_TO_GATEWAY)
        for (unit in LinkFraming.encode(LinkFraming.Channel.CONTROL, 0, record, GattServerTransport.DEFAULT_ATT_MTU - 3)) {
            shadowOf(server).gattServerCallback.onCharacteristicWriteRequest(central, 1, ch, false, false, 0, unit)
        }
        idle()
    }

    /** A gateway that lost its pin and has no window open: it can run no handshake (newHandshake gives null). */
    private object NoKeys : NoiseKeyring {
        override fun initiatorMode() = NoiseMode.RECONNECT
        override fun newHandshake(mode: NoiseMode, initiator: Boolean, prologue: ByteArray): NoiseHandshakeEngine? = null
        override fun pairingBinding(): ByteArray? = null
    }

    /**
     * The refusal drop through the gateway app's session (LINK.md section 6, the refusal contract before READY): a
     * gateway with no pinned key refuses a RECONNECT message 1 (`cannot run RECONNECT`) and sends nothing, and the
     * driver's closeConnection reaches GattServerTransport.disconnectCentral through GatewayLinkSession's port: the
     * cancel and the service change at once, with no notification before or after. Over the real NoiseLinkAuthenticator
     * with a keyring stub that holds no keys (the app's Keystore-sealed keyring is not built here); the transport's
     * events reach the session through the test's copy of LinkTestController's listener ([ToSession]). Host-tested only
     * (Robolectric).
     */
    @Test
    fun aRefusedHandshakeDropsTheCentralThroughTheSession() {
        val rec = Recorder()
        val events = SessionLines()
        val toSession = ToSession(rec)
        val main = Handler(Looper.getMainLooper())
        val tr = GattServerTransport(app, main, toSession, autoAdvertise = false)
        val session = GatewayLinkSession(
            main, tr, "0.1.0 (1)", capabilities = { emptyList() }, events = events,
            authenticator = NoiseLinkAuthenticator(NoKeys),
        )
        toSession.session = session
        assertTrue(tr.start(LinkTestController.discoveryInfo()))
        val server = tr.server()!!
        serviceAdded(server)
        session.start()
        idle()
        val central = adapter.getRemoteDevice(ByteArray(6)) // a placeholder device, no real address
        connectAndSubscribe(server, central)
        assertFalse(tr.advertisingWanted())
        val before = rec.lines.size
        ScriptedServer.calls.clear()

        // An iPhone that still pins this gateway: its KK message 1 (mode byte, then bytes the gateway never reads).
        write(server, central, byteArrayOf(NoiseMode.RECONNECT.wire.toByte()) + ByteArray(48) { 0x55 })
        assertTrue(events.lines.joinToString("\n"), events.lines.contains("LK1 handshake failed: cannot run RECONNECT"))
        assertEquals("no record, then the drop at once", dropCalls, ScriptedServer.calls)
        assertTrue(shadowOf(server).isConnectionCancelled(central))
        assertEquals(listOf("disconnecting the central", serviceChanged), rec.lines.drop(before))
        idleFor(1_000)
        assertEquals("nothing is sent later either", dropCalls, ScriptedServer.calls)
        assertFalse(rec.lines.any { it.startsWith("error") })
        tr.close()
    }

    /**
     * The gateway app's LK1 session over this transport, wired through the test's copy of LinkTestController's listener
     * ([ToSession]; a development session without keys, enough for the pause): after a central's failed negotiation the
     * session pauses 500 ms, and nothing the transport reports during the pause ends it early: the drop at the drain's
     * bound, the central leaving, the service registered again, a central connecting and subscribing again (the driver
     * closes that connection) and writing a record that reaches nobody, a transport error. Only
     * GatewayLinkSession.resumeDiscoveryNow ends a pause early, which only the gateway's Pair calls (MainActivity,
     * LinkTestController): after the next failure, at once. Host-tested only (Robolectric).
     */
    @Test
    fun onlyTheGatewaysOwnUiEndsTheSessionsIdlePauseEarly() {
        val rec = Recorder()
        val events = SessionLines()
        val toSession = ToSession(rec)
        val main = Handler(Looper.getMainLooper())
        val tr = GattServerTransport(app, main, toSession, autoAdvertise = false)
        val session = GatewayLinkSession(main, tr, "0.1.0 (1)", capabilities = { emptyList() }, events = events)
        toSession.session = session
        assertTrue(tr.start(LinkTestController.discoveryInfo()))
        val server = tr.server()!!
        serviceAdded(server)
        session.start()
        idle()
        assertTrue("the session advertises", tr.advertisingWanted())
        val central = adapter.getRemoteDevice(ByteArray(6)) // a placeholder device, no real address

        // The central connects, subscribes and sends a record that is no EV1 envelope: a definitive NEGOTIATE failure.
        fun failedNegotiation() {
            connectAndSubscribe(server, central)
            assertFalse(tr.advertisingWanted())
            write(server, central, byteArrayOf(0x7F, 0x7F, 0x7F))
        }

        failedNegotiation()
        assertTrue(events.lines.joinToString("\n"), events.lines.contains("LK1 waiting for a new connection in 500 ms (failure 1 in a row)"))
        assertFalse(tr.advertisingWanted())
        idleFor(DRAIN_BEFORE_DISCONNECT_MS) // the drain's bound: the drop
        shadowOf(server).notifyDisconnection(central)
        idle()
        serviceAdded(server)
        connectAndSubscribe(server, central) // the driver closes this connection: no session during the pause
        assertTrue(events.lines.joinToString("\n"), events.lines.contains("LK1 connection in DISCONNECTED: closed"))
        write(server, central, byteArrayOf(0x7F))
        toSession.onTransportError("notification failed with status 257")
        shadowOf(server).notifyDisconnection(central)
        idle()
        serviceAdded(server)
        idleFor(500 - DRAIN_BEFORE_DISCONNECT_MS - 1)
        assertFalse("the pause runs its full 500 ms: ${events.lines}", tr.advertisingWanted())
        idleFor(1)
        assertTrue("advertising again at the pause's end", tr.advertisingWanted())

        failedNegotiation()
        assertTrue(events.lines.joinToString("\n"), events.lines.contains("LK1 waiting for a new connection in 1000 ms (failure 2 in a row)"))
        idleFor(DRAIN_BEFORE_DISCONNECT_MS)
        shadowOf(server).notifyDisconnection(central)
        idle()
        serviceAdded(server)
        assertFalse(tr.advertisingWanted())
        session.resumeDiscoveryNow("pairing window opened") // LinkTestController's, after the gateway's Pair opened a window
        idle()
        assertTrue("advertising again at once", tr.advertisingWanted())
        assertTrue(tr.advertisingAsked())
        assertEquals(
            listOf("LK1 idle pause ended (pairing window opened) after 2 failure(s) in a row"),
            events.lines.filter { it.startsWith("LK1 idle pause ended") },
        )
        tr.close()
    }

    /** LinkTestController is process-wide ([LinkTestController.get]); Robolectric keeps static state between tests. */
    private fun newControllerProcess() {
        LinkTestController::class.java.getDeclaredField("instance").apply { isAccessible = true }.set(null, null)
    }

    private fun LinkTestController.peek(name: String): Any? =
        LinkTestController::class.java.getDeclaredField(name).apply { isAccessible = true }.get(this)

    /**
     * The same rule through the real LinkTestController, on its own link thread (`sc-gatt`): a debug build's SESSION
     * with the opt-in (`sc_link_unauthenticated`, a development session without keys). The transport's events reach the
     * session through the controller's own listener, and none of them ends the pause early: the drop at the drain's
     * bound, the central leaving, the service registered again, a central connecting and subscribing again and writing
     * a record, a transport error. Only LinkTestController.resumeDiscoveryNow does (MainActivity calls it after its
     * Pair opened a window: MainActivityPairTest). Host-tested only (Robolectric).
     */
    @Test
    fun onlyTheControllersResumeEndsTheRunningSessionsIdlePause() {
        newControllerProcess()
        val controller = LinkTestController.get(app)
        val linkThread: HandlerThread
        try {
            controller.allowUnauthenticated = true
            assertTrue(controller.start(LinkTestController.Mode.SESSION))
            linkThread = controller.peek("thread") as HandlerThread
            val looper = linkThread.looper
            fun linkIdle() = shadowOf(looper).idle()
            fun linkIdleFor(ms: Long) = shadowOf(looper).idleFor(Duration.ofMillis(ms))
            fun log() = controller.state.value.log
            linkIdle()
            val tr = controller.peek("transport") as GattServerTransport
            val server = tr.server()!!
            val callback = shadowOf(server).gattServerCallback
            callback.onServiceAdded(BluetoothGatt.GATT_SUCCESS, server.getService(GattServerTransport.SERVICE))
            linkIdle()
            assertTrue("the session advertises: ${log()}", tr.advertisingWanted())
            val central = adapter.getRemoteDevice(ByteArray(6)) // a placeholder device, no real address
            val cccd = server.getService(GattServerTransport.SERVICE)
                .getCharacteristic(GattServerTransport.GATEWAY_TO_COMPANION).getDescriptor(GattServerTransport.CCCD)
            val toGateway = server.getService(GattServerTransport.SERVICE).getCharacteristic(GattServerTransport.COMPANION_TO_GATEWAY)
            fun connectAndSubscribe() {
                shadowOf(server).notifyConnection(central)
                linkIdle()
                callback.onDescriptorWriteRequest(central, 1, cccd, false, true, 0, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE)
                linkIdle()
            }
            fun write(record: ByteArray) {
                for (unit in LinkFraming.encode(LinkFraming.Channel.CONTROL, 0, record, GattServerTransport.DEFAULT_ATT_MTU - 3)) {
                    callback.onCharacteristicWriteRequest(central, 1, toGateway, false, false, 0, unit)
                }
                linkIdle()
            }
            fun leave() {
                shadowOf(server).notifyDisconnection(central)
                linkIdle()
                callback.onServiceAdded(BluetoothGatt.GATT_SUCCESS, server.getService(GattServerTransport.SERVICE))
                linkIdle()
            }
            fun failedNegotiation() {
                connectAndSubscribe()
                assertFalse(tr.advertisingWanted())
                write(byteArrayOf(0x7F, 0x7F, 0x7F)) // no EV1 envelope: a definitive NEGOTIATE failure
            }

            failedNegotiation()
            assertTrue(log().joinToString("\n"), log().contains("LK1 waiting for a new connection in 500 ms (failure 1 in a row)"))
            linkIdleFor(DRAIN_BEFORE_DISCONNECT_MS) // the drain's bound: the drop
            leave()
            connectAndSubscribe() // the driver closes this connection: no session during the pause
            assertTrue(log().joinToString("\n"), log().contains("LK1 connection in DISCONNECTED: closed"))
            write(byteArrayOf(0x7F))
            val listener = controller.peek("listener") as GattServerTransport.Listener
            Handler(looper).post { listener.onTransportError("notification failed with status 257") }
            linkIdle()
            leave()
            linkIdleFor(500 - DRAIN_BEFORE_DISCONNECT_MS - 1)
            assertFalse("the pause runs its full 500 ms: ${log()}", tr.advertisingWanted())
            linkIdleFor(1)
            assertTrue("advertising again at the pause's end", tr.advertisingWanted())

            failedNegotiation()
            assertTrue(log().joinToString("\n"), log().contains("LK1 waiting for a new connection in 1000 ms (failure 2 in a row)"))
            linkIdleFor(DRAIN_BEFORE_DISCONNECT_MS)
            leave()
            assertFalse(tr.advertisingWanted())
            controller.resumeDiscoveryNow("pairing window opened") // MainActivity's, once the gateway's Pair opened a window
            linkIdle()
            assertTrue("advertising again at once", tr.advertisingWanted())
            assertEquals(
                listOf("LK1 idle pause ended (pairing window opened) after 2 failure(s) in a row"),
                log().filter { it.startsWith("LK1 idle pause ended") },
            )
        } finally {
            val t = controller.peek("thread") as HandlerThread?
            controller.stop()
            t?.join(5_000)
            newControllerProcess()
        }
        assertFalse("the link thread ended", linkThread.isAlive)
    }
}
