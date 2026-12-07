// Adapted from Tether 1.3.3 (MIT, d1f97d3; same code as 2tell-old b5998b5): android/helper/src/main/java/app/tether/helper/HelperMain.kt
package com.example.simcompanion.lab.helper

import org.json.JSONObject
import java.io.DataInputStream
import java.io.DataOutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import kotlin.system.exitProcess

/**
 * LAB-001 shell-uid helper entry point. Started by the **tester's computer** over USB adb (never by the app, never
 * over self-paired Wireless debugging — LAB-001 "Forbidden"):
 *
 *   CLASSPATH=$(pm path <lab app id>) app_process / com.example.simcompanion.lab.helper.HelperMain serve <port> <token> <appUid>
 *
 * Socket reachability (LAB-001 H6 threat notes): it binds **127.0.0.1 only** — never a routable address — and, before
 * the mutual challenge-response, it checks that the connecting socket is owned by the lab app's uid [appUid] by looking
 * it up in `/proc/net/tcp*` ([PeerUid]). Both gates must pass: a wrong uid is dropped before anything is sent, and a
 * process that cannot prove it holds the one-shot [token] gets no audio.
 *
 * CLI one-shots (for the mac pre-check scripts, no app, no socket): `probe`, `selftest [seconds]`.
 */
object HelperMain {
    const val VERSION = 1
    /** The thread that reads the downlink capture and sends it (one per START). */
    const val DOWNLINK_THREAD = "lab-downlink"

    /**
     * Starts [body] on a new daemon thread [name] at THREAD_PRIORITY_URGENT_AUDIO (audio r2 U5 review round 1: the
     * downlink capture thread, as the app's bridge reader). A refused priority is logged with its class only.
     */
    fun startAudioThread(name: String, body: () -> Unit): Thread =
        Thread({ urgentAudio(name); body() }, name).apply { isDaemon = true; start() }

    private fun urgentAudio(name: String) {
        try {
            android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_URGENT_AUDIO)
        } catch (t: Throwable) {
            ShellEnv.log("$name thread priority not set: ${t.javaClass.simpleName}")
        }
    }

    /**
     * One START's downlink (audio r2 U5): blocking reads of one frame, each sent with [send] (false: stop). Each read's
     * backlog is measured right after that read, when the AudioRecord holds least, so time spent sending is not counted
     * as backlog; it goes to [guard], and what the guard asks for (trimming only) is drained before the frame is sent.
     * Ends when [keepGoing] is false, a read returns nothing, or a send fails.
     */
    fun downlinkLoop(c: CallAudio.Capture, guard: CaptureBacklogGuard, keepGoing: () -> Boolean, send: (ShortArray, Int) -> Boolean) {
        val frame = ShortArray(guard.frameSamples)
        while (keepGoing()) {
            // One line, so the order cannot drift: the read, then its backlog (none after a failed read).
            val n = c.read(frame); val backlog = if (n > 0) c.backlogFrames() else CaptureBacklogGuard.UNKNOWN
            if (n <= 0) break
            val trim = guard.onRead(backlog)
            if (trim > 0) guard.noteTrimmed(c.drain(trim))
            if (!send(frame, n)) break
        }
    }

    @JvmStatic
    fun main(args: Array<String>) {
        try {
            ShellEnv.init()
            when (args.firstOrNull() ?: "probe") {
                "probe" -> println(CallAudio.probe().toString(2))
                "selftest" -> println(selfTest(args.getOrNull(1)?.toIntOrNull() ?: 4).toString(2))
                "serve" -> {
                    val port = args[1].toInt()
                    val token = args[2]
                    val appUid = args[3].toInt()
                    require(appUid >= 10000) { "appUid must be a real app uid (>= 10000); refusing to serve any uid" }
                    Server(port, token, appUid).serveForever()
                }
                else -> { System.err.println("unknown command"); exitProcess(2) }
            }
            exitProcess(0)
        } catch (t: Throwable) {
            t.printStackTrace()
            exitProcess(1)
        }
    }

    /** H3/H4 in one shot: score every capture method for the synthetic phrase, and inject it on every inject method. */
    fun selfTest(seconds: Int, phrase: SynthPhrase = SynthPhrase()): JSONObject {
        val o = JSONObject().put("probe", CallAudio.probe())
        val caps = org.json.JSONArray()
        for (m in CallAudio.captureMethods) caps.put(CallAudio.captureScore(m, phrase, seconds))
        val injs = org.json.JSONArray()
        for (m in CallAudio.injectMethods) injs.put(CallAudio.injectPhrase(m, phrase, repeat = maxOf(1, seconds / 2)))
        return o.put("capture", caps).put("inject", injs)
    }

    /**
     * The loopback control/audio server. One authenticated connection at a time drives it. Each connection is
     * peer-uid-gated and authenticated on its own short-lived thread, so a stray local process that merely connects
     * (and never proves the token) cannot keep the lab app out.
     */
    class Server(private val port: Int, private val token: String, private val appUid: Int) {
        @Volatile private var out: DataOutputStream? = null
        @Volatile private var capture: CallAudio.Capture? = null
        @Volatile private var inject: CallAudio.Inject? = null
        @Volatile private var running = false
        @Volatile private var current: Socket? = null
        @Volatile private var rate = 16000
        /** Numbers the STARTs of this helper; both INFOs of a START carry it (audio r2 U5 review round 1). */
        private var startSeq = 0L
        private val lock = Any()

        fun serveForever() {
            val ss = ServerSocket().apply {
                reuseAddress = true
                bind(InetSocketAddress(InetAddress.getByName("127.0.0.1"), port), 8)
            }
            ShellEnv.log("listening on 127.0.0.1:$port for app uid $appUid")
            while (true) {
                val s = ss.accept()
                Thread({ handle(s) }, "lab-session").apply { isDaemon = false }.start()
            }
        }

        private fun handle(s: Socket) {
            var quit = false
            try {
                s.tcpNoDelay = true
                // Gate 1: the peer socket must be owned by the lab app's uid (loopback has no SO_PEERCRED).
                val peer = PeerUid.peerUid(appPort = s.port, helperPort = port)
                if (peer != appUid) {
                    ShellEnv.log("refused: peer uid $peer != lab app uid $appUid")
                    return
                }
                val input = DataInputStream(s.getInputStream().buffered())
                val o = DataOutputStream(s.getOutputStream().buffered())
                s.soTimeout = 2000
                // Gate 2: mutual challenge-response over the one-shot launch token.
                val ours = ByteArray(16).also { java.security.SecureRandom().nextBytes(it) }
                val proof = HelperAuth.helperVerify(input, o, token, ours) ?: run { ShellEnv.log("refused: bad proof"); return }
                HelperAuth.writeProof(o, proof)
                s.soTimeout = 0
                synchronized(lock) { current?.let { if (it !== s) runCatching { it.close() } }; current = s; stop(); out = o }
                send(Frames.HELLO, JSONObject().put("pid", android.os.Process.myPid()).put("uid", android.os.Process.myUid())
                    .put("sdk", android.os.Build.VERSION.SDK_INT).put("version", VERSION).toString().toByteArray())
                quit = session(input)
            } catch (e: Exception) {
                ShellEnv.log("session ended: $e")
            } finally {
                synchronized(lock) { if (current === s) { stop(); current = null } }
                runCatching { s.close() }
            }
            if (quit) exitProcess(0)
        }

        private fun session(input: DataInputStream): Boolean {
            while (true) {
                val (type, payload) = Frames.read(input) ?: return false
                when (type) {
                    Frames.START -> start(json(payload))
                    Frames.STOP -> synchronized(lock) { stop() }
                    Frames.UP -> inject?.write(Frames.pcm(payload))
                    Frames.PROBE -> { synchronized(lock) { stop() }; info(JSONObject().put("probe", CallAudio.probe())) }
                    Frames.SELFTEST -> { synchronized(lock) { stop() }; info(JSONObject().put("selftest", selfTest(json(payload).optInt("seconds", 4)))) }
                    Frames.QUIT -> return true
                }
            }
        }

        private fun start(cfg: JSONObject) = synchronized(lock) {
            stop()
            val seq = ++startSeq
            rate = cfg.optInt("rate", 16000)
            val capMethod = cfg.optString("capture", CallAudio.captureMethods.firstOrNull() ?: "voice_downlink")
            val injMethod = cfg.optString("inject", CallAudio.injectMethods.firstOrNull() ?: "telephony_tx")
            val capRes = runCatching { CallAudio.openCapture(capMethod, rate) }
            val injRes = runCatching { CallAudio.openInject(injMethod, rate) }
            val cap = capRes.getOrNull()
            val inj = injRes.getOrNull()
            capture = cap; inject = inj; running = true
            // Audio r2 U5: what the capture buffered while the inject side was still opening is stale; up to 1 s of it
            // is drained (non-blocking reads) before the first frame goes out. After that the guard only measures,
            // unless the config asks for trimming (`trimBacklog: true`; U5 review round 1).
            val guard = cap?.let { c ->
                CaptureBacklogGuard(rate, trimming = CaptureBacklogGuard.trimmingFrom(cfg)).also { g -> g.noteOpenDrained(c.drain(g.openDrainMax)) }
            }
            // Honest answer (audio r2 U2): `started` only when capture opened; each direction's state and error class.
            val answer = StartReport.build(rate, capMethod, capRes.exceptionOrNull(), injMethod, injRes.exceptionOrNull(),
                inj?.let { CallAudio.routedToCall(it.routedType()) }).put("startSeq", seq)
            guard?.let { answer.put("backlogGuard", it.toJson()) }
            info(answer)
            if (cap != null && guard != null) {
                val session = current
                startAudioThread(DOWNLINK_THREAD) { downlink(cap, guard, seq, session) }
            }
        }

        /**
         * The downlink thread of START [seq]: 20 ms reads sent as DOWN frames ([downlinkLoop]). At the end the guard's
         * counts go to the stop line and, while the same connection lasts, to an INFO that carries [seq].
         */
        private fun downlink(c: CallAudio.Capture, guard: CaptureBacklogGuard, seq: Long, session: Socket?) {
            downlinkLoop(c, guard, { running && current != null }) { frame, n ->
                runCatching { send(Frames.DOWN, Frames.bytes(frame, n)) }.isSuccess
            }
            ShellEnv.log("downlink stopped start_seq=$seq | ${guard.line()}")
            // Under the lock: the connection cannot change between the check and the send.
            synchronized(lock) {
                if (current === session) info(JSONObject().put("startSeq", seq).put("downlinkStopped", guard.toJson()))
            }
        }

        private fun stop() {
            running = false
            runCatching { capture?.stop() }; runCatching { inject?.stop() }
            capture = null; inject = null
        }

        private val sendLock = Any()
        private fun send(type: Int, payload: ByteArray) = synchronized(sendLock) { out?.let { Frames.write(it, type, payload) } }
        private fun info(o: JSONObject) = runCatching { send(Frames.INFO, o.toString().toByteArray()) }
        private fun json(payload: ByteArray): JSONObject = runCatching { JSONObject(String(payload)) }.getOrDefault(JSONObject())
    }
}
