package com.example.simcompanion.gateway.link

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import com.example.simcompanion.core.capability.AndroidCapabilityEvaluator
import com.example.simcompanion.gateway.BuildConfig
import com.example.simcompanion.gateway.PlatformFactsCollector
import com.example.simcompanion.gateway.command.CommandHost
import com.example.simcompanion.gateway.media.CallMediaController
import com.example.simcompanion.gateway.media.FlavorCallAudioPorts
import com.example.simcompanion.gateway.pairing.GatewayPairing
import com.example.simcompanion.gateway.synthrun.SyntheticRunFactory
import com.example.simcompanion.gateway.telephony.calls.CallObserver
import com.example.simcompanion.gateway.telephony.TelephonyGraph
import com.example.simcompanion.protocol.ControlChannelKeyring
import com.example.simcompanion.protocol.DevelopmentNoAuthentication
import com.example.simcompanion.protocol.LinkEchoResponder
import com.example.simcompanion.protocol.LinkIndication
import com.example.simcompanion.protocol.LinkState
import com.example.simcompanion.protocol.NoiseKeyring
import com.example.simcompanion.protocol.NoiseLinkAuthenticator
import com.example.simcompanion.protocol.PairingState
import com.example.simcompanion.protocol.ReportingNoiseKeyring
import com.example.simcompanion.protocol.ProtocolVersion
import com.example.simcompanion.protocol.RecordLink
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

/**
 * Gateway side of the development BLE link tests: LT1 echo (packages/protocol/LINK.md section 8)
 * or an LK1 session run by `LinkDriver` (section 5.1), chosen per start with [Mode].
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

    /** ECHO: LT1, every record echoed (unauthenticated). SESSION: LK1 lifecycle with NV1, authenticated per [Auth]. */
    enum class Mode { ECHO, SESSION }

    /** How the current test authenticates the iPhone. */
    enum class Auth { NONE, NOISE_FIXTURE_KEYS, NOISE_PAIRED_KEYS }

    data class State(
        val mode: Mode = Mode.ECHO,
        val auth: Auth = Auth.NONE,
        val phase: Phase = Phase.IDLE,
        /** LK1 state in SESSION mode. */
        val linkState: String? = null,
        val readySessions: Int = 0,
        val agreed: String? = null,
        val mtu: Int = GattServerTransport.DEFAULT_ATT_MTU,
        val maxUnitBytes: Int = GattServerTransport.DEFAULT_ATT_MTU - 3,
        val connections: Int = 0,
        val recordsEchoed: Long = 0,
        val bytesEchoed: Long = 0,
        val lastError: String? = null,
        val log: List<String> = emptyList(),
        /**
         * The running test's transport has lost its GATT service for good ([GattServerTransport.serviceLost], mirrored
         * after each transport event): the adapter-on tries ran out, or a service registered again was refused. The phase
         * stays where it was (only a STARTING start becomes FAILED); Stop/Start is the recovery. The D17 preview shell's
         * Home offers that restart instead of "Waiting for your iPhone" (review AND-R3-1); the development screens show
         * [lastError] as before. A new start begins with false.
         */
        val transportDown: Boolean = false,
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

        /**
         * A companion is stored (the pairing is PAIRED; no other state holds one, a paired phone unpairs before it pairs
         * again). The screen then offers no LT1 echo Start, and [start] refuses the echo test without the debug opt-in.
         */
        fun isPaired(state: PairingState?): Boolean = state == PairingState.PAIRED

        /**
         * The start gate, decided without Bluetooth: why [start] must not start [mode], or null when it may.
         * [paired]: [isPaired]. [keyring]: the session would authenticate (pairing or debug fixture keys). [debug] and
         * [allowUnauthenticated]: `BuildConfig.DEBUG` and the launch extra `sc_link_unauthenticated`; only both together
         * are the opt-in. SESSION without a keyring needs the opt-in (TEST_RESULTS #111); with one it always
         * authenticates, opt-in or not. ECHO (LT1, never authenticated) needs the opt-in once a pairing is stored, so
         * that a tap cannot start it on a paired phone (EV-B04-BG-2 F8); an unpaired gateway runs it as before.
         */
        fun startRefusal(mode: Mode, paired: Boolean, keyring: Boolean, debug: Boolean, allowUnauthenticated: Boolean): Refusal? {
            val optIn = debug && allowUnauthenticated
            return when (mode) {
                Mode.SESSION -> if (!keyring && !optIn) Refusal.SESSION_WITHOUT_KEYS else null
                Mode.ECHO -> if (paired && !optIn) Refusal.ECHO_WHILE_PAIRED else null
            }
        }
    }

    /**
     * Why a start was refused: [line] is logged, [reason] is the screen's last error. Neither says "unauthenticated" or
     * "not authenticated": the device-run reports count such lines as an unauthenticated session, and a refusal is not one.
     */
    enum class Refusal(private val head: String, val reason: String) {
        SESSION_WITHOUT_KEYS("LK1 not started", "no pairing: tap \"Pair an iPhone\" (no session without authentication)"),
        ECHO_WHILE_PAIRED("LT1 echo not started", "this phone is paired and the echo test has no authentication: use \"Start LK1 session\""),
        ;

        val line: String get() = "$head: $reason"
    }

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()

    /**
     * BAT-1 (docs/lab/BAT-1-design.md 4.2): the debug build's history of typed records, fed from [log]; null in a release
     * build (`SyntheticRunFactory` in src/release). Made before anything here can log. Host tests replace it.
     */
    @Volatile
    internal var syntheticRun: SyntheticRun? = SyntheticRunFactory.create(
        context,
        object : SyntheticRunHost {
            override fun linkSnapshot(): LinkSnapshot {
                val s = _state.value
                return LinkSnapshot(s.phase, s.linkState, s.readySessions, s.auth, handler != null && s.mode == Mode.SESSION)
            }

            override fun sendOneSyntheticEvent(seq: Int, done: () -> Unit): Boolean =
                this@LinkTestController.sendOneSyntheticEvent(seq, done)
        },
    )

    private var thread: HandlerThread? = null
    private var handler: Handler? = null
    private var transport: GattServerTransport? = null
    private var echo: LinkEchoResponder? = null

    /** When the current central connected (elapsedRealtime), for the subscribe time in the notifications line. */
    private var centralConnectedAtMs: Long? = null
    private var session: GatewayLinkSession? = null

    /** Debug fixture keys for the B02 spike (NoiseFixture); kept for the process, so a pairing pin survives stop/start. */
    @Volatile
    private var noiseKeyring: NoiseKeyring? = null

    /**
     * Debug builds only, from the launch extra `sc_link_unauthenticated` (lk1-reconnect-run.sh): lets SESSION mode run
     * the LK1 session without authentication when the gateway has neither a pairing nor fixture keys. Without it such a
     * gateway starts no session until a pairing is begun; a release build never runs a session without authentication.
     * The same opt-in lets a paired gateway run the LT1 echo test, which never authenticates ([startRefusal]); the
     * screen's buttons never set it, and every `sc_link_test` launch sets it again (a recreation of the activity does
     * not: MainActivity).
     */
    @Volatile
    var allowUnauthenticated = false

    /**
     * Debug builds only, from the launch extra `sc_l2cap_probe` (lk1-l2cap-run.sh): the BULK channel probe to run after
     * the first authenticated READY ([L2capBulkProbe]). Null (the default and every release build): no probe.
     */
    @Volatile
    var l2capProbe: L2capBulkProbe.Plan? = null
    private var probe: L2capBulkProbe? = null

    /** Use the Noise handshake with [keyring] for the next LK1 sessions (debug fixture; never logs key material). */
    fun useNoise(keyring: NoiseKeyring, what: String = "keys") {
        noiseKeyring = keyring
        log("LK1 Noise $what set (debug fixture, in memory)")
    }

    /** A diagnostic line from outside the controller (no key material). */
    fun note(line: String) = log(line)

    /**
     * The gateway's pairing (ADR-0007): made when the user starts a pairing, or at launch when trust is stored. While
     * it exists and no debug fixture keys are set, SESSION mode authenticates with its keyring.
     */
    private val _pairing = MutableStateFlow(if (GatewayPairing.hasStoredTrust(context)) newPairing() else null)
    val pairingState: StateFlow<GatewayPairing?> = _pairing.asStateFlow()
    val pairing: GatewayPairing? get() = _pairing.value

    /**
     * The stored pairing's Cancel and Unpair as the debug launch extras `sc_pairing_cancel` and `sc_pairing_unpair` press
     * them (MainActivity, once per launch). Host tests replace them to count the presses, since they cannot make a
     * Keystore-sealed pairing; nothing in the app sets them.
     */
    internal var cancelPairingForLaunch: () -> Unit = { pairing?.cancel() }
    internal var unpairForLaunch: () -> Unit = { pairing?.unpair() }

    /**
     * CLOSE_SESSION ends the gateway's own session at once; asking the central to disconnect alone is not enough.
     * Unpair also removes the pairing's command data and moves the SMS observer's cursor (CommandHost.forgetPairing).
     */
    private fun newPairing() = GatewayPairing(context, log = { log("LK1 $it") },
        forgetPairingData = { CommandHost.forgetPairing(context) }) {
        handler?.post {
            val s = session
            if (s != null) s.endSession() else transport?.disconnectCentral()
        }
    }

    /** The pairing, made if needed; debug fixture keys are dropped so that the next session uses it. */
    fun pairingForUse(): GatewayPairing {
        noiseKeyring = null
        return pairing ?: newPairing().also { _pairing.value = it }
    }

    /**
     * The gateway's Pair opened a pairing window (MainActivity.beginPairing, or the D17 preview shell's Pair through
     * PairingLauncher, once GatewayPairing.begin opened it): end the running LK1 session's idle pause now, so that the
     * gateway advertises at once for the iPhone that will scan the QR (GatewayLinkSession.resumeDiscoveryNow, LINK.md
     * 5.1 "Idle restart"). Only the gateway's own UI calls this, from those two Pair buttons: no callback of the
     * transport, the session or the pairing does, so no peer can shorten the pause. Nothing happens without a running
     * session or outside a pause; a session that Pair starts or restarts has a new driver, with none.
     */
    fun resumeDiscoveryNow(why: String) {
        handler?.post { session?.resumeDiscoveryNow(why) }
    }

    /** A test (echo or session) is running. */
    val isRunning: Boolean get() = thread != null

    /** True when the running test is not an LK1 session that authenticates with the pairing's keyring. */
    fun sessionNeedsRestartForPairing(): Boolean = thread != null && activeKeyring !== pairing?.keyring

    @Volatile
    private var activeKeyring: Any? = null
    private var echoedBefore = 0L
    private var bytesBefore = 0L

    fun hasPermissions(): Boolean = REQUIRED_PERMISSIONS.all {
        context.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED
    }

    /** Errors found before the controller runs (permissions, service start refused). */
    fun reportError(reason: String) = fail(reason)

    /** How a start of [mode] would authenticate now: the choice [start] makes (the service's notification names it). */
    fun authFor(mode: Mode): Auth = when {
        mode != Mode.SESSION -> Auth.NONE
        noiseKeyring != null -> Auth.NOISE_FIXTURE_KEYS
        pairing != null -> Auth.NOISE_PAIRED_KEYS
        else -> Auth.NONE
    }

    /**
     * The pairing state [start] gates the echo test on ([isPaired]): the stored pairing's. Host tests replace it, since
     * they cannot make a Keystore-sealed pairing; nothing in the app sets it.
     */
    internal var pairingStateForStart: () -> PairingState? = { pairing?.ui?.value?.state }

    /**
     * Refuses a start of [mode] now, as [start] would ([startRefusal]): logs it and shows its reason, starts nothing.
     * False when [start] may start it, or a test already runs (a start request then leaves it as it is). LinkTestService
     * asks this before it starts the foreground service, so a refused start shows no notification (PRIVACY_DATA_MAP RG8).
     */
    fun refuseStart(mode: Mode): Boolean {
        if (thread != null) return false
        val keyring = if (mode == Mode.SESSION) noiseKeyring ?: pairing?.keyring else null
        val refusal = startRefusal(
            mode, paired = isPaired(pairingStateForStart()), keyring = keyring != null,
            debug = BuildConfig.DEBUG, allowUnauthenticated = allowUnauthenticated,
        ) ?: return false
        log(refusal.line)
        set { it.copy(mode = mode, auth = Auth.NONE, phase = Phase.IDLE, lastError = refusal.reason) }
        return true
    }

    /**
     * Starts [mode]; false when nothing was started (no permissions, a session that could not authenticate, or the echo
     * test on a paired gateway without the debug opt-in: [startRefusal], [refuseStart]).
     */
    fun start(mode: Mode = Mode.ECHO): Boolean {
        if (thread != null) return true
        if (!hasPermissions()) {
            fail("Bluetooth permissions not granted")
            return false
        }
        if (refuseStart(mode)) return false
        val fixture = if (mode == Mode.SESSION) noiseKeyring else null
        val keyring = if (mode == Mode.SESSION) fixture ?: pairing?.keyring else null
        val t = HandlerThread("sc-gatt").also { it.start() }
        val h = Handler(t.looper)
        thread = t
        handler = h
        echoedBefore = 0
        bytesBefore = 0
        activeKeyring = keyring
        val auth = when {
            fixture != null -> Auth.NOISE_FIXTURE_KEYS
            keyring != null -> Auth.NOISE_PAIRED_KEYS
            else -> Auth.NONE
        }
        _state.update { State(mode = mode, auth = auth, phase = Phase.STARTING, log = it.log) }
        when {
            mode != Mode.SESSION -> log("start: GATT server, unauthenticated LT1 echo test")
            fixture != null -> log("start: GATT server, LK1 session, Noise handshake (debug fixture keys)")
            keyring != null -> log("start: GATT server, LK1 session, Noise handshake (stored gateway key, pairing ${pairing?.ui?.value?.state})")
            else -> log("start: GATT server, unauthenticated LK1 session test")
        }
        h.post {
            val tr = GattServerTransport(context, h, listener, autoAdvertise = mode == Mode.ECHO)
            transport = tr
            if (mode == Mode.SESSION) {
                // A call's audio over the MEDIA channel (WS-G): the stored pairing's sessions only, like commands. The
                // development flavor has no call audio port, so no MEDIA offer is ever made there.
                val media = if (keyring != null && fixture == null && keyring === pairing?.keyring) {
                    CallMediaController(FlavorCallAudioPorts, HandlerLinkClock(h), { task -> h.post(task) }, log = { log("LK1 $it") })
                        .also { observeCalls(it, h) }
                } else null
                session = GatewayLinkSession(
                    h, tr, "${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})",
                    capabilities = { LocalCapabilityReports.build(AndroidCapabilityEvaluator.evaluate(PlatformFactsCollector(context).collect())) },
                    events = sessionEvents,
                    // With a clock: each handshake's steps on a line of their own (EV-B04-BG-3 F12 option E).
                    authenticator = keyring?.let { k -> NoiseLinkAuthenticator(ReportingNoiseKeyring(k, HandlerLinkClock(h)) { log("LK1 $it") }) }
                        ?: DevelopmentNoAuthentication,
                    // Commands only for the stored pairing's sessions: never debug fixture keys, never unauthenticated.
                    commands = if (keyring != null && fixture == null && keyring === pairing?.keyring) {
                        CommandHost.router(context) { pairing }
                    } else null,
                    // L2CAP channels (ADR-0008) only next to an authenticated session: KK with the same pinned keys.
                    channelKeyring = keyring?.let { ControlChannelKeyring(it) },
                    l2capServers = if (keyring != null) AndroidL2capServers(context, h) else null,
                    media = media,
                )
            }
            if (!tr.start(discoveryInfo())) {
                set { it.copy(phase = Phase.FAILED) }
            } else {
                session?.start()
            }
        }
        return true
    }

    private var callObserver: CallObserver? = null

    /** The call registry's snapshots go to [media] on the link thread; the calls already live are given first. */
    private fun observeCalls(media: CallMediaController, h: Handler) {
        val registry = (context.applicationContext as? TelephonyGraph.Provider)?.telephonyGraph?.callRegistry ?: return
        val o = CallObserver { snapshot -> h.post { media.onCall(snapshot) } }
        callObserver = o
        registry.addObserver(o)
        for (s in registry.list()) media.onCall(s)
    }

    /**
     * Debug builds only (ADR-0009 decision 8; `--ei sc_synthetic_event N`): N synthetic test events over the running
     * LK1 session. Refused in release builds and without an authenticated READY session; logs `SYNTH …` lines.
     */
    fun sendSyntheticEvents(count: Int) {
        if (!BuildConfig.DEBUG) {
            log("SYNTH refused: release build")
            return
        }
        val h = handler
        if (h == null) {
            log("SYNTH refused: no LK1 session running")
            return
        }
        h.post { session?.sendSyntheticEvents(count, BuildConfig.DEBUG) ?: log("SYNTH refused: no LK1 session running") }
    }

    /**
     * Debug builds only: one event of the BAT-1 timed series (its alarm's receiver, main thread; owner decision D26),
     * with the series' seq (1000·id + k). Posted to the link thread, where the running LK1 session sends it like one
     * event of [sendSyntheticEvents] or refuses it (`SYNTH not sent seq=N: …`; never sent again). [done] runs there once
     * that returned, also when it threw: the series then releases the alarm's wake (never waiting for the probe's Pong).
     * False when no link thread runs (nothing posted, [done] never runs). Starts, stops and restarts nothing.
     */
    private fun sendOneSyntheticEvent(seq: Int, done: () -> Unit): Boolean {
        // A release build has no series (and so never gets here); the constant lets R8 drop the path altogether.
        if (!BuildConfig.DEBUG) return false
        val h = handler ?: return false
        return h.post {
            try {
                val s = session
                if (s == null) log("SYNTH not sent seq=$seq: no LK1 session running") else s.sendOneSyntheticEvent(seq, BuildConfig.DEBUG)
            } finally {
                done()
            }
        }
    }

    /** Stops the test; [then] runs on the main thread once the link thread has closed the transport. */
    fun stop(then: (() -> Unit)? = null) {
        val h = handler ?: return
        val t = thread
        h.post {
            callObserver?.let { o -> (context.applicationContext as? TelephonyGraph.Provider)?.telephonyGraph?.callRegistry?.removeObserver(o) }
            callObserver = null
            session?.stop()
            session = null
            transport?.close()
            transport = null
            echo = null
            log("stopped")
            set { it.copy(phase = Phase.STOPPED) }
            t?.quitSafely()
            then?.let { Handler(Looper.getMainLooper()).post(it) }
        }
        thread = null
        handler = null
    }

    /** Stops the running test, then starts [mode] (the foreground service keeps running). */
    fun restart(mode: Mode) {
        if (thread == null) start(mode) else stop { start(mode) }
    }

    private val listener = object : GattServerTransport.Listener {
        override fun onAdvertising(active: Boolean, errorCode: Int?) {
            mirrorServiceLost()
            if (active) {
                log("advertising service")
                set { it.copy(phase = Phase.ADVERTISING) }
            } else if (errorCode != null) {
                fail("advertising failed: code $errorCode")
            }
        }

        override fun onCentralConnected() {
            val tr = transport ?: return
            centralConnectedAtMs = SystemClock.elapsedRealtime()
            val s = session
            if (s != null) {
                log("central connected (connection ${state.value.connections + 1})")
                set { it.copy(phase = Phase.CONNECTED, connections = it.connections + 1, mtu = GattServerTransport.DEFAULT_ATT_MTU, maxUnitBytes = tr.maxUnitBytes) }
                s.onCentralConnected() // the driver's link up (EV-B04-BG-3 F12)
                return
            }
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
            log(CentralLinkUp.notificationsLine(enabled, centralConnectedAtMs?.let { SystemClock.elapsedRealtime() - it }))
            set { it.copy(phase = if (enabled) Phase.SUBSCRIBED else Phase.CONNECTED) }
            session?.onSubscribed(enabled)
        }

        override fun onMtu(mtu: Int) {
            val unit = transport?.maxUnitBytes ?: (mtu - 3)
            log("ATT MTU $mtu → unit $unit bytes")
            set { it.copy(mtu = mtu, maxUnitBytes = unit) }
        }

        override fun onCentralDisconnected() {
            centralConnectedAtMs = null
            session?.let {
                log("central disconnected")
                it.onCentralDisconnected()
                set { s -> s.copy(phase = Phase.ADVERTISING) }
                return
            }
            echo?.let { e ->
                echoedBefore += e.recordsEchoed
                bytesBefore += e.bytesEchoed
                log("central disconnected after ${e.recordsEchoed} records / ${e.bytesEchoed} bytes this session")
            }
            echo = null
            set { it.copy(phase = Phase.ADVERTISING) }
        }

        override fun onNote(line: String) {
            log(line)
            mirrorServiceLost() // adapter off and on, and each try at ON, come as notes
        }

        override fun onTransportError(reason: String) {
            fail(reason)
            mirrorServiceLost()
            val s = session
            if (s != null) s.onTransportError() else transport?.disconnectCentral()
        }
    }

    private val sessionEvents = object : GatewayLinkSession.Events {
        override fun onStatus(state: LinkState, indication: LinkIndication?) {
            log("LK1 state $state")
            set { it.copy(linkState = state.name) }
        }

        override fun onReady(major: UInt, minor: UInt, sendLimit: UInt, authenticated: Boolean) {
            val auth = if (authenticated) "authenticated" else "UNAUTHENTICATED"
            log("LK1 READY v$major.$minor send_limit=$sendLimit B $auth session=${state.value.readySessions + 1}")
            set { it.copy(readySessions = it.readySessions + 1, agreed = "$major.$minor ($auth)") }
            // Debug probe: read at READY (the launch extra may arrive after the session started); once per process.
            val ch = session?.channels
            val plan = l2capProbe
            val h = handler
            if (BuildConfig.DEBUG && authenticated && ch != null && plan != null && h != null) {
                (probe ?: L2capBulkProbe(plan, h, ::log).also { probe = it }).start(ch)
            }
        }

        override fun onLine(line: String) = log(line)

        override fun onPairingConfirmed(code: String) {
            if (activeKeyring === pairing?.keyring) pairing?.onKeyConfirmed(code)
        }
    }

    private fun publishCounts() {
        val e = echo ?: return
        set { it.copy(recordsEchoed = echoedBefore + e.recordsEchoed, bytesEchoed = bytesBefore + e.bytesEchoed) }
        if (e.recordsEchoed % 4 == 0L) Log.i(TAG, "echoed records=${echoedBefore + e.recordsEchoed} bytes=${bytesBefore + e.bytesEchoed}")
    }

    /** [State.transportDown] follows the running transport's [GattServerTransport.serviceLost] (on the link thread). */
    private fun mirrorServiceLost() {
        val lost = transport?.serviceLost == true
        if (state.value.transportDown != lost) set { it.copy(transportDown = lost) }
    }

    private fun fail(reason: String) {
        log("error: $reason")
        set { it.copy(lastError = reason, phase = if (it.phase == Phase.STARTING) Phase.FAILED else it.phase) }
    }

    private fun log(line: String) {
        Log.i(TAG, line)
        syntheticRun?.onLogLine(line)
        set { it.copy(log = (it.log + line).takeLast(MAX_LOG_LINES)) }
    }

    private inline fun set(f: (State) -> State) = _state.update(f)
}
