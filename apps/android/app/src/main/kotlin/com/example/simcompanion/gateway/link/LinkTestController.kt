package com.example.simcompanion.gateway.link

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Handler
import android.os.HandlerThread
import android.util.Log
import com.example.simcompanion.protocol.LinkEchoResponder
import com.example.simcompanion.protocol.ProtocolVersion
import com.example.simcompanion.protocol.RecordLink
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

/**
 * Gateway side of the LT1 BLE link test (packages/protocol/LINK.md section 8).
 *
 * DIAGNOSTICS ONLY and development builds only (BuildConfig.LINK_TEST_ENABLED). The GATT link it
 * opens has no ADR-0005 handshake: it is an unauthenticated transport test. Each connected central
 * gets a fresh [RecordLink] whose records are echoed back by [LinkEchoResponder]; the gateway reads,
 * stores and forwards nothing else. Nothing identifying the central is logged.
 *
 * One instance per process ([get]), run by [LinkTestService] so that it keeps working while the
 * app is not on screen; the activity only observes [state] and starts or stops the service.
 */
class LinkTestController private constructor(private val context: Context) {
    enum class Phase { IDLE, STARTING, ADVERTISING, CONNECTED, SUBSCRIBED, STOPPED, FAILED }

    data class State(
        val phase: Phase = Phase.IDLE,
        val mtu: Int = GattServerTransport.DEFAULT_ATT_MTU,
        val maxUnitBytes: Int = GattServerTransport.DEFAULT_ATT_MTU - 3,
        val connections: Int = 0,
        val recordsEchoed: Long = 0,
        val bytesEchoed: Long = 0,
        val lastError: String? = null,
        val log: List<String> = emptyList(),
    )

    companion object {
        const val TAG = "SCLinkTest"
        private const val MAX_LOG_LINES = 60
        val REQUIRED_PERMISSIONS = arrayOf(Manifest.permission.BLUETOOTH_ADVERTISE, Manifest.permission.BLUETOOTH_CONNECT)

        /** Requested with the Bluetooth permissions so the service notification is visible; not required. */
        const val NOTIFICATION_PERMISSION = Manifest.permission.POST_NOTIFICATIONS

        @Volatile private var instance: LinkTestController? = null

        fun get(context: Context): LinkTestController =
            instance ?: synchronized(this) {
                instance ?: LinkTestController(context.applicationContext).also { instance = it }
            }

        /** Public, unauthenticated discovery-info value: protocol identifiers only, no personal data. */
        fun discoveryInfo(): ByteArray =
            "{\"lt\":1,\"lf\":1,\"pv\":\"${ProtocolVersion.MAJOR}.${ProtocolVersion.MINOR}\",\"role\":\"gateway\",\"auth\":\"none\"}"
                .toByteArray(Charsets.US_ASCII)
    }

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()

    private var thread: HandlerThread? = null
    private var handler: Handler? = null
    private var transport: GattServerTransport? = null
    private var echo: LinkEchoResponder? = null
    private var echoedBefore = 0L
    private var bytesBefore = 0L

    fun hasPermissions(): Boolean = REQUIRED_PERMISSIONS.all {
        context.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED
    }

    /** Errors found before the controller runs (permissions, service start refused). */
    fun reportError(reason: String) = fail(reason)

    fun start() {
        if (thread != null) return
        if (!hasPermissions()) {
            fail("Bluetooth permissions not granted")
            return
        }
        val t = HandlerThread("sc-gatt").also { it.start() }
        val h = Handler(t.looper)
        thread = t
        handler = h
        echoedBefore = 0
        bytesBefore = 0
        _state.value = State(phase = Phase.STARTING)
        log("start: GATT server, unauthenticated link test")
        h.post {
            val tr = GattServerTransport(context, h, listener)
            transport = tr
            if (!tr.start(discoveryInfo())) set { it.copy(phase = Phase.FAILED) }
        }
    }

    fun stop() {
        val h = handler ?: return
        h.post {
            transport?.close()
            transport = null
            echo = null
            log("stopped")
            set { it.copy(phase = Phase.STOPPED) }
            thread?.quitSafely()
        }
        thread = null
        handler = null
    }

    private val listener = object : GattServerTransport.Listener {
        override fun onAdvertising(active: Boolean, errorCode: Int?) {
            if (active) {
                log("advertising service")
                set { it.copy(phase = Phase.ADVERTISING) }
            } else if (errorCode != null) {
                fail("advertising failed: code $errorCode")
            }
        }

        override fun onCentralConnected() {
            val tr = transport ?: return
            // A new session: new RecordLink, so LF1 record sequence numbers restart at 0.
            val responder = LinkEchoResponder(RecordLink(tr))
            responder.onEchoed = { _, _ -> publishCounts() }
            responder.onFailure = { reason ->
                fail("link failed: $reason")
                tr.disconnectCentral()
            }
            echo = responder
            log("central connected (session ${state.value.connections + 1})")
            set { it.copy(phase = Phase.CONNECTED, connections = it.connections + 1, mtu = GattServerTransport.DEFAULT_ATT_MTU, maxUnitBytes = tr.maxUnitBytes) }
        }

        override fun onSubscribed(enabled: Boolean) {
            log(if (enabled) "notifications enabled" else "notifications disabled")
            set { it.copy(phase = if (enabled) Phase.SUBSCRIBED else Phase.CONNECTED) }
        }

        override fun onMtu(mtu: Int) {
            val unit = transport?.maxUnitBytes ?: (mtu - 3)
            log("ATT MTU $mtu → unit $unit bytes")
            set { it.copy(mtu = mtu, maxUnitBytes = unit) }
        }

        override fun onCentralDisconnected() {
            echo?.let { e ->
                echoedBefore += e.recordsEchoed
                bytesBefore += e.bytesEchoed
                log("central disconnected after ${e.recordsEchoed} records / ${e.bytesEchoed} bytes this session")
            }
            echo = null
            set { it.copy(phase = Phase.ADVERTISING) }
        }

        override fun onTransportError(reason: String) {
            fail(reason)
            transport?.disconnectCentral()
        }
    }

    private fun publishCounts() {
        val e = echo ?: return
        set { it.copy(recordsEchoed = echoedBefore + e.recordsEchoed, bytesEchoed = bytesBefore + e.bytesEchoed) }
        if (e.recordsEchoed % 4 == 0L) Log.i(TAG, "echoed records=${echoedBefore + e.recordsEchoed} bytes=${bytesBefore + e.bytesEchoed}")
    }

    private fun fail(reason: String) {
        log("error: $reason")
        set { it.copy(lastError = reason, phase = if (it.phase == Phase.STARTING) Phase.FAILED else it.phase) }
    }

    private fun log(line: String) {
        Log.i(TAG, line)
        set { it.copy(log = (it.log + line).takeLast(MAX_LOG_LINES)) }
    }

    private inline fun set(f: (State) -> State) = _state.update(f)
}
