package com.example.simcompanion.gateway.link

import android.app.Application
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattServer
import android.bluetooth.BluetoothManager
import android.content.Intent
import android.os.Handler
import android.os.Looper
import com.example.simcompanion.gateway.link.GattServerTransport.AdapterStep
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

/**
 * The gateway's own Bluetooth adapter going off and on (device run 20261205-125741 B4): before this, the transport heard
 * nothing at off, kept its dead GATT server and central, ran resetService on the dead server at the next send, and never
 * advertised again after Bluetooth came back; only Stop/Start recovered it.
 */
@RunWith(RobolectricTestRunner::class)
class GattServerTransportAdapterPowerTest {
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

    private fun idle() = shadowOf(Looper.getMainLooper()).idle()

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
        // after on (no onStartFailure comes when the adapter goes off).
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
}
