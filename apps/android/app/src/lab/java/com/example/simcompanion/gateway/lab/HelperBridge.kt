// Adapted from Tether 1.3.3 (MIT, d1f97d3; same code as 2tell-old b5998b5): android/app/src/main/java/app/tether/audio/HelperBridge.kt
package com.example.simcompanion.gateway.lab

import android.util.Log
import com.example.simcompanion.lab.helper.Frames
import com.example.simcompanion.lab.helper.HelperAuth
import org.json.JSONObject
import java.io.DataInputStream
import java.io.DataOutputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.security.SecureRandom

/**
 * App side of the LAB-001 shell-helper link. The helper (uid 2000) listens on 127.0.0.1:[port] and we connect to it.
 *
 * This is the connect-only bridge: unlike 2tell's, it **never launches the helper** and contains no self-ADB, no
 * `adb tcpip`, no Wireless-debugging pairing and nothing that turns debugging on (LAB-001 "Forbidden";
 * docs/product/2tell-old-comparison.md section 3). The helper is started by the tester's computer over USB; the
 * computer supplies the one-shot [port]/[token], and we only connect to an already-running helper. The helper must
 * prove it holds the token (mutual challenge-response) before we send anything; the token never crosses the socket.
 */
class HelperBridge(
    private val port: Int,
    private val token: String,
    override val sampleRate: Int = 16000,
) : LabCallAudioPort {
    companion object { const val TAG = "sim-lab" }

    @Volatile private var sock: Socket? = null
    @Volatile private var out: DataOutputStream? = null
    @Volatile private var _state: LabCallAudioPort.State = LabCallAudioPort.State.DISCONNECTED
    @Volatile var hello: JSONObject? = null; private set
    @Volatile var lastInfo: JSONObject? = null; private set

    override val state get() = _state
    override var onDownlink: ((ShortArray) -> Unit)? = null
    override var onStateChange: ((LabCallAudioPort.State) -> Unit)? = null

    private fun setState(s: LabCallAudioPort.State) { _state = s; runCatching { onStateChange?.invoke(s) } }

    val connected get() = sock != null && hello != null

    /** Connects to a helper the tester's computer has already started. Returns true once HELLO is received. */
    @Synchronized fun connect(): Boolean {
        if (connected) return true
        return try {
            val s = Socket()
            s.connect(InetSocketAddress("127.0.0.1", port), 500)
            s.tcpNoDelay = true
            s.soTimeout = 2000
            val input = DataInputStream(s.getInputStream().buffered())
            val o = DataOutputStream(s.getOutputStream().buffered())
            // The listener must first send a challenge and then prove it knows the token; nothing is sent to an
            // impostor that took the port, and the token never goes on the wire.
            val ours = ByteArray(16).also { SecureRandom().nextBytes(it) }
            if (!HelperAuth.appAuthenticate(input, o, token, ours)) {
                Log.w(TAG, "listener on helper port could not prove itself; not using it"); s.close(); return false
            }
            s.soTimeout = 0
            sock = s; out = o
            Thread({ readLoop(input) }, "lab-helper-rx").apply { isDaemon = true }.start()
            repeat(40) { if (hello != null) return true; Thread.sleep(25) }
            (hello != null).also { if (it) setState(LabCallAudioPort.State.CONNECTED) }
        } catch (e: Exception) {
            Log.w(TAG, "connect failed: $e"); setState(LabCallAudioPort.State.ERROR); false
        }
    }

    private fun readLoop(input: DataInputStream) {
        try {
            while (true) {
                val (type, payload) = Frames.read(input) ?: break
                when (type) {
                    Frames.HELLO -> { hello = runCatching { JSONObject(String(payload)) }.getOrNull(); setState(LabCallAudioPort.State.CONNECTED) }
                    Frames.DOWN -> onDownlink?.invoke(Frames.pcm(payload))
                    Frames.INFO -> {
                        val o = runCatching { JSONObject(String(payload)) }.getOrNull()
                        lastInfo = o
                        if (o?.optBoolean("started") == true) setState(LabCallAudioPort.State.BRIDGING)
                    }
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "read loop ended: $e")
        } finally {
            close()
        }
    }

    private fun send(type: Int, payload: ByteArray): Boolean = synchronized(this) {
        val o = out ?: return false
        return try { Frames.write(o, type, payload); true } catch (e: Exception) { Log.w(TAG, "send failed: $e"); false }
    }

    override fun offerUplink(frame: ShortArray) { if (_state == LabCallAudioPort.State.BRIDGING) send(Frames.UP, Frames.bytes(frame)) }

    override fun start(captureMethod: String, injectMethod: String) {
        val cfg = JSONObject().put("rate", sampleRate)
        if (captureMethod != "auto") cfg.put("capture", captureMethod)
        if (injectMethod != "auto") cfg.put("inject", injectMethod)
        send(Frames.START, cfg.toString().toByteArray())
    }

    override fun stop() { send(Frames.STOP, ByteArray(0)); if (_state == LabCallAudioPort.State.BRIDGING) setState(LabCallAudioPort.State.CONNECTED) }

    /** Runs the helper's H3/H4 self-test (synthetic phrase capture score + injection) and returns its INFO. */
    fun selfTest(seconds: Int = 4): Boolean = send(Frames.SELFTEST, JSONObject().put("seconds", seconds).toString().toByteArray())

    /** Asks the helper for a read-only probe (H2); the result arrives as an INFO `{probe}`. */
    fun probe(): Boolean = send(Frames.PROBE, ByteArray(0))

    @Synchronized fun close() {
        runCatching { sock?.close() }
        sock = null; out = null; hello = null
        if (_state != LabCallAudioPort.State.ERROR) setState(LabCallAudioPort.State.DISCONNECTED)
    }
}
