package com.example.simcompanion.gateway.link

import android.annotation.SuppressLint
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
import android.bluetooth.le.BluetoothLeAdvertiser
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Handler
import android.os.ParcelUuid
import com.example.simcompanion.protocol.BleIdentifiers
import com.example.simcompanion.protocol.BoundedUnitQueue
import com.example.simcompanion.protocol.LinkPolicy
import com.example.simcompanion.protocol.UnitTransport
import java.util.UUID

/**
 * The gateway's GATT peripheral (packages/protocol/LINK.md section 6): advertises the service,
 * serves the three characteristics, and carries LF1 units as one write (companion → gateway) or
 * one notification (gateway → companion) each.
 *
 * Threading: every platform callback is re-posted to [handler]; all state, the [UnitTransport]
 * calls and the [Listener] calls happen on that one thread. Callers create it there.
 *
 * Flow control: Android allows one outstanding notification per connection. Outgoing units wait
 * in a [BoundedUnitQueue] and are sent one at a time, the next after `onNotificationSent`. A full
 * queue throws from [send] (the link is then failed, never grown). A drop of the central waits for the units queued or
 * in flight at most [DRAIN_BEFORE_DISCONNECT_MS] ([disconnectCentral]), unless a unit for it was lost.
 *
 * Trust: none. Only one central is served at a time; the central is not identified or authorized
 * here (the ADR-0005 handshake does that, above this layer). Nothing about the central (address,
 * name) is logged or reported.
 *
 * Adapter power: from a successful [start] to [close] the transport listens to the phone's own Bluetooth adapter
 * (`ACTION_STATE_CHANGED`, on [handler]; registered before [start] reads the adapter's state, so no change is missed).
 * A GATT server ended by the adapter going off never calls back, so without this the transport kept a dead server and
 * central and never advertised again after Bluetooth came back (device run 20261205-125741 B4). Going off drops the
 * central (reported as a disconnect) and closes the server; coming on opens a new server (tried again after
 * [ADAPTER_ON_RETRY_MS] if refused, at once or later by onServiceAdded, then an error naming Stop/Start), and
 * advertising resumes once its service is registered, if wanted. Each server has its own callback; events of a server
 * already closed are dropped. Advertising is not attempted while the adapter is not ON.
 *
 * Advertising registration: the framework's BluetoothLeAdvertiser (API 36) keeps [advertiseCallback] registered until
 * stopAdvertising, also after it reported the start failed and when its start threw after registering; a start with a
 * callback still registered is refused with ADVERTISE_FAILED_ALREADY_STARTED. So the registration is released after
 * every failed start and whenever advertising stops (adapter off included), whatever [advertising] says, and a refusal
 * as already started is released and started once more (never twice in a row).
 *
 * Status: host-tested only (Robolectric), not yet run on the phones; to be checked in the B4 re-run (off with a central
 * connected, off while advertising with no central, LT1 echo, Stop while off).
 */
@SuppressLint("MissingPermission") // LinkTestController checks BLUETOOTH_CONNECT/ADVERTISE before start()
class GattServerTransport(
    private val context: Context,
    private val handler: Handler,
    private val listener: Listener,
    /**
     * True: advertise whenever no central is connected (LT1 echo test). False: advertise only while
     * [setAdvertising] asks for it (the LK1 driver decides, LINK.md section 5.1).
     */
    private val autoAdvertise: Boolean = true,
    maxQueuedUnits: Int = MAX_QUEUED_UNITS,
    maxQueuedBytes: Int = MAX_QUEUED_BYTES,
) : UnitTransport {

    /** What the transport does on a `BluetoothAdapter.ACTION_STATE_CHANGED` broadcast ([adapterStep]). */
    enum class AdapterStep { GO_DOWN, COME_UP, IGNORE }

    interface Listener {
        fun onAdvertising(active: Boolean, errorCode: Int?)
        fun onCentralConnected()
        fun onSubscribed(enabled: Boolean)
        fun onMtu(mtu: Int)
        fun onCentralDisconnected()
        fun onTransportError(reason: String)
        /** Something worth logging that is not an error. */
        fun onNote(line: String) {}
    }

    companion object {
        const val DEFAULT_ATT_MTU = 23
        /** ATT attribute values are at most 512 bytes, whatever the MTU (Core spec Vol 3 Part F 3.2.9). */
        const val MAX_ATTRIBUTE_VALUE_BYTES = 512
        /** Enough for the largest LF1 record fragmented at the smallest MTU, with room to spare. */
        const val MAX_QUEUED_UNITS = 8_192
        const val MAX_QUEUED_BYTES = 262_144
        private const val BUSY_RETRY_MS = 5L

        /**
         * A central that connects but does not enable notifications within this time is dropped. On
         * 2026-12-04 the gateway app was force-stopped while the LE link stayed up; the restarted app
         * was told of the old central, which never subscribed again (TEST_RESULTS #82). A healthy
         * central subscribes about 1.5 s after connecting (TEST_RESULTS #79). The protocol's GATT setup limit
         * (constants.json `link.timeouts_ms.gatt_setup`, LINK.md 5.1 "Transport guards"): 10 s until EV-B04-BG-3 F12, where a slow
         * iPhone subscribed 9.7 s after connecting and another was cut 0.2 s after its own link up.
         */
        const val SUBSCRIBE_TIMEOUT_MS = LinkPolicy.GATT_SETUP_TIMEOUT_MS.toLong()

        /**
         * The longest [disconnectCentral] waits for units already queued or in flight to the subscribed central before it
         * drops it (ADR-0005 amendment 2026-12-06, item 5, PROPOSED; LINK.md section 6). Normally those are the sealed
         * Close(PROTOCOL_ERROR) or Close(SHUTDOWN) the driver queued just before the drop; they can also be units of
         * PAIRING message 2, unauthenticated, when a central wrote message 3 before all of message 2 had left and that
         * message 3 failed (the transport cannot tell them apart; LINK.md section 6 records this residual). Local to the
         * gateway, never on the wire: one unit leaves per connection interval (7.5-50 ms), so a Close of a few units
         * fits. Not measured on the phones (device check D10).
         */
        const val DRAIN_BEFORE_DISCONNECT_MS = 250L

        /**
         * Waits before the 2nd, 3rd and 4th try to open the GATT server after the adapter came on, when a try is refused
         * (openGattServer null, addService refused, or the service refused later by onServiceAdded with an error status);
         * after the 4th the gateway stays dark until Stop/Start.
         */
        val ADAPTER_ON_RETRY_MS = listOf(1_000L, 2_000L, 4_000L)

        val SERVICE: UUID = UUID.fromString(BleIdentifiers.SERVICE_UUID)
        val COMPANION_TO_GATEWAY: UUID = UUID.fromString(BleIdentifiers.CHARACTERISTIC_COMPANION_TO_GATEWAY_UUID)
        val GATEWAY_TO_COMPANION: UUID = UUID.fromString(BleIdentifiers.CHARACTERISTIC_GATEWAY_TO_COMPANION_UUID)
        val DISCOVERY_INFO: UUID = UUID.fromString(BleIdentifiers.CHARACTERISTIC_DISCOVERY_INFO_UUID)
        val CCCD: UUID = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")

        /**
         * The adapter-power decision (device run 20261205-125741 B4), pure for the host tests: TURNING_OFF or OFF takes a
         * running transport down once; ON brings it up once after that. TURNING_ON, repeated states and anything after
         * [close] are ignored.
         */
        fun adapterStep(state: Int, bluetoothOn: Boolean, closed: Boolean): AdapterStep = when {
            closed -> AdapterStep.IGNORE
            bluetoothOn && (state == BluetoothAdapter.STATE_TURNING_OFF || state == BluetoothAdapter.STATE_OFF) -> AdapterStep.GO_DOWN
            !bluetoothOn && state == BluetoothAdapter.STATE_ON -> AdapterStep.COME_UP
            else -> AdapterStep.IGNORE
        }
    }

    private val manager: BluetoothManager? = context.getSystemService(BluetoothManager::class.java)
    private var server: BluetoothGattServer? = null
    private var advertiser: BluetoothLeAdvertiser? = null
    private var advertising = false
    private var serviceReady = false
    private var advertisingWanted = autoAdvertise
    private var gatewayToCompanion: BluetoothGattCharacteristic? = null
    private var discoveryInfo: ByteArray = ByteArray(0)

    private var central: BluetoothDevice? = null
    private var subscribed = false
    /** Counts central connections, so a watchdog armed for one cannot act on a later one. */
    private var connectionSerial = 0
    private var mtu = DEFAULT_ATT_MTU
    private var inFlight = false
    private var retryScheduled = false
    private val queue = BoundedUnitQueue(maxQueuedUnits, maxQueuedBytes)
    private var receive: ((ByteArray) -> Unit)? = null
    private var closed = false

    /**
     * A drop of the central waits for its queued units ([disconnectCentral]). Ended, with [drainBound] removed from
     * [handler], by [endDrain] or [stopDrain]: an empty queue, the bound, a notification failure, the central turning
     * notifications off, the central's disconnect, adapter off, [close].
     */
    private var draining = false
    private val drainBound = Runnable { endDrain("$DRAIN_BEFORE_DISCONNECT_MS ms passed, ${unsentUnits()} unit(s) not sent") }

    /**
     * A unit for the current central was lost: a notification to it failed or was refused, or [send] could not queue one
     * (queue full, unit too large). The units after it can no longer arrive in order, so a drop asked from then on does
     * not wait ([disconnectCentral]). Cleared when a central connects.
     */
    private var unitLostOnLink = false

    /**
     * The adapter is on ([adapterStep]); set by a successful [start] and at ON, also while [server] could not be opened
     * yet (the retries of [adapterOn]).
     */
    private var bluetoothOn = false
    private var powerReceiverRegistered = false

    /**
     * The current server's number: each [openServer] gives its callback a new one; [adapterOff], a failed try and
     * [close] move past it. An event of an older (closed) server, even one already posted to [handler], is dropped.
     */
    private var serverGen = 0

    /**
     * The try of [openAfterAdapterOn] whose server waits for its first onServiceAdded, else 0. addService returning true
     * only queues the service: the platform can still refuse it there, and that try is then refused like the others.
     * Cleared by that first onServiceAdded (a later one, after [resetService], is not part of the try) and by [dropServer].
     */
    private var adapterOnTryAwaitingService = 0

    /**
     * The start in progress is the one more start after a refusal as already started ([advertisingStartFailed]). Set or
     * cleared by each start asked of the platform, so each new start has its own one more start; cleared by its failure.
     */
    private var startAfterAlreadyStarted = false

    /**
     * This open transport has no GATT service and nothing will register one by itself: the adapter-on tries ran out
     * ([adapterOnTryRefused]), or a service registered again by [resetService] was refused (addService, or onServiceAdded
     * with an error status). Nothing advertises or connects until Stop/Start, or until a later adapter ON registers a new
     * server's service. Set before that error is reported, so the listener's onTransportError can read it (the D17
     * preview shell offers the restart: LinkTestController.State.transportDown, review AND-R3-1); cleared at adapter ON
     * (new tries begin) and when a service is registered. A failed notification leaves the service registered: not set.
     * Read on [handler].
     */
    var serviceLost = false
        private set

    override val maxUnitBytes: Int get() = minOf(mtu - 3, MAX_ATTRIBUTE_VALUE_BYTES)

    val queuedUnits: Int get() = queue.size

    /**
     * Open the GATT server and start advertising once the service is registered. [info] is the
     * discovery-info characteristic's value: public, unauthenticated, no personal data.
     * Returns false (and reports why) when Bluetooth is unavailable or off, or the server or its service is refused at
     * once; a refused server is closed, and the adapter is not followed after a false return. A service refused later
     * (onServiceAdded with an error status) is reported as the error `onServiceAdded status N` and not tried again, as
     * before: this already returned true, and Stop/Start is the recovery. Only a server opened at adapter ON is tried
     * again then ([openAfterAdapterOn]).
     */
    fun start(info: ByteArray): Boolean {
        check(!closed) { "transport closed" }
        val adapter = manager?.adapter
        if (adapter == null) { listener.onTransportError("no Bluetooth adapter"); return false }
        // Follow the adapter before reading its state: a change from here on is delivered on [handler] after this returns.
        // Registered only after the server was opened, a TURNING_OFF in between was missed and the dead server kept (B4).
        followAdapter()
        if (!adapter.isEnabled) { stopFollowingAdapter(); listener.onTransportError("Bluetooth is off"); return false }
        discoveryInfo = info.copyOf()
        openServer()?.let { reason -> dropServer(); stopFollowingAdapter(); listener.onTransportError(reason); return false }
        bluetoothOn = true
        return true // advertising starts in onServiceAdded
    }

    private fun followAdapter() {
        context.registerReceiver(powerReceiver, IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED), null, handler, Context.RECEIVER_NOT_EXPORTED)
        powerReceiverRegistered = true
    }

    private fun stopFollowingAdapter() {
        if (!powerReceiverRegistered) return
        powerReceiverRegistered = false
        runCatching { context.unregisterReceiver(powerReceiver) }
    }

    /**
     * Open the GATT server, with a callback of its own ([serverGen]), and register the LK1 service. Null when done, else
     * why not. A server whose addService was refused stays in [server] (half open) for the caller to close.
     */
    private fun openServer(): String? {
        val gen = ++serverGen
        val gattServer = manager?.openGattServer(context, ServerCallback(gen)) ?: return "openGattServer returned null"
        server = gattServer
        if (!gattServer.addService(buildService())) return "addService refused"
        return null
    }

    /** Close [server], if any; events of it still to come, or already posted, are dropped ([serverGen]). */
    private fun dropServer() {
        serverGen++
        adapterOnTryAwaitingService = 0
        runCatching { server?.close() }
        server = null
    }

    /** `BluetoothAdapter.ACTION_STATE_CHANGED`, delivered on [handler] (registered with it in [start]). */
    private val powerReceiver = object : BroadcastReceiver() {
        override fun onReceive(c: Context, intent: Intent) {
            if (intent.action != BluetoothAdapter.ACTION_STATE_CHANGED || !powerReceiverRegistered) return
            when (adapterStep(intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, BluetoothAdapter.ERROR), bluetoothOn, closed)) {
                AdapterStep.GO_DOWN -> adapterOff()
                AdapterStep.COME_UP -> adapterOn()
                AdapterStep.IGNORE -> {}
            }
        }
    }

    /**
     * The adapter is going off: the central's link and the GATT server die with it, and neither reports anything (device
     * run 20261205-125741 B4: nothing logged at off; 77 s later a notification failed with code 28 and resetService ran
     * on the dead server, so serviceReady stayed false and the gateway never advertised again). The central is
     * forgotten before the driver is told, so the driver's closeConnection finds none and resetService does not run.
     * The advertising flag is cleared and the advertiser's registration of the callback released ([stopAdvertising]
     * releases it whatever the flag says, so also one left by a failed start), so advertising can start again at ON.
     */
    private fun adapterOff() {
        bluetoothOn = false
        stopDrain() // the link is gone with the adapter: no resetService on the dead server, only the cancel below
        val hadCentral = central
        hadCentral?.let { d -> runCatching { server?.cancelConnection(d) } }
        central = null
        subscribed = false
        inFlight = false
        queue.clear()
        connectionSerial++ // disarms the subscribe watchdog
        runCatching { stopAdvertising() } // the platform may refuse once the adapter is no longer ON
        advertising = false
        advertiser = null
        serviceReady = false
        dropServer() // also ends a retry of adapterOn still waiting
        listener.onNote("adapter off: link lost, GATT server closed (central=${if (hadCentral != null) "yes" else "no"})")
        if (hadCentral != null) listener.onCentralDisconnected()
    }

    /** The adapter is on again: a new GATT server; onServiceAdded advertises if wanted (else the driver's next request). */
    private fun adapterOn() {
        bluetoothOn = true
        serviceLost = false // new tries begin
        openAfterAdapterOn(1)
    }

    /**
     * Try [attempt] (1 at ON) to open the server after the adapter came on. A refused try is closed and tried again after
     * [ADAPTER_ON_RETRY_MS] ([adapterOnTryRefused]); so is a try whose service the platform refuses later, in the
     * server's first onServiceAdded ([adapterOnTryAwaitingService]). One line per try; after the last refused one an error.
     */
    private fun openAfterAdapterOn(attempt: Int) {
        val attempts = ADAPTER_ON_RETRY_MS.size + 1
        val reason = openServer()
        if (reason == null) {
            adapterOnTryAwaitingService = attempt
            listener.onNote(if (attempt == 1) "adapter on: GATT server opened again" else "adapter on: GATT server opened again (attempt $attempt of $attempts)")
            return
        }
        adapterOnTryRefused(attempt, reason)
    }

    /**
     * Try [attempt] of [openAfterAdapterOn] was refused for [reason]: its server, if any, is closed, and the next try waits
     * [ADAPTER_ON_RETRY_MS]; the wait ends without a try once the transport is closed, the adapter went off or a server is
     * open (each moves [serverGen] past the one captured here). After the last try the error names Stop/Start.
     */
    private fun adapterOnTryRefused(attempt: Int, reason: String) {
        val attempts = ADAPTER_ON_RETRY_MS.size + 1
        dropServer() // a half-open server (addService or its service refused) is closed before the next try
        if (attempt >= attempts) {
            serviceLost = true // the last try: dark until Stop/Start
            listener.onTransportError("adapter on: GATT server not opened ($reason; attempt $attempt of $attempts): Stop/Start is the manual recovery")
            return
        }
        val waitMs = ADAPTER_ON_RETRY_MS[attempt - 1]
        listener.onNote("adapter on: GATT server not opened ($reason; attempt $attempt of $attempts), next attempt in $waitMs ms")
        val gen = serverGen
        handler.postDelayed({
            if (!closed && bluetoothOn && server == null && gen == serverGen) openAfterAdapterOn(attempt + 1)
        }, waitMs)
    }

    /** The LK1 GATT service: companion-to-gateway writes, gateway-to-companion notifications, discovery info. */
    private fun buildService(): BluetoothGattService {
        val service = BluetoothGattService(SERVICE, BluetoothGattService.SERVICE_TYPE_PRIMARY)
        service.addCharacteristic(
            BluetoothGattCharacteristic(
                COMPANION_TO_GATEWAY,
                BluetoothGattCharacteristic.PROPERTY_WRITE or BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE,
                BluetoothGattCharacteristic.PERMISSION_WRITE,
            ),
        )
        val notify = BluetoothGattCharacteristic(
            GATEWAY_TO_COMPANION,
            BluetoothGattCharacteristic.PROPERTY_NOTIFY,
            0,
        )
        notify.addDescriptor(
            BluetoothGattDescriptor(CCCD, BluetoothGattDescriptor.PERMISSION_READ or BluetoothGattDescriptor.PERMISSION_WRITE),
        )
        service.addCharacteristic(notify)
        gatewayToCompanion = notify
        service.addCharacteristic(
            BluetoothGattCharacteristic(
                DISCOVERY_INFO,
                BluetoothGattCharacteristic.PROPERTY_READ,
                BluetoothGattCharacteristic.PERMISSION_READ,
            ),
        )
        return service
    }

    override fun send(unit: ByteArray) {
        check(!closed) { "transport closed" }
        try {
            require(unit.size <= maxUnitBytes) { "unit of ${unit.size} bytes exceeds the payload limit $maxUnitBytes" }
            queue.offer(unit) // throws TransportOverflowException when full
        } catch (e: RuntimeException) {
            // Its caller drops the link (GatewayLinkSession's "LK1 send failed", with the connection still attached, so
            // later units would follow the gap): that drop does not wait.
            unitLostOnLink = true // a unit not queued
            throw e
        }
        pump()
    }

    override fun onReceive(handler: (ByteArray) -> Unit) {
        receive = handler
    }

    /**
     * Advertise or stop (only with `autoAdvertise = false`). A request made before the GATT service
     * is registered takes effect once it is; while a central is connected nothing is advertised.
     */
    fun setAdvertising(on: Boolean) {
        advertisingWanted = on
        if (on) {
            if (serviceReady && central == null) startAdvertising()
        } else {
            stopAdvertising()
        }
    }

    /**
     * Ask to drop the current central (e.g. after an LF1 error or a refused handshake): `cancelConnection`, then at once
     * [resetService], so that a connected iPhone also sees a service change and ends its link. This is the gateway's half
     * of the refusal contract before a session exists (LINK.md 5.2 "Failure" and section 6; ADR-0005 amendment
     * 2026-12-06, decision 1): a refused message 1 is answered by no record, only by this drop, in the driver turn of
     * the failure and the same for every cause; nothing in it says why. Advertising resumes once the central has
     * disconnected and the service is registered again, if wanted. On the phones the central (iPhone) stayed connected
     * after a cancel alone until its own timeout (EV-B02-LK1N-2), so the note records each request for the device
     * evidence. Host test: GattServerTransportAdapterPowerTest.aDroppedCentralSeesTheServiceChangeAtOnce.
     *
     * Bounded drain (ADR-0005 amendment 2026-12-06, item 5, PROPOSED): when the central is subscribed and units are
     * queued or in flight, the drop waits until onNotificationSent leaves nothing queued or in flight, or
     * [DRAIN_BEFORE_DISCONNECT_MS] passes, whichever comes first, so that they leave before the service change ends the
     * iPhone's link. Normally those units are the sealed Close(PROTOCOL_ERROR) or Close(SHUTDOWN) queued by the driver
     * just before it dropped the connection. They can also be unauthenticated units of PAIRING message 2: a central that
     * writes message 3 before all of message 2 has left makes the refusal of that message 3 wait, at most
     * [DRAIN_BEFORE_DISCONNECT_MS], for them (this transport cannot tell them from sealed units; LINK.md section 6
     * records this residual). A notification failure (reported as before) ends the wait at once with the drop, and so
     * does the central turning notifications off (reported as before; nothing more can leave, as for a central not
     * subscribed); the central's disconnect ends it with no drop (nothing to drop, and advertising resumes at once if
     * wanted); adapter off and [close] end it with no service change (each cancels the central as it did before the
     * drain, with no [resetService]).
     * Nothing queued (every refusal of a message 1, and normally that of a PAIRING message 3), a central not subscribed,
     * or one for which a unit was already lost ([unitLostOnLink]: a notification failed or was refused, or [send] could
     * not queue a unit, after which GatewayLinkSession asks for the drop with the connection still attached): the drop at
     * once, as before. A request during a wait changes nothing (the wait ends with the drop). The central stays the
     * connected one meanwhile: a second central is still cancelled and nothing is advertised. Host tests:
     * GattServerTransportAdapterPowerTest (disconnectWaitsForQueuedNotificationsAtMost250Ms and the drain tests after
     * it). Not run on the phones (device check D10).
     */
    fun disconnectCentral() {
        if (central == null || draining) return
        val unsent = unsentUnits()
        if (!subscribed || unitLostOnLink || unsent == 0) return dropCentral("disconnecting the central")
        draining = true
        listener.onNote("disconnecting the central once $unsent queued unit(s) are sent (at most $DRAIN_BEFORE_DISCONNECT_MS ms)")
        handler.postDelayed(drainBound, DRAIN_BEFORE_DISCONNECT_MS)
    }

    /** Units queued for the central or in flight to it. */
    private fun unsentUnits(): Int = queue.size + if (inFlight) 1 else 0

    /** Ask to cancel the central's connection and at once change the LK1 service ([resetService]); [note] says why. */
    private fun dropCentral(note: String) {
        central?.let {
            listener.onNote(note)
            server?.cancelConnection(it)
            resetService()
        }
    }

    /** End a drain of [disconnectCentral] ([why]) and drop the central now. */
    private fun endDrain(why: String) {
        if (!draining) return
        stopDrain()
        dropCentral("disconnecting the central ($why)")
    }

    /** End a drain of [disconnectCentral], if any, with no drop; its bound is removed from [handler]. */
    private fun stopDrain() {
        draining = false
        handler.removeCallbacks(drainBound)
    }

    /**
     * Remove the LK1 service and register it again. `cancelConnection` alone did not drop the iPhone: after the
     * gateway ended a session for a replayed record, the iPhone kept the link and only noticed by its own silence
     * timeout and grace, 35 s later (TEST_RESULTS #137; also EV-B02-LK1N-2). A service change reaches a connected
     * iPhone as `didModifyServices`, which ends its link at once (the same path as the gateway restart of #86). The
     * discovery info and advertising state are kept; advertising resumes in onServiceAdded or at the disconnect.
     * (Until the server held the link it had not opened, `cancelConnection` had no hold to release, which likely
     * explains #137; the service change is kept either way.)
     */
    private fun resetService() {
        val s = server ?: return
        val old = s.getService(SERVICE) ?: return
        serviceReady = false
        s.removeService(old)
        if (s.addService(buildService())) listener.onNote("GATT service registered again so the central sees the change")
        else { serviceLost = true; listener.onTransportError("addService refused") }
    }

    override fun close() {
        if (closed) return
        closed = true
        stopDrain() // its bound never runs on the closed server
        stopFollowingAdapter()
        stopAdvertising()
        central?.let { server?.cancelConnection(it) }
        serverGen++ // events of this server still to come, or already posted, are dropped
        server?.close()
        server = null
        central = null
        queue.clear()
        receive = null
    }

    private fun pump() {
        val device = central ?: return
        val characteristic = gatewayToCompanion ?: return
        val gattServer = server ?: return
        while (!inFlight && subscribed && !closed) {
            val unit = queue.peek() ?: return
            when (val rc = gattServer.notifyCharacteristicChanged(device, characteristic, false, unit)) {
                BluetoothStatusCodes.SUCCESS -> {
                    queue.poll()
                    inFlight = true
                }
                BluetoothStatusCodes.ERROR_GATT_WRITE_REQUEST_BUSY -> {
                    if (!retryScheduled) {
                        retryScheduled = true
                        handler.postDelayed({ retryScheduled = false; pump() }, BUSY_RETRY_MS)
                    }
                    return
                }
                else -> {
                    notificationFailed("notifyCharacteristicChanged returned $rc")
                    return
                }
            }
        }
    }

    /**
     * A notification was refused or failed: reported as before, then a drain of [disconnectCentral] ends with the drop.
     * In that order, so a listener that asks for the drop while told (the LT1 echo test) finds the drain still running and
     * the central is dropped once. A drop asked from here on, the session's own after the error included, is at once.
     */
    private fun notificationFailed(reason: String) {
        unitLostOnLink = true // a notification failed or was refused
        listener.onTransportError(reason)
        endDrain("a notification failed")
    }

    /** [afterAlreadyStarted]: the one more start after a refusal as already started ([advertisingStartFailed]). */
    private fun startAdvertising(afterAlreadyStarted: Boolean = false) {
        if (advertising || closed || !bluetoothOn) return
        val adapter = manager?.adapter
        // Turning off, before its broadcast reached powerReceiver (the old server can report the central's disconnect
        // first): there is no advertiser then, and that is not "not supported". Advertising follows the server at ON.
        if (adapter != null && adapter.state != BluetoothAdapter.STATE_ON) {
            listener.onNote("advertising not started: Bluetooth is ${adapterStateName(adapter.state)}")
            return
        }
        val adv = adapter?.bluetoothLeAdvertiser
        if (adv == null) { listener.onTransportError("BLE advertising not supported"); return }
        advertiser = adv
        val settings = AdvertiseSettings.Builder()
            .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_LOW_LATENCY)
            .setConnectable(true)
            .setTimeout(0)
            .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_MEDIUM)
            .build()
        // No device name and no TX power: only the service UUID (spec §11: discovery is untrusted
        // and must not expose personal data).
        val data = AdvertiseData.Builder()
            .setIncludeDeviceName(false)
            .setIncludeTxPowerLevel(false)
            .addServiceUuid(ParcelUuid(SERVICE))
            .build()
        advertising = true
        startAfterAlreadyStarted = afterAlreadyStarted
        try {
            adv.startAdvertising(settings, data, advertiseCallback)
        } catch (e: IllegalStateException) { // the adapter left ON after the check above
            advertising = false
            // The framework checks the adapter again after it registered the callback (startAdvertisingSet), so it can
            // throw with the callback still registered; every later start would be refused as already started.
            releaseRegistration() // a start that threw may have registered the callback
            listener.onNote("advertising not started: refused by the platform (IllegalStateException)")
        }
    }

    private fun adapterStateName(state: Int): String = when (state) {
        BluetoothAdapter.STATE_OFF -> "OFF"
        BluetoothAdapter.STATE_TURNING_ON -> "TURNING_ON"
        BluetoothAdapter.STATE_ON -> "ON"
        BluetoothAdapter.STATE_TURNING_OFF -> "TURNING_OFF"
        else -> "in state $state"
    }

    /**
     * Stop advertising. The platform's registration of [advertiseCallback] is released whatever [advertising] says: a
     * start that failed or threw can leave it registered while the flag is false ([releaseRegistration]).
     */
    private fun stopAdvertising() {
        val wasAdvertising = advertising
        advertising = false
        releaseRegistration() // whatever the flag says
        if (wasAdvertising) listener.onAdvertising(false, null)
    }

    /**
     * Release the platform's registration of [advertiseCallback] (`stopAdvertising`; nothing happens when it is not
     * registered). The framework's legacy advertiser (API 36) removes the callback only there: not when it reports a
     * failed start (its wrapper only posts onStartFailure), not when its start throws after registering, and at adapter
     * off only if the Bluetooth service goes away entirely. A start with the callback still registered is refused with
     * ADVERTISE_FAILED_ALREADY_STARTED, so without this one failed start kept the gateway dark until Stop/Start. False if
     * the platform threw.
     */
    private fun releaseRegistration(): Boolean {
        val adv = advertiser ?: return true // none since adapter off, where the registration was released
        return runCatching { adv.stopAdvertising(advertiseCallback) }.isSuccess
    }

    /**
     * The platform reported that the start failed with [errorCode] (on [handler]). The registration is released so that
     * a later start (the driver's next discovery, a central leaving, the next adapter ON) is not refused. A refusal as
     * already started while this transport was not advertising (it never starts twice) means a registration was left
     * behind: once released, advertising is started once more if it is still wanted when the posted refusal arrives
     * (discovery on, no central, the current server's service registered), and never again right after that one; each
     * new start has its own one more start. Otherwise the failure is reported as before (`onAdvertising(false, code)`),
     * then a note says whether the registration was released.
     */
    private fun advertisingStartFailed(errorCode: Int) {
        val wasStartAfterAlreadyStarted = startAfterAlreadyStarted
        startAfterAlreadyStarted = false
        advertising = false
        val released = releaseRegistration()
        if (errorCode == AdvertiseCallback.ADVERTISE_FAILED_ALREADY_STARTED && !wasStartAfterAlreadyStarted && released &&
            advertisingWanted && serviceReady && central == null && bluetoothOn && !closed
        ) {
            listener.onNote("advertising refused as already started: platform registration released, starting once more")
            startAdvertising(afterAlreadyStarted = true)
            return
        }
        listener.onAdvertising(false, errorCode)
        listener.onNote("advertising failed $errorCode: platform registration ${if (released) "released" else "not released (the platform threw)"}")
    }

    private val advertiseCallback = object : AdvertiseCallback() {
        override fun onStartSuccess(settingsInEffect: AdvertiseSettings?) {
            handler.post { if (advertising) listener.onAdvertising(true, null) }
        }

        override fun onStartFailure(errorCode: Int) {
            handler.post { advertisingStartFailed(errorCode) }
        }
    }

    private fun respond(device: BluetoothDevice, requestId: Int, needed: Boolean, status: Int, value: ByteArray? = null, offset: Int = 0) {
        if (needed) server?.sendResponse(device, requestId, status, offset, value)
    }

    /**
     * The callback of one server, numbered [gen] ([openServer]). Every event is re-posted to [handler] and dropped there
     * unless [gen] is still the current [serverGen]: the old and the new server shared one callback, so an event of the
     * server closed at adapter off (a connection, its onServiceAdded) could set the central or serviceReady after it.
     */
    private inner class ServerCallback(private val gen: Int) : BluetoothGattServerCallback() {
        private fun post(event: () -> Unit) {
            handler.post { if (gen == serverGen) event() }
        }

        /**
         * The service queued by addService is registered, or refused. The first one of a server opened at adapter ON
         * decides its try: a refusal is a refused try ([adapterOnTryRefused]), tried again, then the error naming
         * Stop/Start. Any other refusal (the server of the first [start], a service registered again by [resetService])
         * is reported as the error `onServiceAdded status N`, as before.
         */
        override fun onServiceAdded(status: Int, service: BluetoothGattService) {
            post {
                val adapterOnTry = adapterOnTryAwaitingService
                adapterOnTryAwaitingService = 0
                if (status == BluetoothGatt.GATT_SUCCESS) {
                    serviceReady = true
                    serviceLost = false
                    if (advertisingWanted && central == null) startAdvertising()
                } else if (adapterOnTry > 0) {
                    adapterOnTryRefused(adapterOnTry, "onServiceAdded status $status")
                } else {
                    serviceLost = true
                    listener.onTransportError("onServiceAdded status $status")
                }
            }
        }

        override fun onConnectionStateChange(device: BluetoothDevice, status: Int, newState: Int) {
            post {
                if (closed) return@post
                when (newState) {
                    BluetoothProfile.STATE_CONNECTED -> {
                        if (central == null) {
                            central = device
                            mtu = DEFAULT_ATT_MTU
                            subscribed = false
                            inFlight = false
                            unitLostOnLink = false
                            queue.clear()
                            stopAdvertising()
                            // Hold the link for this central. The iPhone opened it, so no app of ours held it, and
                            // Android's stack ended the whole LE link when its last L2CAP CoC channel closed:
                            // "l2c_link_timeout All channels closed", 7.6 s after the release (L2CAP run
                            // 20261205-095234). `connect` on a connected device registers this server as a user of
                            // the link (public API; the second STATE_CONNECTED it may report is ignored below);
                            // `cancelConnection` and `close()` release it.
                            listener.onNote(
                                if (server?.connect(device, false) == true) "holding the link for the central"
                                else "could not hold the link for the central",
                            )
                            listener.onCentralConnected()
                            val serial = ++connectionSerial
                            handler.postDelayed({
                                if (!closed && serial == connectionSerial && central == device && !subscribed) {
                                    listener.onNote("central did not subscribe within $SUBSCRIBE_TIMEOUT_MS ms: disconnecting it")
                                    server?.cancelConnection(device)
                                }
                            }, SUBSCRIBE_TIMEOUT_MS)
                        } else if (device != central) {
                            server?.cancelConnection(device) // one central at a time
                        }
                    }
                    BluetoothProfile.STATE_DISCONNECTED -> {
                        if (device == central) {
                            if (draining) {
                                stopDrain() // nothing left to drop; the service is unchanged, so advertising may resume now
                                listener.onNote("the central disconnected during the drain")
                            }
                            central = null
                            subscribed = false
                            inFlight = false
                            queue.clear()
                            listener.onCentralDisconnected()
                            // Wanted while a central was connected (the driver's discovery after a refused handshake,
                            // EV-B02-LK1N-2 N3) or always (autoAdvertise): advertise now, not at the next request. Not while
                            // resetService waits for onServiceAdded, which starts advertising itself.
                            if (advertisingWanted && serviceReady) startAdvertising()
                        }
                    }
                }
            }
        }

        override fun onMtuChanged(device: BluetoothDevice, mtu: Int) {
            post {
                if (device == central) {
                    this@GattServerTransport.mtu = mtu
                    listener.onMtu(mtu)
                }
            }
        }

        override fun onCharacteristicReadRequest(device: BluetoothDevice, requestId: Int, offset: Int, characteristic: BluetoothGattCharacteristic) {
            post {
                if (characteristic.uuid != DISCOVERY_INFO) {
                    respond(device, requestId, true, BluetoothGatt.GATT_READ_NOT_PERMITTED)
                } else if (offset > discoveryInfo.size) {
                    respond(device, requestId, true, BluetoothGatt.GATT_INVALID_OFFSET)
                } else {
                    respond(device, requestId, true, BluetoothGatt.GATT_SUCCESS, discoveryInfo.copyOfRange(offset, discoveryInfo.size), offset)
                }
            }
        }

        override fun onCharacteristicWriteRequest(
            device: BluetoothDevice,
            requestId: Int,
            characteristic: BluetoothGattCharacteristic,
            preparedWrite: Boolean,
            responseNeeded: Boolean,
            offset: Int,
            value: ByteArray?,
        ) {
            post {
                when {
                    device != central -> respond(device, requestId, responseNeeded, BluetoothGatt.GATT_WRITE_NOT_PERMITTED)
                    characteristic.uuid != COMPANION_TO_GATEWAY -> respond(device, requestId, responseNeeded, BluetoothGatt.GATT_WRITE_NOT_PERMITTED)
                    preparedWrite || offset != 0 -> respond(device, requestId, responseNeeded, BluetoothGatt.GATT_REQUEST_NOT_SUPPORTED)
                    value == null || value.isEmpty() -> respond(device, requestId, responseNeeded, BluetoothGatt.GATT_INVALID_ATTRIBUTE_LENGTH)
                    else -> {
                        respond(device, requestId, responseNeeded, BluetoothGatt.GATT_SUCCESS)
                        receive?.invoke(value)
                    }
                }
            }
        }

        override fun onDescriptorReadRequest(device: BluetoothDevice, requestId: Int, offset: Int, descriptor: BluetoothGattDescriptor) {
            post {
                if (descriptor.uuid == CCCD && device == central) {
                    val v = if (subscribed) BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE else BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE
                    respond(device, requestId, true, BluetoothGatt.GATT_SUCCESS, v)
                } else {
                    respond(device, requestId, true, BluetoothGatt.GATT_READ_NOT_PERMITTED)
                }
            }
        }

        override fun onDescriptorWriteRequest(
            device: BluetoothDevice,
            requestId: Int,
            descriptor: BluetoothGattDescriptor,
            preparedWrite: Boolean,
            responseNeeded: Boolean,
            offset: Int,
            value: ByteArray?,
        ) {
            post {
                if (descriptor.uuid != CCCD || descriptor.characteristic?.uuid != GATEWAY_TO_COMPANION || device != central) {
                    respond(device, requestId, responseNeeded, BluetoothGatt.GATT_WRITE_NOT_PERMITTED)
                    return@post
                }
                val enable = value != null && value.contentEquals(BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE)
                respond(device, requestId, responseNeeded, BluetoothGatt.GATT_SUCCESS)
                if (enable != subscribed) {
                    subscribed = enable
                    listener.onSubscribed(enable)
                }
                // Nothing more can leave once notifications are off: a drain ends with the drop now, as a drop asked
                // of a central not subscribed is at once (disconnectCentral), not at the bound.
                if (enable) pump() else endDrain("the central turned notifications off")
            }
        }

        override fun onNotificationSent(device: BluetoothDevice, status: Int) {
            post {
                if (device != central) return@post
                inFlight = false
                if (status != BluetoothGatt.GATT_SUCCESS) {
                    // A lost unit desynchronizes LF1 reassembly at the peer: fail the link.
                    notificationFailed("notification failed with status $status")
                    return@post
                }
                pump()
                if (draining && unsentUnits() == 0) endDrain("queued units sent")
            }
        }
    }
}
