package com.example.simcompanion.protocol

import com.example.simcompanion.protocol.v1.Capabilities
import com.example.simcompanion.protocol.v1.CapabilityReport
import com.example.simcompanion.protocol.v1.Channel
import com.example.simcompanion.protocol.v1.Close
import com.example.simcompanion.protocol.v1.CloseReason
import com.example.simcompanion.protocol.v1.Direction
import com.example.simcompanion.protocol.v1.Envelope
import com.example.simcompanion.protocol.v1.Hello
import com.example.simcompanion.protocol.v1.PeerRole
import com.example.simcompanion.protocol.v1.Ping
import com.example.simcompanion.protocol.v1.Pong
import com.example.simcompanion.protocol.v1.Ready
import com.google.protobuf.ByteString

/** One-shot timers and the time base for [LinkDriver]; injected so host tests control time. */
interface LinkClock {
    fun nowMs(): Long

    /** Run [task] once after [delayMs] on the driver's serialized context. */
    fun schedule(delayMs: Long, task: () -> Unit): LinkTimer
}

fun interface LinkTimer {
    fun cancel()
}

/**
 * The platform side of [LinkDriver] (LINK.md section 5): one implementation per role and
 * transport. The driver calls these on its serialized context; the port reports back through
 * [LinkDriver.onPeerFound], [LinkDriver.onLinkUp], [LinkDriver.onConnectStarted], [LinkDriver.onConnected],
 * [LinkDriver.onConnectFailed] and [LinkDriver.onLinkLost] on the same context.
 *
 * Central (LINK.md 5.1 "Pending work"): the driver never relies on a scan surviving [closeConnection] or on a pending
 * connect surviving [startDiscovery]; the companion's port couples them in one transport per attempt.
 */
interface LinkPort {
    /** Central: scan for the service. Peripheral: advertise. */
    fun startDiscovery()

    /**
     * Central: stop looking. A central whose connect is pending may keep its own service scan next to it until the
     * link is up (a newer advertisement of the peer then replaces the pending connect); it must not cancel the connect.
     */
    fun stopDiscovery()

    /**
     * Central: connect to the peer last reported by onPeerFound; if the scan of the last [startDiscovery] has not
     * reported one yet, to the first peer it reports (a refreshed pending connect). Peripheral: nothing to do. A port
     * that issues the connect later than this call (at its scan's report) says when with [LinkDriver.onConnectStarted].
     */
    fun openConnection()

    /**
     * Central: [openConnection], but the connect starts only [startDelayMs] from now, timed by the platform's Bluetooth
     * stack (iOS: `CBConnectPeripheralOptionStartDelayKey`), not by a timer of this process: a suspended process's
     * timers do not run, while a delayed connect is pending work that can wake it (LINK.md 5.1 "Pending work"). The
     * driver paces connects to a peer whose connections keep failing with it. A port that cannot delay a connect
     * connects at once (this default).
     */
    fun openConnection(startDelayMs: Long) = openConnection()

    /** Drop the current connection, or cancel a pending connect, if any. Must not call back into the driver synchronously. */
    fun closeConnection()

    /**
     * Central: who the peer of the last connection that became ready is, so that the rejection back-off counts each
     * peer's failures apart (LINK.md 5.1 "Pending work"): an opaque value the driver only compares (equals/hashCode),
     * keeps in memory until the back-off is reset and never logs (iOS: the peripheral's CoreBluetooth identifier). null:
     * the port cannot tell peers apart (this default); the driver then counts every peer as one.
     */
    val lastPeer: Any? get() = null

    /**
     * Central: the peer of the connection just closed ([lastPeer]) failed session setup for the
     * [LinkPolicy.REJECTION_EXCLUDE_AFTER_IN_A_ROW]-th time in a row or later (LINK.md 5.1 "Pending work"). For [forMs]
     * from now on the port neither holds, reports nor connects to that peer, and its scan goes on for any other; a later
     * call for the same peer starts its window again, and [readmitExcludedPeers] ends every window at once. In memory
     * only. A port that cannot tell peers apart does nothing (this default). Must not call back into the driver
     * synchronously.
     */
    fun excludeLastPeer(forMs: Long) {}

    /**
     * Central: forget every peer [excludeLastPeer] passed over (the rejection back-off was reset). A scan that is only
     * looking starts again, so that it reports them again (iOS reports a peripheral once per scan). Must not call back
     * into the driver synchronously.
     */
    fun readmitExcludedPeers() {}

    /** Delete stored pairing material (Revoke). */
    fun eraseTrust()
}

/**
 * The outcome of the AUTHENTICATE phase. [seal] and [open] protect one record each way; [open]
 * returns null for a record that fails authentication, [seal] returns null when the session cannot
 * protect this record (too large for the record protection, or the session has ended). Neither throws.
 */
class SecureSession(
    val sessionId: ByteArray,
    /** False only for [DevelopmentNoAuthentication]. */
    val authenticated: Boolean,
    val seal: (ByteArray) -> ByteArray?,
    val open: (ByteArray) -> ByteArray?,
    /**
     * After a PAIRING: the 6-digit handshake check both phones derive (PAIRING.md section 6), logged for diagnostics
     * only since ADR-0007 rev 2 (never shown or compared by a person); null otherwise. Not secret and not a key.
     */
    val confirmationCode: String? = null,
    /**
     * Frees the session's keys (the native Noise session) at once instead of at garbage collection (ADR-0005 item 5).
     * The driver calls it once, when the session ends; [seal] and [open] are not called afterwards.
     */
    val close: () -> Unit = {},
) {
    init {
        require(sessionId.size == ProtocolLimits.SESSION_ID_BYTES) { "session id must be ${ProtocolLimits.SESSION_ID_BYTES} bytes" }
    }
}

sealed interface HandshakeResult {
    data class Success(val session: SecureSession) : HandshakeResult

    /** Wrong peer, bad key or a malformed handshake: definitive (LINK.md AUTHENTICATING). */
    data class Failure(val reason: String) : HandshakeResult
}

/**
 * A running handshake. Records that arrive while it runs are passed to [onRecord]. A result reported
 * from inside [onRecord] takes effect before the next record is processed, so a peer's first session
 * record that follows its last handshake message closely is not lost.
 */
interface Handshake {
    fun onRecord(channel: LinkFraming.Channel, record: ByteArray)
    fun cancel()
}

/**
 * The ADR-0005 handshake (B02). [start] may complete synchronously; the driver queues the result.
 */
interface LinkAuthenticator {
    fun start(
        localRole: PeerRole,
        send: (LinkFraming.Channel, ByteArray) -> Unit,
        done: (HandshakeResult) -> Unit,
    ): Handshake
}

/**
 * NOT authentication. Development builds only, until ADR-0005 (B02) is implemented: it completes
 * at once, exchanges nothing, uses the all-zero session id as a visible "unauthenticated" marker,
 * and passes records through unchanged. Sessions built on it are transport tests, never G1
 * evidence. Production builds must not reference it.
 */
object DevelopmentNoAuthentication : LinkAuthenticator {
    val SESSION_ID = ByteArray(ProtocolLimits.SESSION_ID_BYTES)

    override fun start(
        localRole: PeerRole,
        send: (LinkFraming.Channel, ByteArray) -> Unit,
        done: (HandshakeResult) -> Unit,
    ): Handshake {
        done(HandshakeResult.Success(SecureSession(SESSION_ID.copyOf(), authenticated = false, seal = { it }, open = { it })))
        return object : Handshake {
            override fun onRecord(channel: LinkFraming.Channel, record: ByteArray) {}
            override fun cancel() {}
        }
    }
}

/**
 * Reconnect pacing (LINK.md section 5): attempt n (1-based) waits
 * `min(max, base * 2^(n-1))` scaled by a uniform factor in `[1 - j, 1 + j]`, j = jitter ratio.
 */
object ReconnectBackoff {
    fun delayMs(attempt: Int, unitRandom: Double): Long {
        require(attempt >= 1) { "attempt is 1-based" }
        require(unitRandom in 0.0..1.0) { "unitRandom must be in [0, 1]" }
        val exp = minOf(attempt - 1, 30)
        val raw = minOf(LinkPolicy.RECONNECT_MAX_BACKOFF_MS.toLong(), LinkPolicy.RECONNECT_BASE_BACKOFF_MS.toLong() shl exp)
        val j = LinkPolicy.RECONNECT_JITTER_RATIO_PERCENT / 100.0
        val factor = 1.0 - j + 2.0 * j * unitRandom
        return Math.round(raw * factor)
    }
}

/**
 * The central's pace after definitive session-setup failures in a row (LINK.md section 5.1 "Pending work", rejection
 * back-off; constants.json `link.rejection_backoff`): the n-th (1-based) delays the next connect by
 * `min(max, base * 2^(n-1))`, without jitter (one central, one gateway: nothing to spread).
 */
object RejectionBackoff {
    fun delayMs(rejections: Int): Long {
        require(rejections >= 1) { "rejections is 1-based" }
        val exp = minOf(rejections - 1, 30)
        return minOf(LinkPolicy.REJECTION_BACKOFF_MAX_MS.toLong(), LinkPolicy.REJECTION_BACKOFF_BASE_MS.toLong() shl exp)
    }
}

/**
 * Session lifetime (LINK.md section 5.1 "Session lifetime"; DECISIONS D19 item 4). When a READY session is at least
 * [maxSessionAgeMs] old and [renewNow] says nothing is in use (no call, no pending operation, no transfer), the driver
 * closes it from this side with Close(SHUTDOWN) and reconnects: the new connection runs a new RECONNECT handshake from
 * the stored pairing, so the session gets fresh ephemeral and transport keys and nobody scans a QR. While [renewNow]
 * is false the session simply continues; renewal is retried at each liveness check. Only the companion (the
 * initiator) is given a policy. This bounds how long one set of session keys is used; it does not wipe the copies
 * `snow` leaves in freed memory (docs/security/RA-001-snow-key-state.md).
 */
class SessionRenewalPolicy(
    val maxSessionAgeMs: Long = LinkPolicy.SESSION_MAX_AGE_MS.toLong(),
    val renewNow: () -> Boolean,
) {
    init {
        require(maxSessionAgeMs > 0) { "maxSessionAgeMs must be positive" }
    }
}

/** A bounded timer that fires at least this late says so, once (`LinkDriver.noteLate`; a log line only, not policy). */
private const val LATE_NOTE_MS = 1_000L

/**
 * Runs the LK1 lifecycle ([LinkStateMachine]) over a real transport (LINK.md sections 5 and 9):
 * arms the per-state timers, performs the machine's actions through a [LinkPort], runs the
 * handshake through a [LinkAuthenticator], runs NV1 with EV1 envelopes (Hello, Capabilities,
 * Ready), carries application envelopes once READY, answers Ping, and paces reconnects.
 *
 * Not thread-safe: every call, including the port's callbacks and timer tasks, must come from one
 * serialized context (Android: one Handler thread; iOS: the main queue). Inputs that arrive while
 * an earlier one is being processed are queued, so re-entrant calls are safe.
 */
class LinkDriver(
    private val localRole: PeerRole,
    private val port: LinkPort,
    private val clock: LinkClock,
    private val authenticator: LinkAuthenticator,
    private val appVersion: String,
    private val capabilities: () -> List<CapabilityReport> = { emptyList() },
    /** Uniform doubles in [0, 1) for jitter, and random bytes for message ids. */
    private val random: kotlin.random.Random = kotlin.random.Random.Default,
    /**
     * The gateway keeps waiting for its companion: rediscover after a discovery timeout or exhausted reconnects, and
     * after a failed authentication or negotiation (with fresh state, after a pause that doubles with each failure in
     * a row and is reset at READY).
     */
    private val restartDiscoveryWhenIdle: Boolean = false,
    /** Session renewal for long sessions; null (the gateway, tests) means never. */
    private val sessionRenewal: SessionRenewalPolicy? = null,
    private val listener: Listener,
) {
    interface Listener {
        fun onStatus(state: LinkState, indication: LinkIndication?) {}
        fun onReady(agreed: NegotiationOutcome.Agreed, peerCapabilities: List<CapabilityReport>, authenticated: Boolean) {}

        /**
         * A PAIRING session reached READY: both sides have finished key confirmation, and the app commits the pairing
         * (ADR-0007 rev 2: no person compares a code). [code] is the session's 6-digit handshake check (PAIRING.md
         * section 6), logged for diagnostics only: never shown, never a key. Called once per such session, before [onReady].
         */
        fun onPairingConfirmed(code: String) {}
        fun onEnvelope(envelope: Envelope) {}
        fun onDiagnostic(line: String) {}
    }

    /**
     * How the probe of a [sendAcknowledged] record ended, told once to its `onOutcome`. A Pong proves only that the peer's
     * driver received the record, not that its app acted on it.
     */
    enum class Acknowledgement {
        /** The probe's Pong (or a later probe's: records arrive in order) came: the record arrived before it. */
        ACKNOWLEDGED,

        /**
         * No Pong by the probe deadline: the oldest waiting probe's [LinkPolicy.PROBE_REPLY_MS] passed, and every probe
         * still waiting is told then, so a later one may have waited less. A Pong that comes later is still consumed;
         * the outcome stays.
         */
        NO_PONG,

        /** The session ended (or the probe could not be sent) before a Pong came. */
        SESSION_ENDED,
    }

    private val machine = LinkStateMachine()
    val state: LinkState get() = machine.state

    /**
     * A copy of the current session's id (first 16 bytes of its handshake hash), or null without a session. The L2CAP
     * channel managers bind each channel's prologue to it (LINK.md 5.3). Read on the driver's context, e.g. in onReady.
     */
    val currentSessionId: ByteArray? get() = session?.sessionId?.copyOf()

    /**
     * Central: rejected handshakes in a row (LINK.md 5.1 "Pending work", rejection back-off), 0 without a back-off. For
     * the app's screen and log, which otherwise show a delayed connect as CONNECTING. Read on the driver's context,
     * e.g. in onStatus.
     */
    val rejectedHandshakesInARow: Int get() = rejectionsInARow

    /**
     * Central: how many peers the port was asked to pass over since the back-off began ([LinkPort.excludeLastPeer]; each
     * counted once, however often its window started again), 0 without. Read on the driver's context.
     */
    val peersExcludedAfterRejections: Int get() = excludedPeers.size

    /**
     * Central: handshakes left unanswered since the last authenticated READY (LINK.md 5.1 "Unanswered handshakes"): the
     * link ended, by the transport's loss or the authenticate timeout, after this side's first handshake record was
     * handed to the transport and before any record from the peer. Diagnostics only: never a rejection, never a pace,
     * never persisted; always 0 on the gateway. Read on the driver's context.
     */
    val unansweredHandshakesSinceReady: Int get() = unansweredSinceReady

    /**
     * Central: at least [LinkPolicy.UNANSWERED_HINT_AFTER_IN_A_ROW] unanswered handshakes since the last authenticated
     * READY, the first at least [LinkPolicy.UNANSWERED_HINT_MIN_SPAN_MS] ago on this driver's clock. Computed when read
     * (no timer is armed for it). For the iPhone's not-answered hint only: nothing in the driver depends on it. Read on
     * the driver's context.
     */
    val notRecognisedHintDue: Boolean get() = unansweredHintDue()

    private val outboundDirection = when (localRole) {
        PeerRole.PEER_ROLE_ANDROID_GATEWAY -> Direction.DIRECTION_GATEWAY_TO_COMPANION
        PeerRole.PEER_ROLE_IOS_COMPANION -> Direction.DIRECTION_COMPANION_TO_GATEWAY
        else -> throw IllegalArgumentException("local role must be gateway or companion")
    }
    private val roleNumber = if (localRole == PeerRole.PEER_ROLE_ANDROID_GATEWAY) {
        NegotiationOffer.ROLE_ANDROID_GATEWAY
    } else {
        NegotiationOffer.ROLE_IOS_COMPANION
    }

    /** The companion is the central (LINK.md 5.2): it scans and connects, so the rules for its pending work apply. */
    private val isCentral = localRole == PeerRole.PEER_ROLE_IOS_COMPANION

    // Serialized input queue (re-entrancy guard).
    private val inbox = ArrayDeque<() -> Unit>()
    private var draining = false

    // Per-state timer.
    private var stateTimer: LinkTimer? = null

    // Current connection.
    private var transport: UnitTransport? = null
    private var records: RecordLink? = null
    private var handshake: Handshake? = null
    /** Set while [Handshake.onRecord] runs; a result reported meanwhile is kept in [syncResult]. */
    private var inHandshakeRecord = false
    private var syncResult: HandshakeResult? = null
    private var session: SecureSession? = null

    /** The confirmation code of the session being negotiated, reported once at READY. */
    private var pendingCode: String? = null
    private var receiver: EnvelopeReceiver? = null
    private var sessionStartMs = 0L
    private var outSequence = 0L

    // Negotiation progress for the current session.
    private var agreed: NegotiationOutcome.Agreed? = null
    private var peerCapabilities: List<CapabilityReport> = emptyList()
    private var sentReady = false
    private var peerReady = false

    // Liveness while READY/DEGRADED (LINK.md section 5.1): no silence rule; only probes have deadlines.
    /** One of the driver's own probe Pings not yet answered: its message id, when its Pong is due, who is told. */
    private class Probe(val id: ByteString, val dueMs: Long, val onOutcome: ((Acknowledgement) -> Unit)?)

    /** The probes not yet answered, oldest first. */
    private val probes = ArrayDeque<Probe>()
    /** Ids of probes whose deadline passed (at most 16): a late Pong is still the driver's, never the app's. */
    private val expiredProbes = ArrayDeque<ByteString>()
    private var probeTimer: LinkTimer? = null

    // Session lifetime ([SessionRenewalPolicy]).
    private var renewalTimer: LinkTimer? = null
    private var readyAtMs = 0L
    private var renewalDeferredLogged = false

    // Pending work (LINK.md 5.1 "Pending work").
    /** CONNECTING: the port reported link up; the connect limit (service discovery and subscribing) runs from then on. */
    private var linkIsUp = false
    /** Central: a connect the driver asked for, or a link the port brought up, that no transport adopted yet. */
    private var connectOpen = false
    /** Central: the driver asked the port to scan and has not stopped it. */
    private var looking = false
    /** Central: re-issues a connect that is still pending after a discovery window ([refreshPendingConnect]). */
    private var refreshTimer: LinkTimer? = null
    /**
     * Central: connections that ended before READY once the peer was found, since the last READY or the last return to
     * DISCONNECTED or REVOKED. While it is not 0 the back-off is a real pause: a discovery during it connects at once,
     * but with a start delay until the back-off ends ([LinkPort.openConnection] with a delay).
     */
    private var failedAfterFound = 0
    /** Central: when the current back-off ends (clock time); a discovery before then after a failure is paced to it. */
    private var backoffEndsMs = 0L

    // Reconnect pacing.
    private var attempt = 0
    private var attemptTimer: LinkTimer? = null

    /** What a running attempt waits for: the scan's result, the pending connect, or (after link up) the GATT setup. */
    private enum class AttemptStage { LOOKING, CONNECT_PENDING, LINK_UP }

    /** null between attempts (the back-off). */
    private var attemptStage: AttemptStage? = null
    private val attemptRunning: Boolean get() = attemptStage != null

    // restartDiscoveryWhenIdle after a failed AUTHENTICATE / NEGOTIATE: failures since the last READY (or since the
    // gateway's own UI ended a pause, [resumeDiscoveryNow]), and the pause.
    private var idleFailures = 0
    private var idleTimer: LinkTimer? = null

    // Rejection back-off (LINK.md 5.1 "Pending work"; EV-B04-BG-2 F7), central only.
    /**
     * Definitive session-setup failures in a row (a rejected handshake, Failed(AUTHENTICATE), or an NV1 rejection,
     * Failed(NEGOTIATE)) since the last authenticated READY, Stop, revoke or [resetRejectionBackoff]. BLE failures and
     * timeouts never count: they are transient, and the reconnect back-off paces them.
     */
    private var rejectionsInARow = 0

    /** When the current rejection back-off ends (clock time): no connect of this side starts before then. */
    private var rejectionBackoffEndsMs = 0L

    /**
     * Each peer's share of [rejectionsInARow], by [LinkPort.lastPeer]: a peer is passed over only from its own
     * [LinkPolicy.REJECTION_EXCLUDE_AFTER_IN_A_ROW]-th failure on (review round 7: with one shared count, a stray's
     * twelve passed the paired gateway over at the gateway's first failure).
     */
    private val rejectionsOfPeer = HashMap<Any, Int>()

    /** The peers the port was asked to pass over ([LinkPort.excludeLastPeer]) since the back-off began. */
    private val excludedPeers = HashSet<Any>()

    /**
     * The current connection's peer has sent a record. A session-setup failure before that is this side's own (its key
     * read failed: `no keys for RECONNECT`): paced like any rejection, held against no peer (review round 7).
     */
    private var peerSentRecord = false

    // Unanswered handshakes (LINK.md 5.1 "Unanswered handshakes"; ADR-0005 amendment 2026-12-06, decision 3), central only.
    /** When this side's first handshake record on the current connection was handed to the transport; null before. */
    private var firstHandshakeRecordSentAtMs: Long? = null

    /** Handshakes left unanswered since the last authenticated READY ([noteUnanswered]); only that READY resets it. */
    private var unansweredSinceReady = 0

    /** When the first of [unansweredSinceReady] ended (clock time). */
    private var firstUnansweredAtMs = 0L

    /** The line saying the hint is due was logged since the last reset. */
    private var hintDueLogged = false

    // ---- Inputs from the app ----

    fun start() = post { feed(LinkEvent.StartDiscovery, null) }

    /** User disconnect. The Close(USER_DISCONNECT) record is best effort: the connection is dropped right after. */
    fun stop() = post {
        cancelIdleRestart()
        clearRejections("stop")
        sendCloseIfOpen(CloseReason.CLOSE_REASON_USER_DISCONNECT)
        feed(LinkEvent.Stop, null)
    }

    /**
     * End the current session from this side, e.g. when the pairing that authenticated it is cancelled, rejected or
     * revoked (PAIRING.md section 8, CLOSE_SESSION). Close(SHUTDOWN) goes first, best effort, so that the peer drops
     * the session at once and reconnects; then the session keys are discarded and the connection is dropped, as after
     * a lost link. Nothing is read from the old connection afterwards, whether or not the radio link really ends: on
     * the phones the gateway's disconnect request did not drop the iPhone, which kept getting Pongs (TEST_RESULTS #106).
     */
    fun closeSession() = post {
        if (transport == null) return@post
        diag("session closed by this side")
        sendCloseIfOpen(CloseReason.CLOSE_REASON_SHUTDOWN)
        dropConnection()
        feed(LinkEvent.LinkLost, machine.epoch)
    }

    /**
     * Debug probe for replay rejection on the phones (GATES.md G1, open item 2; the apps call it only in debug builds,
     * when a test argument asks for it): sends the last record this side sealed in the current session once more, as a
     * new LF1 record of the same channel. Its Noise nonce is already used, so the peer must refuse it: the record fails
     * authentication there, the peer drops the session and the link reconnects with a new handshake; nothing is
     * delivered twice. Logs `replay probe: …`; does nothing when no record was sent in this session.
     */
    fun replayLastRecordForTest() = post {
        val last = lastSealed
        val r = records
        if (last == null || r == null || session == null) {
            diag("replay probe: no record sent in this session yet")
            return@post
        }
        diag("replay probe: the last sealed record (${last.second.size} B, ${last.first}) sent again")
        r.send(last.first, last.second)
    }

    fun revoke() = post {
        cancelIdleRestart()
        clearRejections("revoke")
        feed(LinkEvent.Revoked, null)
    }

    /**
     * Central: forget the rejection back-off (LINK.md 5.1 "Pending work"): the app came to the front, or a new pairing
     * was scanned ([why] is logged). The peers the port passed over are readmitted. A connect already pending with the
     * back-off's start delay keeps it until it is re-issued: the app calls [refreshPendingConnect] next. Stop, revoke
     * and an authenticated READY reset the back-off too. Nothing happens without one.
     */
    fun resetRejectionBackoff(why: String) = post { clearRejections(why) }

    /**
     * Gateway: end the idle pause now (LINK.md 5.1 "Idle restart"), because the gateway's own UI has just opened a pairing
     * window ([why] is logged). Only that UI calls it (MainActivity's Pair, through LinkTestController and
     * GatewayLinkSession): never a peer event, a timer or a transport callback, so no peer can shorten the pause. While
     * the driver is DISCONNECTED with the pause pending, the pause is cancelled, the failure count starts again (the next
     * failure pauses 500 ms) and discovery starts at once. Otherwise nothing happens, the count included.
     */
    fun resumeDiscoveryNow(why: String) = post {
        if (machine.state != LinkState.DISCONNECTED || idleTimer == null) return@post
        val failures = idleFailures
        cancelIdleRestart()
        idleFailures = 0 // a failure after this pauses 500 ms again
        diag("idle pause ended ($why) after $failures failure(s) in a row")
        feed(LinkEvent.StartDiscovery, null)
    }

    /**
     * Send an application envelope body once READY (or DEGRADED). [fill] sets the body on the
     * builder; the driver sets every binding field. Returns false when the link is not ready or the
     * record exceeds the peer's negotiated limit.
     */
    fun send(channel: LinkFraming.Channel, fill: (Envelope.Builder) -> Unit): Boolean {
        if (machine.state != LinkState.READY && machine.state != LinkState.DEGRADED) return false
        return sendEnvelope(channel, fill)
    }

    /**
     * Send a record whose arrival this side must know (an event the peer has to receive, LINK.md 5.1 "Bounded
     * exchanges"): the envelope, then a probe Ping. The Pong must come within [LinkPolicy.PROBE_REPLY_MS]; records
     * arrive in order, so the Pong also means the envelope arrived. A missed Pong feeds QualityDropped (DEGRADED, then
     * `degraded_grace`, then a reconnect). Returns false, and sends no probe, when the envelope was not sent.
     *
     * True only means the envelope was handed to the transport. [onOutcome], when given, is told once how the probe
     * ended ([Acknowledgement]), always from a timer of its own (`clock.schedule(0)`), never inside this call or another
     * driver call: on the phones a transport failure inside the send ended the session before this call returned, and
     * the event had been logged as sent (device run 20261205-125741 B4). It is not told when this returns false.
     */
    fun sendAcknowledged(
        channel: LinkFraming.Channel,
        fill: (Envelope.Builder) -> Unit,
        onOutcome: ((Acknowledgement) -> Unit)? = null,
    ): Boolean {
        if (!send(channel, fill)) return false
        sendProbe(onOutcome) // the acknowledgement: its Pong follows the envelope
        return true
    }

    /**
     * Ask the peer for a sign of life now: one probe Ping whose Pong is due within [LinkPolicy.PROBE_REPLY_MS], with
     * the same consequence as in [sendAcknowledged]. Nothing requires a side to probe; an idle link is never judged.
     */
    fun probe() = post {
        if (machine.state == LinkState.READY || machine.state == LinkState.DEGRADED) sendProbe()
    }

    // ---- Inputs from the port ----

    /** Central only: the scan found the service. */
    fun onPeerFound() = post {
        when {
            machine.state == LinkState.DISCOVERING -> feed(LinkEvent.PeerFound, machine.epoch)
            machine.state == LinkState.RECONNECTING && attemptStage == AttemptStage.LOOKING -> attemptFoundPeer()
            machine.state == LinkState.RECONNECTING && isCentral && !attemptRunning -> peerFoundInBackoff()
            else -> diag("peer found in ${machine.state}: ignored")
        }
    }

    /**
     * The connection to the peer is established (central: CoreBluetooth `didConnect`), before service discovery and
     * subscribing. Until then a connect is a wait for the peer with no deadline; from then on the GATT setup limit
     * ([LinkPolicy.GATT_SETUP_TIMEOUT_MS]) bounds service discovery and subscribing (LINK.md 5.1 "Pending work"). The
     * peripheral reports it at the central's connection, before the central subscribes ([peripheralLinkUp]).
     */
    fun onLinkUp() = post {
        if (!isCentral) { // the peripheral: the central's connection, without the central's pending work
            return@post peripheralLinkUp()
        }
        when (machine.state) {
            LinkState.DISCOVERING -> {
                // A connect the port started by itself (a restored pending connect it took over).
                feed(LinkEvent.PeerFound, machine.epoch)
                if (machine.state == LinkState.CONNECTING) noteLinkUp()
            }
            LinkState.CONNECTING -> noteLinkUp()
            LinkState.RECONNECTING -> if (attemptRunning) {
                attemptLinkUp()
            } else {
                // The link is already up: it is used, not dropped, whether or not the back-off is a pause.
                startAttemptNow("link up")
                attemptLinkUp()
            }
            else -> diag("link up in ${machine.state}: ignored")
        }
    }

    /**
     * Central only: the port has just issued a connect the driver asked for ([LinkPort.openConnection]) to its Bluetooth
     * stack, with [startDelayMs] as given to the stack (0: at once). The companion's transport reports it at every
     * connect it issues once asked: to the gateway it holds when the driver asks, else at its scan's first report of one
     * (a refreshed connect), and again when a newer advertisement replaces the pending connect (keeping the rest of a
     * start delay). The refresh window ([armRefresh]) then counts from this connect, not from the driver's ask, so a
     * connect is never re-issued before it has been pending one discovery window (round 4 of the review: a scan report
     * that came 29.5 s after a refresh, or that woke the app with the refresh timer overdue, started a connect that the
     * refresh cancelled 0.5 s later, or one turn later). Nothing happens unless a connect is pending.
     */
    fun onConnectStarted(startDelayMs: Long = 0L) = post { if (connectIsPending) armRefresh(maxOf(0L, startDelayMs)) }

    /**
     * Central: re-issue a pending connect now, e.g. when the app comes to the front (EV-B04-BG-1 B9: a connect pending
     * for at least about 20 s, most likely about 38 s, in the background was replaced when the app was opened, and
     * the new one completed 0.26 s later).
     * Not a failure and not an attempt; nothing happens unless a connect is pending (LINK.md 5.1 "Pending work").
     */
    fun refreshPendingConnect() = post { if (connectIsPending) refresh("asked by the app") }

    /**
     * A connection is open and units can flow both ways over [t]: the central calls this after service
     * discovery and enabling notifications; the peripheral when the central has enabled notifications
     * (a notification sent earlier would be lost).
     */
    fun onConnected(t: UnitTransport) = post {
        when {
            machine.state == LinkState.DISCOVERING -> {
                // Peripheral: the central found us and connected in one step.
                feed(LinkEvent.PeerFound, machine.epoch)
                adopt(t)
                feed(LinkEvent.Connected, machine.epoch)
            }
            machine.state == LinkState.CONNECTING && transport == null -> {
                adopt(t)
                feed(LinkEvent.Connected, machine.epoch)
            }
            machine.state == LinkState.RECONNECTING && attemptRunning -> {
                cancelAttempt()
                adopt(t)
                feed(LinkEvent.ReconnectSucceeded, machine.epoch)
            }
            else -> {
                diag("connection in ${machine.state}: closed")
                t.close()
            }
        }
    }

    /**
     * The connection attempt failed before it opened. Central: the connect failed, or its link went before service
     * discovery and subscribing finished. Peripheral: a central that connected (link up) went before it subscribed.
     */
    fun onConnectFailed() = post {
        if (!isCentral) { // the peripheral: only an attempt's link up can fail; elsewhere nothing changes (as before)
            if (machine.state == LinkState.RECONNECTING && attemptStage == AttemptStage.LINK_UP) {
                endAttempt("the central disconnected before subscribing")
            }
            return@post
        }
        connectOpen = false // whatever the port held for this connect is gone
        if (isCentral) looking = false // and the central's port may end its scan with it
        when {
            machine.state == LinkState.CONNECTING -> feed(LinkEvent.Failed(LinkPhase.CONNECT), machine.epoch)
            machine.state == LinkState.RECONNECTING && attemptRunning -> endAttempt("connect failed")
            isCentral && (machine.state == LinkState.DISCOVERING || machine.state == LinkState.RECONNECTING) -> {
                // Never wait with nothing pending (LINK.md 5.1 "Pending work").
                diag("connect failure in ${machine.state}: looking again")
                startLooking()
            }
            else -> diag("connect failure in ${machine.state}: ignored")
        }
    }

    /**
     * The connection carried by [t] is gone. Callbacks for an older connection are ignored. On the central, a loss in
     * AUTHENTICATING after this side's first handshake record and before any record from the peer is an unanswered
     * handshake ([noteUnanswered]); it stays a transient lost link.
     */
    fun onLinkLost(t: UnitTransport) = post {
        if (t !== transport) {
            diag("loss of a superseded connection: ignored")
            return@post
        }
        noteUnanswered("lost link")
        dropConnection()
        feed(LinkEvent.LinkLost, machine.epoch)
    }

    // ---- Machinery ----

    private fun post(input: () -> Unit) {
        inbox.addLast(input)
        if (draining) return
        draining = true
        try {
            while (inbox.isNotEmpty()) inbox.removeFirst().invoke()
        } finally {
            draining = false
        }
    }

    private fun feed(event: LinkEvent, epoch: Long?) {
        val from = machine.state
        val out = machine.accept(event, epoch)
        if (!out.accepted) {
            diag("$event in $from rejected: ${out.rejection}")
            return
        }
        diag("$from -> ${out.to} on $event")
        stateTimer?.cancel()
        stateTimer = null
        cancelRefresh()
        linkIsUp = false
        if (isCentral && out.to == LinkState.RECONNECTING && from != LinkState.READY && from != LinkState.DEGRADED) {
            failedAfterFound++ // CONNECTING and later: the peer was found, and the connection failed before READY
        }
        for (action in out.actions) perform(action)
        if (isCentral && out.to == LinkState.DISCONNECTED && isSetupRejection(event)) {
            noteSetupRejected() // before the listener: the app restarts discovery from its DISCONNECTED status
        }
        armStateTimer()
        listener.onStatus(out.to, out.indication)
        afterSettled(event)
    }

    private fun armStateTimer() {
        val ms = when (machine.state) {
            LinkState.DISCOVERING -> LinkPolicy.DISCOVERY_TIMEOUT_MS
            // No deadline before the link is up: a pending connect is a wait for the peer, not a failure (B9); the
            // central re-issues one that stays pending. The peripheral enters CONNECTING only with the subscription
            // (connected while DISCOVERING), so its limit is armed on entry; its link up, at the central's connection,
            // acts only in RECONNECTING (peripheralLinkUp).
            LinkState.CONNECTING -> if (linkIsUp || !isCentral) LinkPolicy.GATT_SETUP_TIMEOUT_MS else return armRefresh()
            LinkState.AUTHENTICATING -> LinkPolicy.AUTHENTICATE_TIMEOUT_MS
            LinkState.NEGOTIATING -> LinkPolicy.NEGOTIATE_TIMEOUT_MS
            LinkState.DEGRADED -> LinkPolicy.DEGRADED_GRACE_MS
            else -> return
        }
        armStateTimerFor(ms.toLong())
    }

    /**
     * DISCOVERING and DEGRADED wait for the peer, not for an exchange of ours: a timer of theirs that runs more than
     * [LinkPolicy.CHECK_INTERVAL_MS] late (this process was suspended or frozen meanwhile, TEST_RESULTS #87) does not
     * end the wait, since the peer's records or the scan's result may be queued behind it; the wait is armed again.
     * The handshake phases keep their bounded timeouts unchanged, and so does CONNECTING, whose timer is armed only at
     * link up and bounds service discovery and subscribing, an exchange with the peer.
     */
    private fun armStateTimerFor(ms: Long) {
        val epoch = machine.epoch
        val armedIn = machine.state
        val dueMs = clock.nowMs() + ms
        stateTimer = clock.schedule(ms) {
            post {
                if (machine.state != armedIn || epoch != machine.epoch) return@post
                val late = clock.nowMs() - dueMs
                val waitPaused = (armedIn == LinkState.DISCOVERING || armedIn == LinkState.DEGRADED) && late > LinkPolicy.CHECK_INTERVAL_MS
                if (waitPaused) {
                    val again = if (armedIn == LinkState.DEGRADED) LinkPolicy.PROBE_REPLY_MS.toLong() else ms
                    diag("$armedIn timer ran $late ms late: this side was paused, waiting another $again ms")
                    if (armedIn == LinkState.DEGRADED) sendProbe()
                    armStateTimerFor(again)
                } else {
                    if (armedIn == LinkState.CONNECTING || armedIn == LinkState.AUTHENTICATING || armedIn == LinkState.NEGOTIATING) {
                        noteLate("$armedIn limit", late) // a bounded exchange: CONNECTING's timer is armed only at link up
                    }
                    if (armedIn == LinkState.AUTHENTICATING) noteUnanswered("authenticate timeout")
                    feed(LinkEvent.Timeout, epoch)
                }
            }
        }
    }

    /**
     * How late a bounded exchange timer (CONNECTING after link up, AUTHENTICATING, NEGOTIATING, an attempt's GATT setup
     * limit) or the back-off timer fired: one line per firing, from [LATE_NOTE_MS] on (EV-B04-BG-3 F12, LINK.md 5.1
     * "Logs"). Only a note: what the timer does is unchanged; the waits' pause rule ("timer ran N ms late: this side was
     * paused") is another line, also unchanged.
     */
    private fun noteLate(what: String, late: Long) {
        if (late >= LATE_NOTE_MS) diag("$what fired $late ms late")
    }

    /** Idle-restart policy, applied after the transition settled. */
    private fun afterSettled(event: LinkEvent) {
        if (!restartDiscoveryWhenIdle || machine.state != LinkState.DISCONNECTED) return
        if (event == LinkEvent.Timeout || event == LinkEvent.ReconnectExhausted) {
            post { if (machine.state == LinkState.DISCONNECTED) feed(LinkEvent.StartDiscovery, null) }
        } else if (event is LinkEvent.Failed) {
            // Definitive for that connection, whose state is gone; not for the gateway, which waits for a new
            // connection with fresh state. The pause (reconnect backoff without jitter) slows repeated failures.
            idleFailures++
            val delay = ReconnectBackoff.delayMs(minOf(idleFailures, 31), 0.5)
            diag("waiting for a new connection in $delay ms (failure $idleFailures in a row)")
            cancelIdleRestart()
            idleTimer = clock.schedule(delay) {
                post {
                    idleTimer = null
                    if (machine.state == LinkState.DISCONNECTED) feed(LinkEvent.StartDiscovery, null)
                }
            }
        }
    }

    private fun cancelIdleRestart() {
        idleTimer?.cancel()
        idleTimer = null
    }

    /**
     * Central: a definitive session-setup failure (LINK.md 5.1 "Pending work", rejection back-off). The app restarts
     * discovery at once (the stored pairing's session never gives up), so without a pace a gateway that rejects every
     * handshake is retried about every 2 s (EV-B04-BG-2 B12: 45 times in 78 s against an LT1 echo test). Until the
     * back-off ends the next connect gets a start delay ([openConnection]), timed by the Bluetooth stack, never by a
     * timer of this process: the scan and then the pending connect are what is pending. The count paces every connect,
     * but a peer is held responsible only for its own failures ([LinkPort.lastPeer]), and only for failures after it
     * sent something: a failure of this side before that (no keys) blames no peer. From a peer's own
     * [LinkPolicy.REJECTION_EXCLUDE_AFTER_IN_A_ROW]-th failure in a row on, the port also passes that peer over for one
     * back-off cap ([LinkPort.excludeLastPeer]) while its scan goes on for any other: the bound that does not depend on
     * the stack honouring the start delay, as long as the peer keeps its identifier. The window ends by itself, since
     * the identifier is not authenticated (review round 7: a peer advertising from the gateway's address got the
     * gateway passed over until the owner acted); a reset ends it sooner (review round 6: the whole-central hold that
     * this replaces outlasted any peer that caused it, with nothing pending).
     */
    private fun noteSetupRejected() {
        rejectionsInARow++
        val delay = RejectionBackoff.delayMs(rejectionsInARow)
        rejectionBackoffEndsMs = clock.nowMs() + delay
        if (!peerSentRecord) {
            return diag("handshake rejected $rejectionsInARow times in a row: next attempt in $delay ms (this side failed before the peer sent anything: no peer is held responsible)")
        }
        val peer = port.lastPeer ?: AnyPeer
        val ofPeer = (rejectionsOfPeer[peer] ?: 0) + 1
        rejectionsOfPeer[peer] = ofPeer
        if (ofPeer < LinkPolicy.REJECTION_EXCLUDE_AFTER_IN_A_ROW) {
            return diag("handshake rejected $rejectionsInARow times in a row: next attempt in $delay ms")
        }
        excludedPeers += peer
        val window = LinkPolicy.REJECTION_BACKOFF_MAX_MS.toLong()
        port.excludeLastPeer(window)
        diag("handshake rejected $rejectionsInARow times in a row, $ofPeer by that peer: it is passed over for $window ms; the scan goes on, next attempt in $delay ms")
    }

    /** The key of a port that cannot tell peers apart ([LinkPort.lastPeer] null). */
    private object AnyPeer

    /**
     * A definitive session-setup failure: the handshake rejected (Failed(AUTHENTICATE)) or NV1 rejected (Failed(NEGOTIATE)).
     * Timeouts and lost links are transient (RECONNECTING) and never count.
     */
    private fun isSetupRejection(event: LinkEvent): Boolean =
        event is LinkEvent.Failed && (event.phase == LinkPhase.AUTHENTICATE || event.phase == LinkPhase.NEGOTIATE)

    /** Central: what is left of the rejection back-off (0: none runs). */
    private fun rejectionRestMs(): Long =
        if (!isCentral || rejectionsInARow == 0) 0L else maxOf(0L, rejectionBackoffEndsMs - clock.nowMs())

    private fun clearRejections(why: String) {
        if (rejectionsInARow == 0) return
        diag("rejection back-off reset ($why) after $rejectionsInARow rejected handshake(s) in a row")
        if (excludedPeers.isNotEmpty()) port.readmitExcludedPeers()
        rejectionsInARow = 0
        rejectionBackoffEndsMs = 0L
        rejectionsOfPeer.clear()
        excludedPeers.clear()
    }

    /**
     * Central: the link ended ([cause]: the transport's loss, or the authenticate timeout) while AUTHENTICATING, after
     * this side's first handshake record was handed to the transport and before any record from the peer (LINK.md 5.1
     * "Unanswered handshakes"). A refused RECONNECT ends that way (the gateway sends nothing before a session and drops
     * the central), and so do a gateway out of reach, a device posing as the gateway and a jammed link: nothing tells
     * them apart, so this is diagnostics only. It is counted and logged, never a rejection ([noteSetupRejected]), never a
     * peer passed over, never a pace or a timeout; the lost link or timeout stays transient. Called only from
     * [onLinkLost] and the AUTHENTICATING timer: an LF1 error from the peer (it sent bytes) and a local close never count.
     */
    private fun noteUnanswered(cause: String) {
        if (!(isCentral && machine.state == LinkState.AUTHENTICATING && !peerSentRecord)) return
        val sentAt = firstHandshakeRecordSentAtMs ?: return
        val now = clock.nowMs()
        unansweredSinceReady++
        if (unansweredSinceReady == 1) firstUnansweredAtMs = now
        diag("handshake unanswered: the link ended ($cause) ${now - sentAt} ms after this side's first handshake record, before any record from the peer: $unansweredSinceReady since the last authenticated READY (transient; nothing changed)")
        if (hintDueLogged || !unansweredHintDue()) return
        hintDueLogged = true
        diag("handshake unanswered $unansweredSinceReady times over ${(now - firstUnansweredAtMs) / 1000} s since the last authenticated READY: the gateway may no longer know this iPhone, or the link is disturbed; nothing changed, the search goes on")
    }

    /** [notRecognisedHintDue]: on this driver's clock, now. */
    private fun unansweredHintDue(): Boolean =
        unansweredSinceReady >= LinkPolicy.UNANSWERED_HINT_AFTER_IN_A_ROW &&
            clock.nowMs() - firstUnansweredAtMs >= LinkPolicy.UNANSWERED_HINT_MIN_SPAN_MS

    /** Only an authenticated READY resets the unanswered count ([enterReady]); a new driver starts at zero. */
    private fun clearUnanswered(why: String) {
        if (unansweredSinceReady == 0) return
        diag("unanswered handshakes reset ($why) after $unansweredSinceReady")
        unansweredSinceReady = 0
        firstUnansweredAtMs = 0L
        hintDueLogged = false
    }

    /** CONNECTING: the link is up; the GATT setup limit (`gatt_setup`) now bounds service discovery and subscribing. */
    private fun noteLinkUp() {
        if (linkIsUp) return diag("link up again in CONNECTING: ignored")
        linkIsUp = true
        cancelRefresh()
        diag("link up: service discovery and subscribing within ${LinkPolicy.GATT_SETUP_TIMEOUT_MS} ms")
        stateTimer?.cancel()
        armStateTimer() // from link up: the GATT setup limit
    }

    private fun startLooking() {
        port.startDiscovery()
        looking = true
    }

    private fun stopLooking() {
        port.stopDiscovery()
        looking = false
    }

    /**
     * [startDelayMs] > 0: the port's Bluetooth stack starts the connect that much later ([LinkPort.openConnection]). The
     * connects the driver asks for all pass here: none is asked to start before the rejection back-off ends
     * ([noteSetupRejected]).
     */
    private fun openConnection(startDelayMs: Long = 0L) {
        val rest = rejectionRestMs()
        val delay = maxOf(startDelayMs, rest)
        if (rest > startDelayMs) diag("rejection back-off: the connect starts in $rest ms")
        if (delay > 0) port.openConnection(delay) else port.openConnection()
        if (isCentral) connectOpen = true
    }

    /** Central: whether a connect is pending (CONNECTING before link up, or an attempt that found the peer). */
    private val connectIsPending: Boolean
        get() = isCentral && when (machine.state) {
            LinkState.CONNECTING -> !linkIsUp
            LinkState.RECONNECTING -> attemptStage == AttemptStage.CONNECT_PENDING
            else -> false
        }

    /**
     * Central: a connect still pending one discovery window ([LinkPolicy.DISCOVERY_TIMEOUT_MS]) after it started is
     * re-issued ([refresh]). Not a deadline: the wait for the peer goes on, and a late timer only re-issues it later. A
     * connect can stay pending with no callback at all (B9: at least about 20 s, most likely about 38 s, while the
     * gateway advertised; or lost in a Bluetooth reset), so the central never relies on one pending connect forever.
     * Armed when the driver asks for the connect and again when the port reports that it issued it
     * ([onConnectStarted]): a port that connects only at its scan's report gets the whole window from then. When the
     * timer runs the refresh waits one turn of the driver's context ([refreshAfterATurn]).
     */
    private fun armRefresh(startDelayMs: Long = 0L) {
        refreshTimer?.cancel()
        val ms = LinkPolicy.DISCOVERY_TIMEOUT_MS + maxOf(startDelayMs, rejectionRestMs()) // from the connect's start
        val dueMs = clock.nowMs() + ms
        refreshTimer = clock.schedule(ms) {
            post {
                if (!connectIsPending) return@post
                refreshAfterATurn(late = clock.nowMs() - dueMs)
            }
        }
    }

    /**
     * One turn later (`schedule(0)`: behind what is already queued on the driver's context), and only once: a grace, not
     * a new wait (the app may run only briefly once woken, B9's condition (iii)). The Bluetooth event that woke the
     * process may be queued behind the timer: a link up leaves nothing to refresh, and a connect the port issues
     * meanwhile ([onConnectStarted]) arms a new window, which cancels this one. Every timer-driven refresh waits this
     * turn, not only a late one: the driver's clock (iOS: uptime) stops while the phone sleeps, so how late the timer ran
     * says little about how long the process was suspended. A timer more than [LinkPolicy.CHECK_INTERVAL_MS] late is
     * logged.
     */
    private fun refreshAfterATurn(late: Long) {
        if (late > LinkPolicy.CHECK_INTERVAL_MS) {
            diag("refresh timer ran $late ms late: this side was paused, a link up queued behind it goes first")
        }
        refreshTimer = clock.schedule(0L) {
            post { if (connectIsPending) refresh("no link up within ${LinkPolicy.DISCOVERY_TIMEOUT_MS} ms") }
        }
    }

    private fun cancelRefresh() {
        refreshTimer?.cancel()
        refreshTimer = null
    }

    /**
     * Central: the pending connect is cancelled with its scan, then the scan and the connect start again (the port
     * connects to the peer its new scan reports). The state, the attempt and its count stay as they are.
     */
    private fun refresh(why: String) {
        diag("pending connect refreshed ($why): scanning and connecting again, not a failure")
        port.closeConnection()
        connectOpen = false
        looking = false
        startLooking()
        openConnection()
        armRefresh()
    }

    /**
     * Central: never wait with nothing pending (LINK.md 5.1 "Pending work"). A connect or link the driver did not adopt
     * failed or stalled: it is dropped. Then the service scan runs, so that a discovery can wake this process.
     */
    private fun lookAgain() {
        if (connectOpen) {
            port.closeConnection()
            connectOpen = false
            looking = false // the port may end its scan with the connect (the companion's transport does)
        }
        if (!looking) startLooking()
    }

    private fun perform(action: LinkAction) {
        when (action) {
            LinkAction.START_SCAN -> startLooking()
            LinkAction.STOP_SCAN -> stopLooking()
            LinkAction.OPEN_CONNECTION -> openConnection()
            LinkAction.BEGIN_HANDSHAKE -> beginHandshake()
            LinkAction.BEGIN_NEGOTIATION -> beginNegotiation()
            LinkAction.ENTER_READY -> enterReady()
            LinkAction.SCHEDULE_RECONNECT -> scheduleReconnect()
            LinkAction.CLEANUP -> cleanup()
            LinkAction.ERASE_TRUST -> port.eraseTrust()
        }
    }

    private fun adopt(t: UnitTransport) {
        transport = t
        peerSentRecord = false
        firstHandshakeRecordSentAtMs = null
        connectOpen = false
        val r = RecordLink(t)
        r.onRecord = { channel, bytes -> post { onRecord(t, channel, bytes) } }
        r.onError = { code -> post { onFramingError(t, code) } }
        records = r
    }

    private fun beginHandshake() {
        val r = records ?: return
        val epoch = machine.epoch
        resetSessionState()
        firstHandshakeRecordSentAtMs = null
        handshake = authenticator.start(
            localRole,
            send = { channel, bytes ->
                r.send(channel, bytes)
                // Only once the record was handed to the transport: a send that throws marks nothing.
                if (firstHandshakeRecordSentAtMs == null) firstHandshakeRecordSentAtMs = clock.nowMs()
            },
            done = { result -> if (inHandshakeRecord) syncResult = result else post { onHandshakeDone(epoch, result) } },
        )
    }

    private fun onHandshakeDone(epoch: Long, result: HandshakeResult) {
        if (machine.state != LinkState.AUTHENTICATING || epoch != machine.epoch) {
            diag("handshake result for a superseded attempt: ignored")
            return
        }
        handshake = null
        when (result) {
            is HandshakeResult.Success -> {
                session = result.session
                pendingCode = result.session.confirmationCode
                if (!result.session.authenticated) diag("session is UNAUTHENTICATED (development build)")
                feed(LinkEvent.Authenticated, epoch)
            }
            is HandshakeResult.Failure -> {
                diag("handshake failed: ${result.reason}")
                feed(LinkEvent.Failed(LinkPhase.AUTHENTICATE), epoch)
            }
        }
    }

    private fun beginNegotiation() {
        val s = session ?: return
        receiver = EnvelopeReceiver(localRole, s.sessionId)
        sessionStartMs = clock.nowMs()
        outSequence = 0
        val offer = NegotiationOffer.currentBuild(roleNumber)
        sendEnvelope(LinkFraming.Channel.CONTROL) {
            it.setHello(
                Hello.newBuilder()
                    .setRole(localRole)
                    .setMinProtocolMajor(offer.minProtocolMajor.toInt())
                    .setMaxProtocolMajor(offer.maxProtocolMajor.toInt())
                    .setMaxProtocolMinor(offer.maxProtocolMinor.toInt())
                    .setAppVersion(appVersion)
                    .setMaxRecordBytes(offer.maxRecordBytes.toInt()),
            )
        }
    }

    private fun enterReady() {
        attempt = 0
        idleFailures = 0
        failedAfterFound = 0
        if (session?.authenticated == true) clearRejections("authenticated READY")
        if (session?.authenticated == true) clearUnanswered("authenticated READY")
        val a = agreed ?: return
        readyAtMs = clock.nowMs()
        renewalDeferredLogged = false
        sessionRenewal?.let { armRenewal(it.maxSessionAgeMs) }
        pendingCode?.let {
            // Logged here, not at the handshake's end: the initiator finishes XKpsk3 before the responder has
            // accepted message 3, so its code means nothing until the peer's first record opened (device run P5).
            pendingCode = null
            diag("pairing confirmation code $it")
            listener.onPairingConfirmed(it)
        }
        listener.onReady(a, peerCapabilities, session?.authenticated == true)
    }

    /**
     * Send one probe Ping and arm its deadline (LINK.md 5.1). Its Pong is consumed here, not given to the app. Used by
     * [probe], [sendAcknowledged] (with its [onOutcome]) and on entering DEGRADED (a last chance to recover within the
     * grace). A probe that cannot be sent (the session is gone) is told [Acknowledgement.SESSION_ENDED].
     */
    private fun sendProbe(onOutcome: ((Acknowledgement) -> Unit)? = null) {
        val id = ByteString.copyFrom(random.nextBytes(ProtocolLimits.MESSAGE_ID_BYTES))
        val sent = sendEnvelope(LinkFraming.Channel.CONTROL) {
            it.setMessageId(id).setPing(Ping.newBuilder().setNonce(ByteString.copyFrom(random.nextBytes(8))))
        }
        if (!sent) return tell(onOutcome, Acknowledgement.SESSION_ENDED)
        probes.addLast(Probe(id, clock.nowMs() + LinkPolicy.PROBE_REPLY_MS, onOutcome))
        if (probeTimer == null) armProbeTimer()
    }

    /** A probe's outcome reaches the app from a timer of its own, never from inside the driver's (or its caller's) stack. */
    private fun tell(onOutcome: ((Acknowledgement) -> Unit)?, outcome: Acknowledgement) {
        if (onOutcome != null) clock.schedule(0) { onOutcome(outcome) }
    }

    private fun armProbeTimer() {
        probeTimer?.cancel()
        probeTimer = null
        val dueMs = probes.firstOrNull()?.dueMs ?: return
        val epoch = machine.epoch
        probeTimer = clock.schedule(maxOf(0L, dueMs - clock.nowMs())) { post { probeDeadline(epoch, dueMs) } }
    }

    /**
     * The oldest probe's deadline. A deadline that runs more than [LinkPolicy.CHECK_INTERVAL_MS] late means this
     * process was suspended: the Pong may be queued behind this check, so every outstanding probe gets a new full
     * window instead of counting the pause as a failure (each keeps its outcome callback). A probe missed while READY
     * feeds QualityDropped; while DEGRADED the grace timer already decides. Every probe still waiting counts as missed
     * and is told NO_PONG, also one sent later whose own window has not ended yet.
     */
    private fun probeDeadline(epoch: Long, dueMs: Long) {
        probeTimer = null
        if (epoch != machine.epoch || (machine.state != LinkState.READY && machine.state != LinkState.DEGRADED)) return
        val now = clock.nowMs()
        val late = now - dueMs
        val probePaused = late > LinkPolicy.CHECK_INTERVAL_MS
        if (probePaused) {
            diag("probe deadline ran $late ms late: this side was paused, the Pong is awaited another ${LinkPolicy.PROBE_REPLY_MS} ms")
            val waiting = probes.toList()
            probes.clear()
            waiting.forEach { probes.addLast(Probe(it.id, now + LinkPolicy.PROBE_REPLY_MS, it.onOutcome)) }
            armProbeTimer()
            return
        }
        if (probes.isEmpty() || probes.first().dueMs > now) return armProbeTimer()
        val missed = probes.toList()
        probes.clear()
        missed.forEach { expiredProbes.addLast(it.id) }
        while (expiredProbes.size > 16) expiredProbes.removeFirst()
        missed.forEach { tell(it.onOutcome, Acknowledgement.NO_PONG) }
        if (machine.state == LinkState.READY) {
            diag("no Pong within ${LinkPolicy.PROBE_REPLY_MS} ms: link quality dropped")
            feed(LinkEvent.QualityDropped, epoch)
            if (machine.state == LinkState.DEGRADED) sendProbe()
        }
    }

    /** A Pong of the current session: true when it answered one of the driver's probes (consumed). */
    private fun probeAnswered(correlationId: ByteString): Boolean {
        val i = probes.indexOfFirst { it.id == correlationId }
        if (i < 0) return expiredProbes.remove(correlationId)
        // Records arrive in order: the Pong of a later probe also answers every earlier one.
        repeat(i + 1) { tell(probes.removeFirst().onOutcome, Acknowledgement.ACKNOWLEDGED) }
        armProbeTimer()
        return true
    }

    /** The session is ending: every probe still waiting is told SESSION_ENDED, once. */
    private fun cancelProbes() {
        probeTimer?.cancel()
        probeTimer = null
        val waiting = probes.toList()
        probes.clear()
        expiredProbes.clear()
        waiting.forEach { tell(it.onOutcome, Acknowledgement.SESSION_ENDED) }
    }

    /** [SessionRenewalPolicy]: a check when the session reaches its maximum age, then every check interval while due. */
    private fun armRenewal(delayMs: Long) {
        renewalTimer?.cancel()
        val epoch = machine.epoch
        renewalTimer = clock.schedule(maxOf(0L, delayMs)) {
            post {
                renewalTimer = null
                if (epoch != machine.epoch || (machine.state != LinkState.READY && machine.state != LinkState.DEGRADED)) return@post
                if (machine.state == LinkState.READY && renewIfDue(clock.nowMs())) return@post
                if (epoch == machine.epoch && (machine.state == LinkState.READY || machine.state == LinkState.DEGRADED)) {
                    armRenewal(LinkPolicy.CHECK_INTERVAL_MS.toLong())
                }
            }
        }
    }

    /** [SessionRenewalPolicy]: true when this check closed the session for renewal. */
    private fun renewIfDue(now: Long): Boolean {
        val policy = sessionRenewal ?: return false
        // Due by construction: the renewal timer is armed for maxSessionAgeMs at READY (mutation smoke K27).
        val age = now - readyAtMs
        if (!policy.renewNow()) {
            if (!renewalDeferredLogged) diag("session renewal due (age $age ms) but deferred: the link is in use")
            renewalDeferredLogged = true
            return false
        }
        diag("session renewal: age $age ms, nothing in use: closing to reconnect with fresh session keys")
        sendCloseIfOpen(CloseReason.CLOSE_REASON_SHUTDOWN)
        dropConnection()
        feed(LinkEvent.LinkLost, machine.epoch)
        return true
    }

    /** A record of the current session arrived (READY or DEGRADED). */
    private fun noteReceived() {
        if (machine.state == LinkState.DEGRADED) {
            diag("record received: link quality recovered")
            feed(LinkEvent.QualityRecovered, machine.epoch)
        }
    }

    private fun scheduleReconnect() {
        dropConnection()
        attempt++
        if (attempt > LinkPolicy.RECONNECT_MAX_ATTEMPTS) {
            val epoch = machine.epoch
            post { if (machine.state == LinkState.RECONNECTING) feed(LinkEvent.ReconnectExhausted, epoch) }
            return
        }
        val delay = ReconnectBackoff.delayMs(attempt, random.nextDouble())
        diag("reconnect attempt $attempt/${LinkPolicy.RECONNECT_MAX_ATTEMPTS} in $delay ms")
        // The central scans through the back-off (LINK.md 5.1 "Pending work"): with nothing pending, a suspended
        // process could not be woken, and its back-off timer could not fire.
        if (isCentral) lookAgain()
        backoffEndsMs = clock.nowMs() + delay
        val dueMs = backoffEndsMs
        attemptTimer = clock.schedule(delay) { post { beginAttempt(lateMs = clock.nowMs() - dueMs) } }
    }

    private fun beginAttempt(lateMs: Long) {
        if (machine.state != LinkState.RECONNECTING || attemptRunning) return
        noteLate("reconnect attempt $attempt: back-off timer", lateMs)
        attemptStage = AttemptStage.LOOKING
        // The central's scan already runs since the back-off began; the peripheral advertises now.
        if (!(isCentral && looking)) startLooking()
        armAttemptTimeout()
    }

    /**
     * Central, a discovery during the back-off (LINK.md 5.1 "Pending work"). It starts the next attempt at once, and
     * its connect is issued at once: the back-off timer may never fire while iOS keeps this process suspended or the
     * phone sleeps, and the scan has reported the peer now, maybe for the last time (a background scan reports a
     * peripheral once), so only a pending connect can still wake this process for it. After a connection that failed
     * once the peer was found the back-off is still a real pause, or a peer that keeps failing would be retried without
     * one: the connect is issued with a start delay until the back-off ends, timed by the port's Bluetooth stack, not
     * by a timer of this process ([LinkPort.openConnection] with a delay). Never a discovery held without a connect.
     */
    private fun peerFoundInBackoff() {
        if (failedAfterFound == 0) {
            startAttemptNow("peer found")
            return attemptFoundPeer()
        }
        val rest = maxOf(0L, backoffEndsMs - clock.nowMs())
        attemptTimer?.cancel()
        attemptTimer = null
        attemptStage = AttemptStage.LOOKING
        diag("reconnect attempt $attempt: peer found during the back-off after $failedAfterFound failed connection(s): connecting, the connect starts when the back-off ends, in $rest ms")
        attemptFoundPeer(rest)
    }

    /**
     * A discovery or a link up during the back-off (central), or a central's connection (peripheral, EV-B04-BG-3 F12),
     * starts the next attempt now, not when the timer fires.
     */
    private fun startAttemptNow(what: String) {
        attemptTimer?.cancel()
        attemptTimer = null
        diag("reconnect attempt $attempt: $what during the back-off, the attempt starts now")
        attemptStage = AttemptStage.LOOKING
    }

    /**
     * The attempt's scan found the peer: connect ([startDelayMs] > 0: paced, [peerFoundInBackoff]). No deadline before
     * the link is up (the attempt's scan window, if one is armed, ends nothing now: [armAttemptTimeout]); the port keeps
     * its scan next to the pending connect, and a connect that stays pending one discovery window after it started is
     * re-issued ([armRefresh]).
     */
    private fun attemptFoundPeer(startDelayMs: Long = 0L) {
        attemptStage = AttemptStage.CONNECT_PENDING
        stopLooking()
        openConnection(startDelayMs)
        if (isCentral) armRefresh(startDelayMs)
    }

    /**
     * The attempt's link is up: service discovery and subscribing get the GATT setup limit (`gatt_setup`), bounded like
     * the handshake (a late limit is not extended: it bounds an exchange with the peer, not a wait for it).
     */
    private fun attemptLinkUp() {
        if (attemptStage == AttemptStage.LINK_UP) {
            return diag(if (isCentral) "link up again in RECONNECTING: ignored" else "central connected again in RECONNECTING: ignored")
        }
        attemptTimer?.cancel()
        cancelRefresh()
        attemptStage = AttemptStage.LINK_UP
        connectOpen = true
        diag(
            if (isCentral) "link up: service discovery and subscribing within ${LinkPolicy.GATT_SETUP_TIMEOUT_MS} ms"
            else "central connected: it must subscribe within ${LinkPolicy.GATT_SETUP_TIMEOUT_MS} ms",
        )
        val dueMs = clock.nowMs() + LinkPolicy.GATT_SETUP_TIMEOUT_MS
        attemptTimer = clock.schedule(LinkPolicy.GATT_SETUP_TIMEOUT_MS.toLong()) {
            post {
                if (machine.state != LinkState.RECONNECTING || attemptStage != AttemptStage.LINK_UP) return@post
                noteLate("reconnect attempt $attempt: GATT setup limit", clock.nowMs() - dueMs)
                if (isCentral) endAttempt("service discovery and subscribing timed out") else endAttempt("the central did not subscribe in time")
            }
        }
    }

    /**
     * The peripheral (gateway): a central connected, before it subscribes (EV-B04-BG-3 F12, LINK.md 5.1 "Gateway link
     * up"). While DISCOVERING, and in any state but RECONNECTING, nothing changes: PeerFound comes with [onConnected] at
     * the subscription, as before. In RECONNECTING it is the attempt's link up: the attempt's limit counts from the
     * central's connection (`gatt_setup`), not from the attempt's start, and a central that connects during the back-off
     * starts the attempt at once instead of being closed at its subscription (B9 #1 of EV-B04-BG-3: the gateway cut two
     * connections by its attempt window, 3.5 s and 2.0 s after the iPhone connected, and closed one in its back-off).
     */
    private fun peripheralLinkUp() {
        if (machine.state != LinkState.RECONNECTING) return
        if (!attemptRunning) startAttemptNow("central connected")
        attemptLinkUp() // the attempt's limit counts from the central's connection
    }

    /**
     * While an attempt only scans it lasts at most `connect`. A timeout that runs more than
     * [LinkPolicy.CHECK_INTERVAL_MS] late (this process was suspended while the scan went on) is not a failed attempt:
     * the attempt gets another window, so suspended time never uses up the reconnect attempts (ADR-0009 decision 5).
     * Once the peer is found the pending connect has no deadline, until link up: the window then ends nothing (the
     * stage check below).
     */
    private fun armAttemptTimeout() {
        val dueMs = clock.nowMs() + LinkPolicy.CONNECT_TIMEOUT_MS
        attemptTimer = clock.schedule(LinkPolicy.CONNECT_TIMEOUT_MS.toLong()) {
            post {
                if (machine.state != LinkState.RECONNECTING || attemptStage != AttemptStage.LOOKING) return@post
                val late = clock.nowMs() - dueMs
                val attemptPaused = late > LinkPolicy.CHECK_INTERVAL_MS
                if (attemptPaused) {
                    diag("reconnect attempt $attempt: timer ran $late ms late: this side was paused, the attempt continues")
                    armAttemptTimeout()
                } else {
                    endAttempt("attempt timed out")
                }
            }
        }
    }

    private fun endAttempt(reason: String) {
        val peerWasFound = attemptStage != AttemptStage.LOOKING
        diag("reconnect attempt $attempt: $reason")
        cancelAttempt()
        if (isCentral && peerWasFound) failedAfterFound++
        if (!isCentral) {
            port.stopDiscovery()
            port.closeConnection()
        }
        // The central keeps looking: the next back-off drops what this attempt left pending and scans (lookAgain).
        scheduleReconnect()
    }

    private fun cancelAttempt() {
        attemptTimer?.cancel()
        attemptTimer = null
        cancelRefresh()
        attemptStage = null
    }

    private fun cleanup() {
        if (isCentral) {
            // Nothing is left pending once the link stops: a pending connect (also one with a start delay) is cancelled
            // with the port's connection; the scan is stopped. The pacing count starts again with the next round.
            if (connectOpen) {
                port.closeConnection()
                connectOpen = false
                looking = false
            }
            if (looking) stopLooking()
            failedAfterFound = 0
        } else if (attemptRunning) {
            port.stopDiscovery()
        }
        cancelAttempt()
        attempt = 0
        dropConnection()
    }

    private fun dropConnection() {
        handshake?.cancel()
        handshake = null
        resetSessionState()
        val t = transport
        transport = null
        records = null
        if (t != null) {
            port.closeConnection()
            if (isCentral) looking = false // the central's port may end its scan with the connection
            t.close()
        }
    }

    private fun resetSessionState() {
        syncResult = null
        cancelProbes()
        renewalTimer?.cancel()
        renewalTimer = null
        session?.let { s ->
            session = null
            try {
                s.close()
            } catch (_: Exception) {
                // freeing must never break the teardown; the keys go at collection instead
            }
        }
        lastSealed = null
        receiver = null
        agreed = null
        peerCapabilities = emptyList()
        sentReady = false
        peerReady = false
    }

    // ---- Records ----

    private fun onFramingError(t: UnitTransport, code: LinkFramingError) {
        if (t !== transport) return
        diag("LF1 error $code: link dropped")
        dropConnection()
        feed(LinkEvent.LinkLost, machine.epoch)
    }

    private fun onRecord(t: UnitTransport, channel: LinkFraming.Channel, bytes: ByteArray) {
        if (t !== transport) return
        peerSentRecord = true
        when (machine.state) {
            LinkState.AUTHENTICATING -> {
                val h = handshake ?: return
                val epoch = machine.epoch
                inHandshakeRecord = true
                try {
                    h.onRecord(channel, bytes)
                } finally {
                    inHandshakeRecord = false
                }
                syncResult?.let { syncResult = null; onHandshakeDone(epoch, it) }
            }
            LinkState.NEGOTIATING, LinkState.READY, LinkState.DEGRADED -> onSessionRecord(channel, bytes)
            else -> diag("record in ${machine.state}: dropped")
        }
    }

    private fun onSessionRecord(channel: LinkFraming.Channel, bytes: ByteArray) {
        val s = session ?: return
        val r = receiver ?: return
        val plain = s.open(bytes) ?: return protocolFailure("record failed authentication")
        if (machine.state == LinkState.READY || machine.state == LinkState.DEGRADED) noteReceived()
        when (val v = r.accept(channel.wire, plain)) {
            is EnvelopeVerdict.RejectedFatal -> protocolFailure("EV1 ${v.reason}")
            is EnvelopeVerdict.RejectedMessage ->
                if (machine.state == LinkState.NEGOTIATING) {
                    protocolFailure("EV1 ${v.reason} ${v.field} before READY")
                } else {
                    diag("EV1 ${v.reason} ${v.field}: message ignored")
                }
            is EnvelopeVerdict.Accepted -> onEnvelope(v.envelope)
        }
    }

    private fun onEnvelope(e: Envelope) {
        if (machine.state == LinkState.NEGOTIATING) return onNegotiationEnvelope(e)
        when (e.bodyCase) {
            Envelope.BodyCase.PING -> sendEnvelope(LinkFraming.Channel.CONTROL) {
                it.setCorrelationId(e.messageId).setPong(Pong.newBuilder().setNonce(e.ping.nonce))
            }
            Envelope.BodyCase.CLOSE -> {
                diag("peer closed: ${e.close.reason}")
                if (e.close.reason == CloseReason.CLOSE_REASON_USER_DISCONNECT) {
                    feed(LinkEvent.Stop, null)
                    if (restartDiscoveryWhenIdle) feed(LinkEvent.StartDiscovery, null)
                } else {
                    dropConnection()
                    feed(LinkEvent.LinkLost, machine.epoch)
                }
            }
            Envelope.BodyCase.HEARTBEAT -> {} // optional; any record received already counts in DEGRADED
            Envelope.BodyCase.PONG -> if (!probeAnswered(e.correlationId)) listener.onEnvelope(e)
            Envelope.BodyCase.HELLO, Envelope.BodyCase.READY, Envelope.BodyCase.CAPABILITIES ->
                diag("${e.bodyCase} after READY: ignored")
            else -> listener.onEnvelope(e)
        }
    }

    private fun onNegotiationEnvelope(e: Envelope) {
        when (e.bodyCase) {
            Envelope.BodyCase.HELLO -> {
                if (agreed != null) return protocolFailure("second Hello")
                val local = NegotiationOffer.currentBuild(roleNumber)
                when (val outcome = VersionNegotiation.negotiate(local, NegotiationOffer.from(e.hello))) {
                    is NegotiationOutcome.Rejected -> {
                        diag("NV1 rejected: ${outcome.reason}")
                        sendCloseIfOpen(CloseReason.CLOSE_REASON_PROTOCOL_ERROR)
                        feed(LinkEvent.Failed(LinkPhase.NEGOTIATE), machine.epoch)
                    }
                    is NegotiationOutcome.Agreed -> {
                        agreed = outcome
                        diag("NV1 agreed ${outcome.major}.${outcome.minor}, send limit ${outcome.sendMaxRecordBytes} B")
                        sendEnvelope(LinkFraming.Channel.CONTROL) {
                            it.setCapabilities(Capabilities.newBuilder().addAllReports(capabilities()))
                        }
                        sendEnvelope(LinkFraming.Channel.CONTROL) { it.setReady(Ready.getDefaultInstance()) }
                        sentReady = true
                        maybeNegotiated()
                    }
                }
            }
            Envelope.BodyCase.CAPABILITIES ->
                if (agreed == null) protocolFailure("Capabilities before Hello") else peerCapabilities = e.capabilities.reportsList
            Envelope.BodyCase.READY ->
                if (agreed == null) {
                    protocolFailure("Ready before Hello")
                } else {
                    peerReady = true
                    maybeNegotiated()
                }
            Envelope.BodyCase.CLOSE -> {
                diag("peer closed during negotiation: ${e.close.reason}")
                if (e.close.reason == CloseReason.CLOSE_REASON_PROTOCOL_ERROR) {
                    feed(LinkEvent.Failed(LinkPhase.NEGOTIATE), machine.epoch)
                } else {
                    dropConnection()
                    feed(LinkEvent.LinkLost, machine.epoch)
                }
            }
            else -> protocolFailure("${e.bodyCase} before READY")
        }
    }

    private fun maybeNegotiated() {
        if (sentReady && peerReady && machine.state == LinkState.NEGOTIATING) feed(LinkEvent.Negotiated, machine.epoch)
    }

    /** A protocol violation ends the session: definitive while negotiating, a reconnect once READY. */
    /** The last record sealed and sent in the current session (ciphertext only), for [replayLastRecordForTest]. */
    private var lastSealed: Pair<LinkFraming.Channel, ByteArray>? = null

    private fun protocolFailure(reason: String) {
        diag("protocol failure: $reason")
        sendCloseIfOpen(CloseReason.CLOSE_REASON_PROTOCOL_ERROR)
        if (machine.state == LinkState.NEGOTIATING) {
            feed(LinkEvent.Failed(LinkPhase.NEGOTIATE), machine.epoch)
        } else {
            dropConnection()
            feed(LinkEvent.LinkLost, machine.epoch)
        }
    }

    private fun sendCloseIfOpen(reason: CloseReason) {
        if (session == null || records == null) return
        sendEnvelope(LinkFraming.Channel.CONTROL) { it.setClose(Close.newBuilder().setReason(reason)) }
    }

    private fun sendEnvelope(channel: LinkFraming.Channel, fill: (Envelope.Builder) -> Unit): Boolean {
        val s = session ?: return false
        val r = records ?: return false
        val b = Envelope.newBuilder()
            .setProtocolMajor(agreed?.major?.toInt() ?: ProtocolVersion.MAJOR)
            .setProtocolMinor(agreed?.minor?.toInt() ?: ProtocolVersion.MINOR)
            .setMessageId(ByteString.copyFrom(random.nextBytes(ProtocolLimits.MESSAGE_ID_BYTES)))
            .setSessionId(ByteString.copyFrom(s.sessionId))
            .setDirection(outboundDirection)
            .setChannel(Channel.forNumber(channel.wire))
            .setSequence(outSequence + 1)
            .setSentSessionMs(clock.nowMs() - sessionStartMs)
        fill(b)
        val plain = b.build().toByteArray()
        if (plain.size > ProtocolLimits.MAX_LOGICAL_PAYLOAD_BYTES) {
            diag("envelope of ${plain.size} B exceeds the logical payload limit: not sent")
            return false
        }
        val sealed = s.seal(plain) ?: run {
            diag("envelope of ${plain.size} B could not be sealed: not sent")
            return false
        }
        // Before NV1 agrees only Hello/Close are sent; they are far below the minimum peer limit (1024 B).
        val limit = agreed?.sendMaxRecordBytes?.toLong() ?: ProtocolLimits.MIN_PEER_MAX_RECORD_BYTES.toLong()
        if (sealed.size > limit) {
            diag("record of ${sealed.size} B exceeds the peer's limit of $limit B: not sent")
            return false
        }
        r.send(channel, sealed)
        lastSealed = channel to sealed
        outSequence++
        return true
    }

    private fun diag(line: String) = listener.onDiagnostic(line)
}
