// Adapted from Tether 1.3.3 (MIT, d1f97d3; same code as 2tell-old b5998b5): android/app/src/main/java/app/tether/audio/HelperBridge.kt
package com.example.simcompanion.gateway.lab

import android.os.Process
import android.util.Log
import com.example.simcompanion.lab.helper.CaptureBacklogGuard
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
 *
 * Honest failures (audio r2 U2): the state becomes BRIDGING only when the helper's START answer says `started: true`,
 * which since StartReport means capture really opened. A START answered with `started: false`, or the helper connection
 * ending while BRIDGING, calls [onFailed]. [connect] blocks (socket, then the HELLO wait): call it off the main thread.
 * Logs (tag `SC.lab`) carry states, method names, open flags, counts and exception classes only.
 *
 * Timing (audio r2 U5): the reader thread `lab-helper-rx` runs at THREAD_PRIORITY_URGENT_AUDIO, because it carries
 * every downlink frame through [onDownlink] into the media pump, which encodes it with Concentus on this thread (design
 * after 2tell-old's HelperBridge, which measured 6.4 ms per Opus frame at default priority in a background call
 * against about 2 ms). The helper's capture backlog guard counts (labhelper CaptureBacklogGuard) are logged from its
 * START answer and its downlink-stopped INFO, as numbers only, each with the START's sequence number (`start_seq`), so
 * a downlink-stopped line from an earlier START is told apart; that INFO is not kept as [lastInfo]. The guard only
 * measures unless [trimBacklog] (the lab screen's `sc_lab_trim_backlog` launch extra) asks the helper to trim (U5 review
 * round 1).
 */
class HelperBridge(
    private val port: Int,
    private val token: String,
    override val sampleRate: Int = 16000,
    private val trimBacklog: Boolean = false,
) : LabCallAudioPort {
    companion object {
        const val TAG = "SC.lab"
        const val REASON_NO_CAPTURE = "helper START opened no capture"
        const val REASON_CONNECTION_ENDED = "helper connection ended"
        const val RX_THREAD = "lab-helper-rx"
        private val GUARD_KEYS = listOf(
            "trimming", "openDrainedMs", "reads", "unknown", "windows", "trimRequests", "trimAskedMs", "trims", "trimmedMs",
            "maxBacklogMs",
        )
        private val UPPER = Regex("[A-Z]")
    }

    @Volatile private var sock: Socket? = null
    @Volatile private var out: DataOutputStream? = null
    @Volatile private var _state: LabCallAudioPort.State = LabCallAudioPort.State.DISCONNECTED
    @Volatile var hello: JSONObject? = null; private set
    @Volatile var lastInfo: JSONObject? = null; private set
    /** A START was sent and its answer has not arrived yet. */
    @Volatile private var startPending = false

    override val state get() = _state
    override var onDownlink: ((ShortArray) -> Unit)? = null
    override var onStateChange: ((LabCallAudioPort.State) -> Unit)? = null
    override var onFailed: ((String) -> Unit)? = null

    private fun setState(s: LabCallAudioPort.State) { _state = s; runCatching { onStateChange?.invoke(s) } }

    val connected get() = sock != null && hello != null

    /**
     * Connects to a helper the tester's computer has already started. Returns true once HELLO is received. Blocking
     * (up to 0.5 s connect, 2 s challenge, 1 s HELLO): never on the main thread.
     */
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
            Thread({ urgentAudioPriority(); readLoop(input) }, RX_THREAD).apply { isDaemon = true }.start()
            repeat(40) { if (hello != null) return true; Thread.sleep(25) }
            Log.w(TAG, "connect failed: no HELLO from the helper"); close(); setState(LabCallAudioPort.State.ERROR); false
        } catch (e: Exception) {
            Log.w(TAG, "connect failed: ${e.javaClass.simpleName}"); setState(LabCallAudioPort.State.ERROR); false
        }
    }

    /** On the reader thread, before it reads anything: it encodes the downlink (see the class comment). */
    private fun urgentAudioPriority() {
        try {
            Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
        } catch (e: Exception) {
            Log.w(TAG, "rx thread priority not set: ${e.javaClass.simpleName}")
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
                        val stopped = o?.optJSONObject("downlinkStopped")
                        if (stopped != null) {
                            // Logged only: it can come from an earlier START after a newer answer (U5 review round 1).
                            Log.i(TAG, "helper downlink stopped start_seq=${startSeq(o)} ${guardCounts(stopped)}")
                        } else {
                            lastInfo = o
                            if (o != null && o.has("started")) onStartAnswer(o)
                        }
                    }
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "read loop ended: ${e.javaClass.simpleName}")
        } finally {
            close()
        }
    }

    /** The helper's answer to START (labhelper StartReport): BRIDGING only when capture opened; else the port failed. */
    private fun onStartAnswer(o: JSONObject) {
        val pending = startPending
        startPending = false
        val started = o.optBoolean("started")
        Log.i(TAG, "START answered start_seq=${startSeq(o)} started=$started capture=${o.optString("capture")} capture_open=${o.optBoolean("captureOpen")} " +
            "inject=${o.optString("inject")} inject_open=${o.optBoolean("injectOpen")} errors=${o.optJSONArray("errors") ?: "[]"}" +
            (o.optJSONObject("backlogGuard")?.let { " ${guardCounts(it)}" } ?: ""))
        if (started) setState(LabCallAudioPort.State.BRIDGING) else if (pending) fail(REASON_NO_CAPTURE)
    }

    /**
     * The helper's capture backlog guard counts (audio r2 U5) as `snake_key=number` pairs, the keys of the helper's own
     * stop line; anything not a number is left out.
     */
    private fun guardCounts(o: JSONObject): String = GUARD_KEYS.filter { o.opt(it) is Number }
        .joinToString(" ", prefix = "backlog_guard ") { k -> k.replace(UPPER) { "_" + it.value.lowercase() } + "=" + o.optLong(k) }

    /** The helper's START sequence number in an INFO; -1 when it is missing or not a number. */
    private fun startSeq(o: JSONObject): Long = (o.opt("startSeq") as? Number)?.toLong() ?: -1

    /** Never called while holding this bridge's lock (the consumer's callback takes its own locks). */
    private fun fail(reason: String) {
        Log.w(TAG, "bridge failed: $reason")
        runCatching { onFailed?.invoke(reason) }
    }

    private fun send(type: Int, payload: ByteArray): Boolean = synchronized(this) {
        val o = out ?: return false
        return try { Frames.write(o, type, payload); true } catch (e: Exception) { Log.w(TAG, "send failed: ${e.javaClass.simpleName}"); false }
    }

    override fun offerUplink(frame: ShortArray) { if (_state == LabCallAudioPort.State.BRIDGING) send(Frames.UP, Frames.bytes(frame)) }

    override fun start(captureMethod: String, injectMethod: String) {
        val cfg = JSONObject().put("rate", sampleRate).put(CaptureBacklogGuard.START_KEY_TRIM, trimBacklog)
        if (captureMethod != "auto") cfg.put("capture", captureMethod)
        if (injectMethod != "auto") cfg.put("inject", injectMethod)
        startPending = true
        if (!send(Frames.START, cfg.toString().toByteArray())) startPending = false
    }

    override fun stop() { send(Frames.STOP, ByteArray(0)); if (_state == LabCallAudioPort.State.BRIDGING) setState(LabCallAudioPort.State.CONNECTED) }

    /** Runs the helper's H3/H4 self-test (synthetic phrase capture score + injection) and returns its INFO. */
    fun selfTest(seconds: Int = 4): Boolean = send(Frames.SELFTEST, JSONObject().put("seconds", seconds).toString().toByteArray())

    /** Asks the helper for a read-only probe (H2); the result arrives as an INFO `{probe}`. */
    fun probe(): Boolean = send(Frames.PROBE, ByteArray(0))

    fun close() {
        val wasBridging = synchronized(this) {
            val b = _state == LabCallAudioPort.State.BRIDGING
            runCatching { sock?.close() }
            sock = null; out = null; hello = null; startPending = false
            if (_state != LabCallAudioPort.State.ERROR) setState(LabCallAudioPort.State.DISCONNECTED)
            b
        }
        // Outside the lock: the consumer's callback stops its pump, which may send STOP through this bridge.
        if (wasBridging) fail(REASON_CONNECTION_ENDED)
        // A closed bridge is no call audio port any more: the media glue stops offering it (a newer bridge stays).
        LabBridgeHolder.clear(this)
    }
}
