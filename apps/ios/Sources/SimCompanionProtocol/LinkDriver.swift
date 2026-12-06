import Foundation
import SwiftProtobuf

// LK1 link driver (packages/protocol/LINK.md sections 5 and 9). Mirrors LinkDriver.kt.

/// One-shot timers and the time base for `LinkDriver`; injected so host tests control time.
public protocol LinkClock: AnyObject {
    func nowMs() -> Int64
    /// Run `task` once after `delayMs` on the driver's serialized context.
    func schedule(afterMs delayMs: Int64, _ task: @escaping () -> Void) -> LinkTimer
}

public protocol LinkTimer {
    func cancel()
}

/// The platform side of `LinkDriver`: one implementation per role and transport. The driver
/// calls these on its serialized context; the port reports back through `peerFound()`, `linkUp()`,
/// `connectStarted(startDelayMs:)`, `connected(_:)`, `connectFailed()` and `linkLost(_:)` on the same context.
///
/// Central (LINK.md 5.1 "Pending work"): the driver never relies on a scan surviving `closeConnection()` or on a pending
/// connect surviving `startDiscovery()`; the companion's port couples them in one transport per attempt.
public protocol LinkPort: AnyObject {
    /// Central: scan for the service. Peripheral: advertise.
    func startDiscovery()
    /// Central: stop looking. A central whose connect is pending may keep its own service scan next to it until the
    /// link is up (a newer advertisement of the peer then replaces the pending connect); it must not cancel the connect.
    func stopDiscovery()
    /// Central: connect to the peer last reported by `peerFound()`; if the scan of the last `startDiscovery()` has not
    /// reported one yet, to the first peer it reports (a refreshed pending connect). Peripheral: nothing to do. A port
    /// that issues the connect later than this call (at its scan's report) says when with `connectStarted`.
    func openConnection()
    /// Central: `openConnection()`, but the connect starts only `startDelayMs` from now, timed by the platform's
    /// Bluetooth stack (iOS: `CBConnectPeripheralOptionStartDelayKey`), not by a timer of this process: a suspended
    /// process's timers do not run, while a delayed connect is pending work that can wake it (LINK.md 5.1 "Pending
    /// work"). The driver paces connects to a peer whose connections keep failing with it. A port that cannot delay a
    /// connect connects at once (the default below).
    func openConnection(startDelayMs: Int64)
    /// Drop the current connection, or cancel a pending connect, if any. Must not call back into the driver
    /// synchronously.
    func closeConnection()
    /// Central: who the peer of the last connection that became ready is, so that the rejection back-off counts each
    /// peer's failures apart (LINK.md 5.1 "Pending work"): an opaque value the driver only compares, keeps in memory
    /// until the back-off is reset and never logs (iOS: the peripheral's CoreBluetooth identifier). nil: the port cannot
    /// tell peers apart (the default below); the driver then counts every peer as one.
    var lastPeer: AnyHashable? { get }
    /// Central: the peer of the connection just closed (`lastPeer`) failed session setup for the
    /// `LinkPolicy.rejectionExcludeAfterInARow`-th time in a row or later (LINK.md 5.1 "Pending work"). For `forMs` from
    /// now on the port neither holds, reports nor connects to that peer, and its scan goes on for any other; a later call
    /// for the same peer starts its window again, and `readmitExcludedPeers()` ends every window at once. In memory only.
    /// A port that cannot tell peers apart does nothing (the default below). Must not call back into the driver
    /// synchronously.
    func excludeLastPeer(forMs: Int64)
    /// Central: forget every peer `excludeLastPeer(forMs:)` passed over (the rejection back-off was reset). A scan that is only
    /// looking starts again, so that it reports them again (iOS reports a peripheral once per scan). Must not call back
    /// into the driver synchronously.
    func readmitExcludedPeers()
    /// Delete stored pairing material (Revoke).
    func eraseTrust()
}

public extension LinkPort {
    func openConnection(startDelayMs: Int64) { openConnection() }
    var lastPeer: AnyHashable? { nil }
    func excludeLastPeer(forMs: Int64) {}
    func readmitExcludedPeers() {}
}

/// The outcome of the AUTHENTICATE phase. `seal` and `open` protect one record each way; `open`
/// returns nil for a record that fails authentication, `seal` returns nil when the session cannot
/// protect this record (too large for the record protection, or the session has ended).
public final class SecureSession {
    public let sessionID: [UInt8]
    /// False only for `DevelopmentNoAuthentication`.
    public let authenticated: Bool
    public let seal: ([UInt8]) -> [UInt8]?
    public let open: ([UInt8]) -> [UInt8]?
    /// After a PAIRING: the 6-digit code both phones show (PAIRING.md section 6); nil otherwise. Not secret.
    public let confirmationCode: String?
    /// Frees the session's keys (the native Noise session) at once (ADR-0005 item 5). The driver calls it once, when
    /// the session ends; `seal` and `open` are not called afterwards.
    public let close: () -> Void

    public init(sessionID: [UInt8], authenticated: Bool,
                seal: @escaping ([UInt8]) -> [UInt8]?, open: @escaping ([UInt8]) -> [UInt8]?,
                confirmationCode: String? = nil, close: @escaping () -> Void = {}) {
        precondition(sessionID.count == ProtocolLimits.sessionIdBytes, "session id must be 16 bytes")
        self.sessionID = sessionID
        self.authenticated = authenticated
        self.seal = seal
        self.open = open
        self.confirmationCode = confirmationCode
        self.close = close
    }
}

public enum HandshakeResult {
    case success(SecureSession)
    /// Wrong peer, bad key or a malformed handshake: definitive (LINK.md AUTHENTICATING).
    case failure(String)
}

/// A running handshake. Records that arrive while it runs are passed to `onRecord`. A result reported
/// from inside `onRecord` takes effect before the next record is processed, so a peer's first session
/// record that follows its last handshake message closely is not lost.
public protocol LinkHandshake: AnyObject {
    func onRecord(_ channel: LinkFraming.Channel, _ record: [UInt8])
    func cancel()
}

/// The ADR-0005 handshake (B02). `start` may complete synchronously; the driver queues the result.
public protocol LinkAuthenticator {
    func start(localRole: SCv1_PeerRole,
               send: @escaping (LinkFraming.Channel, [UInt8]) -> Void,
               done: @escaping (HandshakeResult) -> Void) -> LinkHandshake
}

/// NOT authentication. Development builds only, until ADR-0005 (B02) is implemented: it completes
/// at once, exchanges nothing, uses the all-zero session id as a visible "unauthenticated" marker,
/// and passes records through unchanged. Sessions built on it are transport tests, never G1
/// evidence. Production builds must not reference it.
public struct DevelopmentNoAuthentication: LinkAuthenticator {
    public static let sessionID = [UInt8](repeating: 0, count: ProtocolLimits.sessionIdBytes)

    private final class Idle: LinkHandshake {
        func onRecord(_ channel: LinkFraming.Channel, _ record: [UInt8]) {}
        func cancel() {}
    }

    public init() {}

    public func start(localRole: SCv1_PeerRole,
                      send: @escaping (LinkFraming.Channel, [UInt8]) -> Void,
                      done: @escaping (HandshakeResult) -> Void) -> LinkHandshake {
        done(.success(SecureSession(sessionID: Self.sessionID, authenticated: false, seal: { $0 }, open: { $0 })))
        return Idle()
    }
}

/// Reconnect pacing (LINK.md section 5): attempt n (1-based) waits `min(max, base * 2^(n-1))`
/// scaled by a uniform factor in `[1 - j, 1 + j]`, j = jitter ratio.
public enum ReconnectBackoff {
    public static func delayMs(attempt: Int, unitRandom: Double) -> Int64 {
        precondition(attempt >= 1, "attempt is 1-based")
        precondition((0.0...1.0).contains(unitRandom), "unitRandom must be in [0, 1]")
        let exp = min(attempt - 1, 30)
        let raw = min(Int64(LinkPolicy.reconnectMaxBackoffMs), Int64(LinkPolicy.reconnectBaseBackoffMs) << Int64(exp))
        let j = Double(LinkPolicy.reconnectJitterRatioPercent) / 100.0
        let factor = 1.0 - j + 2.0 * j * unitRandom
        return Int64((Double(raw) * factor).rounded())
    }
}

/// The central's pace after definitive session-setup failures in a row (LINK.md section 5.1 "Pending work", rejection
/// back-off; constants.json `link.rejection_backoff`): the n-th (1-based) delays the next connect by
/// `min(max, base * 2^(n-1))`, without jitter (one central, one gateway: nothing to spread).
public enum RejectionBackoff {
    public static func delayMs(rejections n: Int) -> Int64 {
        precondition(n >= 1, "rejections is 1-based")
        let exp = min(n - 1, 30)
        return min(Int64(LinkPolicy.rejectionBackoffMaxMs), Int64(LinkPolicy.rejectionBackoffBaseMs) << Int64(exp))
    }
}

/// Randomness for `LinkDriver`: uniform doubles in [0, 1) for jitter and bytes for message ids.
public struct LinkRandom {
    public var unit: () -> Double
    public var bytes: (Int) -> [UInt8]

    public init(unit: @escaping () -> Double, bytes: @escaping (Int) -> [UInt8]) {
        self.unit = unit
        self.bytes = bytes
    }

    public static var system: LinkRandom {
        LinkRandom(unit: { Double.random(in: 0..<1) },
                   bytes: { n in (0..<n).map { _ in UInt8.random(in: 0...255) } })
    }
}

public protocol LinkDriverListener: AnyObject {
    func linkStatus(_ state: LinkState, indication: LinkIndication?)
    /// `agreed` is always `.agreed`.
    func linkReady(_ agreed: NegotiationOutcome, peerCapabilities: [SCv1_CapabilityReport], authenticated: Bool)
    func linkEnvelope(_ envelope: SCv1_Envelope)
    func linkDiagnostic(_ line: String)
    /// A PAIRING session reached READY: both sides have finished key confirmation. `code` is its confirmation code
    /// (PAIRING.md section 6) for the app's pairing flow. Called once per such session, just before `linkReady`.
    func linkPairingCode(_ code: String)
}

public extension LinkDriverListener {
    func linkPairingCode(_ code: String) {}
    func linkStatus(_ state: LinkState, indication: LinkIndication?) {}
    func linkReady(_ agreed: NegotiationOutcome, peerCapabilities: [SCv1_CapabilityReport], authenticated: Bool) {}
    func linkEnvelope(_ envelope: SCv1_Envelope) {}
    func linkDiagnostic(_ line: String) {}
}

/// Session lifetime (LINK.md section 5.1 "Session lifetime"; DECISIONS D19 item 4), mirroring SessionRenewalPolicy in
/// LinkDriver.kt. When a READY session is at least `maxSessionAgeMs` old and `renewNow` says nothing is in use (no
/// call, no pending operation, no transfer), the driver closes it from this side with Close(SHUTDOWN) and reconnects:
/// the new connection runs a new RECONNECT handshake from the stored pairing, so the session gets fresh ephemeral and
/// transport keys and nobody scans a QR. While `renewNow` is false the session simply continues; renewal is retried at
/// each liveness check. Only the companion (the initiator) is given a policy. This bounds how long one set of session
/// keys is used; it does not wipe the copies `snow` leaves in freed memory (docs/security/RA-001-snow-key-state.md).
public struct SessionRenewalPolicy {
    public let maxSessionAgeMs: Int64
    public let renewNow: () -> Bool

    public init(maxSessionAgeMs: Int64 = Int64(LinkPolicy.sessionMaxAgeMs), renewNow: @escaping () -> Bool) {
        precondition(maxSessionAgeMs > 0, "maxSessionAgeMs must be positive")
        self.maxSessionAgeMs = maxSessionAgeMs
        self.renewNow = renewNow
    }
}

/// Runs the LK1 lifecycle (`LinkStateMachine`) over a real transport: arms the per-state timers,
/// performs the machine's actions through a `LinkPort`, runs the handshake through a
/// `LinkAuthenticator`, runs NV1 with EV1 envelopes (Hello, Capabilities, Ready), carries
/// application envelopes once READY, answers Ping, and paces reconnects.
///
/// Not thread-safe: every call, including the port's callbacks and timer tasks, must come from one
/// serialized context (iOS: the main queue). Inputs that arrive while an earlier one is being
/// processed are queued, so re-entrant calls are safe.
public final class LinkDriver {
    private let localRole: SCv1_PeerRole
    /// The companion is the central (LINK.md 5.2): it scans and connects, so the rules for its pending work apply.
    private let isCentral: Bool
    private let port: LinkPort
    private let clock: LinkClock
    private let authenticator: LinkAuthenticator
    private let appVersion: String
    private let capabilities: () -> [SCv1_CapabilityReport]
    private var random: LinkRandom
    /// The gateway keeps waiting for its companion: rediscover after a discovery timeout or exhausted reconnects.
    private let restartDiscoveryWhenIdle: Bool
    /// Session renewal for long sessions; nil (the gateway, tests) means never.
    private let sessionRenewal: SessionRenewalPolicy?
    private weak var listener: LinkDriverListener?

    private let machine = LinkStateMachine()
    public var state: LinkState { machine.state }

    /// The current session's id (first 16 bytes of its handshake hash), or nil without a session. The L2CAP channel
    /// managers bind each channel's prologue to it (LINK.md 5.3). Read on the driver's context, e.g. in `linkReady`.
    public var currentSessionID: [UInt8]? { session?.sessionID }

    /// Central: rejected handshakes in a row (LINK.md 5.1 "Pending work", rejection back-off), 0 without a back-off. For
    /// the app's screen and log, which otherwise show a delayed connect as CONNECTING. Read on the driver's context,
    /// e.g. in `linkStatus`.
    public var rejectedHandshakesInARow: Int { rejectionsInARow }

    /// Central: how many peers the port was asked to pass over since the back-off began (`LinkPort.excludeLastPeer`;
    /// each counted once, however often its window started again), 0 without. Read on the driver's context.
    public var peersExcludedAfterRejections: Int { excludedPeers.count }

    /// Central: handshakes left unanswered since the last authenticated READY (LINK.md 5.1 "Unanswered handshakes"): the
    /// link ended, by the transport's loss or the authenticate timeout, after this side's first handshake record was
    /// handed to the transport and before any record from the peer. Diagnostics only: never a rejection, never a pace,
    /// never persisted; always 0 on the gateway. Read on the driver's context.
    public var unansweredHandshakesSinceReady: Int { unansweredSinceReady }

    /// Central: at least `LinkPolicy.unansweredHintAfterInARow` unanswered handshakes since the last authenticated READY,
    /// the first at least `LinkPolicy.unansweredHintMinSpanMs` ago on this driver's clock. Computed when read (no timer
    /// is armed for it). For the iPhone's not-answered hint only: nothing in the driver depends on it. Read on the
    /// driver's context.
    public var notRecognisedHintDue: Bool { unansweredHintDue() }

    private let outboundDirection: SCv1_Direction
    private let roleNumber: Int

    // Serialized input queue (re-entrancy guard).
    private var inbox: [() -> Void] = []
    private var draining = false

    private var stateTimer: LinkTimer?

    // Current connection.
    private var transport: UnitTransport?
    private var records: RecordLink?
    private var handshake: LinkHandshake?
    /// Set while `LinkHandshake.onRecord` runs; a result reported meanwhile is kept in `syncResult`.
    private var inHandshakeRecord = false
    private var syncResult: HandshakeResult?
    private var session: SecureSession?
    /// The confirmation code of the session being negotiated, reported once at READY.
    private var pendingCode: String?
    private var receiver: EnvelopeReceiver?
    private var sessionStartMs: Int64 = 0
    private var outSequence: UInt64 = 0

    // Negotiation progress for the current session.
    private var agreed: (major: UInt32, minor: UInt32, sendMax: UInt32, receiveMax: UInt32)?
    private var peerCapabilities: [SCv1_CapabilityReport] = []
    private var sentReady = false
    private var peerReady = false

    // Liveness while READY/DEGRADED (LINK.md section 5.1): no silence rule; only probes have deadlines.
    /// The driver's own probe Pings not yet answered, oldest first: message id and the time its Pong is due.
    private var probes: [(id: Data, dueMs: Int64)] = []
    /// Ids of probes whose deadline passed (at most 16): a late Pong is still the driver's, never the app's.
    private var expiredProbes: [Data] = []
    private var probeTimer: LinkTimer?

    // Session lifetime (`SessionRenewalPolicy`).
    private var renewalTimer: LinkTimer?
    private var readyAtMs: Int64 = 0
    private var renewalDeferredLogged = false

    // Pending work (LINK.md 5.1 "Pending work").
    /// CONNECTING: the port reported link up; the connect limit (service discovery and subscribing) runs from then on.
    private var linkIsUp = false
    /// Central: a connect the driver asked for, or a link the port brought up, that no transport adopted yet.
    private var connectOpen = false
    /// Central: the driver asked the port to scan and has not stopped it.
    private var looking = false
    /// Central: re-issues a connect that is still pending after a discovery window (`refreshPendingConnect`).
    private var refreshTimer: LinkTimer?
    /// Central: connections that ended before READY once the peer was found, since the last READY or the last return to
    /// DISCONNECTED or REVOKED. While it is not 0 the back-off is a real pause: a discovery during it connects at once,
    /// but with a start delay until the back-off ends (`LinkPort.openConnection(startDelayMs:)`).
    private var failedAfterFound = 0
    /// Central: when the current back-off ends (clock time); a discovery before then after a failure is paced to it.
    private var backoffEndsMs: Int64 = 0

    // Reconnect pacing.
    private var attempt = 0
    private var attemptTimer: LinkTimer?
    /// What a running attempt waits for: the scan's result, the pending connect, or (after link up) the GATT setup.
    private enum AttemptStage { case looking, connectPending, linkUp }
    /// nil between attempts (the back-off).
    private var attemptStage: AttemptStage?
    private var attemptRunning: Bool { attemptStage != nil }

    // restartDiscoveryWhenIdle after a failed AUTHENTICATE / NEGOTIATE: failures since the last READY (or since the
    // gateway's own UI ended a pause, `resumeDiscoveryNow`), and the pause.
    private var idleFailures = 0
    private var idleTimer: LinkTimer?

    // Rejection back-off (LINK.md 5.1 "Pending work"; EV-B04-BG-2 F7), central only.
    /// Definitive session-setup failures in a row (a rejected handshake, Failed(AUTHENTICATE), or an NV1 rejection,
    /// Failed(NEGOTIATE)) since the last authenticated READY, Stop, revoke or `resetRejectionBackoff`. BLE failures and
    /// timeouts never count: they are transient, and the reconnect back-off paces them.
    private var rejectionsInARow = 0
    /// When the current rejection back-off ends (clock time): no connect of this side starts before then.
    private var rejectionBackoffEndsMs: Int64 = 0
    /// Each peer's share of `rejectionsInARow`, by `LinkPort.lastPeer`: a peer is passed over only from its own
    /// `LinkPolicy.rejectionExcludeAfterInARow`-th failure on (review round 7: with one shared count, a stray's twelve
    /// passed the paired gateway over at the gateway's first failure).
    private var rejectionsOfPeer: [AnyHashable: Int] = [:]
    /// The peers the port was asked to pass over (`LinkPort.excludeLastPeer`) since the back-off began.
    private var excludedPeers: Set<AnyHashable> = []
    /// The current connection's peer has sent a record. A session-setup failure before that is this side's own (its key
    /// read failed: `no keys for RECONNECT`): paced like any rejection, held against no peer (review round 7).
    private var peerSentRecord = false

    // Unanswered handshakes (LINK.md 5.1 "Unanswered handshakes"; ADR-0005 amendment 2026-12-06, decision 3), central only.
    /// When this side's first handshake record on the current connection was handed to the transport; nil before.
    private var firstHandshakeRecordSentAtMs: Int64?
    /// Handshakes left unanswered since the last authenticated READY (`noteUnanswered`); only that READY resets it.
    private var unansweredSinceReady = 0
    /// When the first of `unansweredSinceReady` ended (clock time).
    private var firstUnansweredAtMs: Int64 = 0
    /// The line saying the hint is due was logged since the last reset.
    private var hintDueLogged = false

    /// The key of a port that cannot tell peers apart (`LinkPort.lastPeer` nil).
    private struct AnyPeer: Hashable {}

    public init(localRole: SCv1_PeerRole, port: LinkPort, clock: LinkClock, authenticator: LinkAuthenticator,
                appVersion: String, capabilities: @escaping () -> [SCv1_CapabilityReport] = { [] },
                random: LinkRandom = .system, restartDiscoveryWhenIdle: Bool = false,
                sessionRenewal: SessionRenewalPolicy? = nil,
                listener: LinkDriverListener) {
        switch localRole {
        case .androidGateway:
            outboundDirection = .gatewayToCompanion
            roleNumber = NegotiationOffer.roleAndroidGateway
        case .iosCompanion:
            outboundDirection = .companionToGateway
            roleNumber = NegotiationOffer.roleIOSCompanion
        default:
            preconditionFailure("local role must be gateway or companion")
        }
        self.localRole = localRole
        self.isCentral = localRole == .iosCompanion
        self.port = port
        self.clock = clock
        self.authenticator = authenticator
        self.appVersion = appVersion
        self.capabilities = capabilities
        self.random = random
        self.restartDiscoveryWhenIdle = restartDiscoveryWhenIdle
        self.sessionRenewal = sessionRenewal
        self.listener = listener
    }

    // MARK: Inputs from the app

    public func start() { post { self.feed(.startDiscovery, nil) } }

    /// User disconnect. The Close(USER_DISCONNECT) record is best effort: the connection is dropped right after.
    public func stop() {
        post {
            self.cancelIdleRestart()
            self.clearRejections("stop")
            self.sendCloseIfOpen(.userDisconnect)
            self.feed(.stop, nil)
        }
    }

    /// End the current session from this side, e.g. when the pairing that authenticated it is cancelled, rejected or
    /// revoked (PAIRING.md section 8, CLOSE_SESSION). Close(SHUTDOWN) goes first, best effort, so that the peer drops
    /// the session at once and reconnects; then the session keys are discarded and the connection is dropped, as
    /// after a lost link. Nothing is read from the old connection afterwards, whether or not the radio link really
    /// ends: on the phones the gateway's disconnect request did not drop the iPhone, which kept getting Pongs
    /// (TEST_RESULTS #106).
    /// Debug probe for replay rejection on the phones (GATES.md G1, open item 2; mirrors LinkDriver.kt, called only in
    /// debug builds when a test argument asks for it): sends the last record this side sealed in the current session
    /// once more, as a new LF1 record of the same channel. Its Noise nonce is already used, so the peer must refuse it:
    /// the record fails authentication there, the peer drops the session and the link reconnects with a new
    /// handshake; nothing is delivered twice. Logs `replay probe: …`.
    public func replayLastRecordForTest() {
        post {
            guard let last = self.lastSealed, let r = self.records, self.session != nil else {
                self.diag("replay probe: no record sent in this session yet")
                return
            }
            self.diag("replay probe: the last sealed record (\(last.record.count) B, \(last.channel)) sent again")
            do { try r.send(last.channel, last.record) } catch { self.diag("replay probe: not sent: \(error)") }
        }
    }

    public func closeSession() {
        post {
            guard self.transport != nil else { return }
            self.diag("session closed by this side")
            self.sendCloseIfOpen(.shutdown)
            self.dropConnection()
            self.feed(.linkLost, self.machine.epoch)
        }
    }

    public func revoke() {
        post {
            self.cancelIdleRestart()
            self.clearRejections("revoke")
            self.feed(.revoked, nil)
        }
    }

    /// Central: forget the rejection back-off (LINK.md 5.1 "Pending work"): the app came to the front, or a new pairing
    /// was scanned (`why` is logged). The peers the port passed over are readmitted. A connect already pending with the
    /// back-off's start delay keeps it until it is re-issued: the app calls `refreshPendingConnect()` next. Stop, revoke
    /// and an authenticated READY reset the back-off too. Nothing happens without one.
    public func resetRejectionBackoff(_ why: String) {
        post { self.clearRejections(why) }
    }

    /// Gateway: end the idle pause now (LINK.md 5.1 "Idle restart"), because the gateway's own UI has just opened a
    /// pairing window (`why` is logged). Mirrors LinkDriver.kt, where only that UI calls it (MainActivity's Pair, through
    /// LinkTestController and GatewayLinkSession): never a peer event, a timer or a transport callback, so no peer can
    /// shorten the pause. While the driver is DISCONNECTED with the pause pending, the pause is cancelled, the failure
    /// count starts again (the next failure pauses 500 ms) and discovery starts at once. Otherwise nothing happens, the
    /// count included.
    public func resumeDiscoveryNow(_ why: String) {
        post {
            guard self.machine.state == .disconnected, self.idleTimer != nil else { return }
            let failures = self.idleFailures
            self.cancelIdleRestart()
            self.idleFailures = 0 // a failure after this pauses 500 ms again
            self.diag("idle pause ended (\(why)) after \(failures) failure(s) in a row")
            self.feed(.startDiscovery, nil)
        }
    }

    /// Send an application envelope body once READY (or DEGRADED). `fill` sets the body; the
    /// driver sets every binding field. Returns false when the link is not ready or the record
    /// exceeds the peer's negotiated limit.
    @discardableResult
    public func send(_ channel: LinkFraming.Channel, _ fill: (inout SCv1_Envelope) -> Void) -> Bool {
        guard machine.state == .ready || machine.state == .degraded else { return false }
        return sendEnvelope(channel, fill)
    }

    /// Send a record whose arrival this side must know (an event the peer has to receive, LINK.md 5.1 "Bounded
    /// exchanges"): the envelope, then a probe Ping. The Pong must come within `LinkPolicy.probeReplyMs`; records arrive
    /// in order, so the Pong also means the envelope arrived. A missed Pong feeds QualityDropped (DEGRADED, then
    /// `degraded_grace`, then a reconnect). Returns false, and sends no probe, when the envelope was not sent.
    @discardableResult
    public func sendAcknowledged(_ channel: LinkFraming.Channel, _ fill: (inout SCv1_Envelope) -> Void) -> Bool {
        guard send(channel, fill) else { return false }
        sendProbe() // the acknowledgement: its Pong follows the envelope
        return true
    }

    /// Ask the peer for a sign of life now: one probe Ping whose Pong is due within `LinkPolicy.probeReplyMs`, with the
    /// same consequence as in `sendAcknowledged`. Nothing requires a side to probe; an idle link is never judged.
    public func probe() {
        post {
            if self.machine.state == .ready || self.machine.state == .degraded { self.sendProbe() }
        }
    }

    // MARK: Inputs from the port

    /// Central only: the scan found the service.
    public func peerFound() {
        post {
            if self.machine.state == .discovering {
                self.feed(.peerFound, self.machine.epoch)
            } else if self.machine.state == .reconnecting && self.attemptStage == .looking {
                self.attemptFoundPeer()
            } else if self.machine.state == .reconnecting && self.isCentral && !self.attemptRunning {
                self.peerFoundInBackoff()
            } else {
                self.diag("peer found in \(self.machine.state.rawValue): ignored")
            }
        }
    }

    /// The connection to the peer is established (central: CoreBluetooth `didConnect`), before service discovery and
    /// subscribing. Until then a connect is a wait for the peer with no deadline; from then on the GATT setup limit
    /// (`LinkPolicy.gattSetupTimeoutMs`) bounds service discovery and subscribing (LINK.md 5.1 "Pending work"). The
    /// peripheral reports it at the central's connection, before the central subscribes (`peripheralLinkUp`).
    public func linkUp() {
        post {
            guard self.isCentral else { // the peripheral: the central's connection, without the central's pending work
                return self.peripheralLinkUp()
            }
            switch self.machine.state {
            case .discovering:
                // A connect the port started by itself (a restored pending connect it took over).
                self.feed(.peerFound, self.machine.epoch)
                if self.machine.state == .connecting { self.noteLinkUp() }
            case .connecting:
                self.noteLinkUp()
            case .reconnecting where self.attemptRunning:
                self.attemptLinkUp()
            case .reconnecting:
                // The link is already up: it is used, not dropped, whether or not the back-off is a pause.
                self.startAttemptNow("link up")
                self.attemptLinkUp()
            default:
                self.diag("link up in \(self.machine.state.rawValue): ignored")
            }
        }
    }

    /// Central only: the port has just issued a connect the driver asked for (`openConnection`) to its Bluetooth stack,
    /// with `startDelayMs` as given to the stack (0: at once). The companion's transport reports it at every connect it
    /// issues once asked: to the gateway it holds when the driver asks, else at its scan's first report of one (a
    /// refreshed connect), and again when a newer advertisement replaces the pending connect (keeping the rest of a
    /// start delay). The refresh window (`armRefresh`) then counts from this connect, not from the driver's ask, so a
    /// connect is never re-issued before it has been pending one discovery window (round 4 of the review: a scan report
    /// that came 29.5 s after a refresh, or that woke the app with the refresh timer overdue, started a connect that the
    /// refresh cancelled 0.5 s later, or one turn later). Nothing happens unless a connect is pending.
    public func connectStarted(startDelayMs: Int64 = 0) {
        post { if self.connectIsPending { self.armRefresh(startDelayMs: max(0, startDelayMs)) } }
    }

    /// Central: re-issue a pending connect now, e.g. when the app comes to the front (EV-B04-BG-1 B9: a connect pending
    /// for at least about 20 s, most likely about 38 s, in the background was replaced when the app was opened, and
    /// the new one completed 0.26 s later).
    /// Not a failure and not an attempt; nothing happens unless a connect is pending (LINK.md 5.1 "Pending work").
    public func refreshPendingConnect() {
        post { if self.connectIsPending { self.refresh("asked by the app") } }
    }

    /// A connection is open and units can flow both ways over `t`: the central calls this after
    /// service discovery and enabling notifications; the peripheral when the central has enabled
    /// notifications (a notification sent earlier would be lost).
    public func connected(_ t: UnitTransport) {
        post {
            if self.machine.state == .discovering {
                // Peripheral: the central found us and connected in one step.
                self.feed(.peerFound, self.machine.epoch)
                self.adopt(t)
                self.feed(.connected, self.machine.epoch)
            } else if self.machine.state == .connecting && self.transport == nil {
                self.adopt(t)
                self.feed(.connected, self.machine.epoch)
            } else if self.machine.state == .reconnecting && self.attemptRunning {
                self.cancelAttempt()
                self.adopt(t)
                self.feed(.reconnectSucceeded, self.machine.epoch)
            } else {
                self.diag("connection in \(self.machine.state.rawValue): closed")
                t.close()
            }
        }
    }

    /// The connection attempt failed before it opened. Central: the connect failed, or its link went before service
    /// discovery and subscribing finished. Peripheral: a central that connected (link up) went before it subscribed.
    public func connectFailed() {
        post {
            guard self.isCentral else { // the peripheral: only an attempt's link up can fail; elsewhere nothing changes
                if self.machine.state == .reconnecting && self.attemptStage == .linkUp {
                    self.endAttempt("the central disconnected before subscribing")
                }
                return
            }
            self.connectOpen = false // whatever the port held for this connect is gone
            if self.isCentral { self.looking = false } // and the central's port may end its scan with it
            if self.machine.state == .connecting {
                self.feed(.failed(.connect), self.machine.epoch)
            } else if self.machine.state == .reconnecting && self.attemptRunning {
                self.endAttempt("connect failed")
            } else if self.isCentral && (self.machine.state == .discovering || self.machine.state == .reconnecting) {
                // Never wait with nothing pending (LINK.md 5.1 "Pending work").
                self.diag("connect failure in \(self.machine.state.rawValue): looking again")
                self.startLooking()
            } else {
                self.diag("connect failure in \(self.machine.state.rawValue): ignored")
            }
        }
    }

    /// The connection carried by `t` is gone. Callbacks for an older connection are ignored. On the central, a loss in
    /// AUTHENTICATING after this side's first handshake record and before any record from the peer is an unanswered
    /// handshake (`noteUnanswered`); it stays a transient lost link.
    public func linkLost(_ t: UnitTransport) {
        post {
            guard t === self.transport else {
                self.diag("loss of a superseded connection: ignored")
                return
            }
            self.noteUnanswered("lost link")
            self.dropConnection()
            self.feed(.linkLost, self.machine.epoch)
        }
    }

    // MARK: Machinery

    private func post(_ input: @escaping () -> Void) {
        inbox.append(input)
        if draining { return }
        draining = true
        defer { draining = false }
        while !inbox.isEmpty { inbox.removeFirst()() }
    }

    private func feed(_ event: LinkEvent, _ epoch: Int64?) {
        let from = machine.state
        let out = machine.accept(event, eventEpoch: epoch)
        guard out.accepted else {
            diag("\(event) in \(from.rawValue) rejected: \(out.rejection?.rawValue ?? "?")")
            return
        }
        diag("\(from.rawValue) -> \(out.to.rawValue) on \(event)")
        stateTimer?.cancel()
        stateTimer = nil
        cancelRefresh()
        linkIsUp = false
        if isCentral && out.to == .reconnecting && from != .ready && from != .degraded {
            failedAfterFound += 1 // CONNECTING and later: the peer was found, and the connection failed before READY
        }
        for action in out.actions { perform(action) }
        if isCentral && out.to == .disconnected && Self.isSetupRejection(event) {
            noteSetupRejected() // before the listener: the app restarts discovery from its DISCONNECTED status
        }
        armStateTimer()
        listener?.linkStatus(out.to, indication: out.indication)
        afterSettled(event)
    }

    private func armStateTimer() {
        let ms: Int
        switch machine.state {
        case .discovering: ms = LinkPolicy.discoveryTimeoutMs
        case .connecting:
            // No deadline before the link is up: a pending connect is a wait for the peer, not a failure (B9); the
            // central re-issues one that stays pending. The peripheral enters CONNECTING only with the subscription
            // (connected while DISCOVERING), so its limit is armed on entry; its link up, at the central's connection,
            // acts only in RECONNECTING (peripheralLinkUp).
            if isCentral && !linkIsUp { return armRefresh() }
            ms = LinkPolicy.gattSetupTimeoutMs
        case .authenticating: ms = LinkPolicy.authenticateTimeoutMs
        case .negotiating: ms = LinkPolicy.negotiateTimeoutMs
        case .degraded: ms = LinkPolicy.degradedGraceMs
        default: return
        }
        armStateTimer(forMs: Int64(ms))
    }

    /// DISCOVERING and DEGRADED wait for the peer, not for an exchange of ours: a timer of theirs that runs more than
    /// `LinkPolicy.checkIntervalMs` late (this process was suspended or frozen meanwhile, TEST_RESULTS #87) does not end
    /// the wait, since the peer's records or the scan's result may be queued behind it; the wait is armed again. The
    /// handshake phases keep their bounded timeouts unchanged, and so does CONNECTING, whose timer is armed only at link
    /// up and bounds service discovery and subscribing, an exchange with the peer.
    private func armStateTimer(forMs ms: Int64) {
        let epoch = machine.epoch
        let armedIn = machine.state
        let dueMs = clock.nowMs() + ms
        stateTimer = clock.schedule(afterMs: ms) { [weak self] in
            self?.post {
                guard let self, self.machine.state == armedIn, epoch == self.machine.epoch else { return }
                let late = self.clock.nowMs() - dueMs
                let waitPaused = (armedIn == .discovering || armedIn == .degraded) && late > Int64(LinkPolicy.checkIntervalMs)
                if waitPaused {
                    let again = armedIn == .degraded ? Int64(LinkPolicy.probeReplyMs) : ms
                    self.diag("\(armedIn.rawValue) timer ran \(late) ms late: this side was paused, waiting another \(again) ms")
                    if armedIn == .degraded { self.sendProbe() }
                    self.armStateTimer(forMs: again)
                } else {
                    if armedIn == .connecting || armedIn == .authenticating || armedIn == .negotiating {
                        self.noteLate("\(armedIn.rawValue) limit", late) // a bounded exchange: CONNECTING's timer is armed only at link up
                    }
                    if armedIn == .authenticating { self.noteUnanswered("authenticate timeout") }
                    self.feed(.timeout, epoch)
                }
            }
        }
    }

    /// A bounded timer that fires at least this late says so, once (`noteLate`; a log line only, not policy).
    private static let lateNoteMs: Int64 = 1_000

    /// How late a bounded exchange timer (CONNECTING after link up, AUTHENTICATING, NEGOTIATING, an attempt's GATT setup
    /// limit) or the back-off timer fired: one line per firing, from `lateNoteMs` on (EV-B04-BG-3 F12, LINK.md 5.1
    /// "Logs"). Only a note: what the timer does is unchanged; the waits' pause rule ("timer ran N ms late: this side was
    /// paused") is another line, also unchanged.
    private func noteLate(_ what: String, _ late: Int64) {
        if late >= Self.lateNoteMs { diag("\(what) fired \(late) ms late") }
    }

    /// Idle-restart policy, applied after the transition settled. A failed AUTHENTICATE / NEGOTIATE is definitive for
    /// that connection, whose state is gone, not for the gateway: it waits for a new connection with fresh state after
    /// a pause (the reconnect backoff without jitter) that doubles with each failure in a row and is reset at READY.
    private func afterSettled(_ event: LinkEvent) {
        guard restartDiscoveryWhenIdle, machine.state == .disconnected else { return }
        if event == .timeout || event == .reconnectExhausted {
            post { if self.machine.state == .disconnected { self.feed(.startDiscovery, nil) } }
        } else if case .failed = event {
            idleFailures += 1
            let delay = ReconnectBackoff.delayMs(attempt: min(idleFailures, 31), unitRandom: 0.5)
            diag("waiting for a new connection in \(delay) ms (failure \(idleFailures) in a row)")
            cancelIdleRestart()
            idleTimer = clock.schedule(afterMs: delay) { [weak self] in
                self?.post {
                    guard let self else { return }
                    self.idleTimer = nil
                    if self.machine.state == .disconnected { self.feed(.startDiscovery, nil) }
                }
            }
        }
    }

    private func cancelIdleRestart() {
        idleTimer?.cancel()
        idleTimer = nil
    }

    /// Central: a definitive session-setup failure (LINK.md 5.1 "Pending work", rejection back-off). The app restarts
    /// discovery at once (the stored pairing's session never gives up), so without a pace a gateway that rejects every
    /// handshake is retried about every 2 s (EV-B04-BG-2 B12: 45 times in 78 s against an LT1 echo test). Until the
    /// back-off ends the next connect gets a start delay (`openConnection`), timed by the Bluetooth stack, never by a timer
    /// of this process: the scan and then the pending connect are what is pending. The count paces every connect, but a
    /// peer is held responsible only for its own failures (`LinkPort.lastPeer`), and only for failures after it sent
    /// something: a failure of this side before that (no keys) blames no peer. From a peer's own
    /// `LinkPolicy.rejectionExcludeAfterInARow`-th failure in a row on, the port also passes that peer over for one
    /// back-off cap (`LinkPort.excludeLastPeer`) while its scan goes on for any other: the bound that does not depend on
    /// the stack honouring the start delay, as long as the peer keeps its identifier. The window ends by itself, since
    /// the identifier is not authenticated (review round 7: a peer advertising from the gateway's address got the
    /// gateway passed over until the owner acted); a reset ends it sooner (review round 6: the whole-central hold that
    /// this replaces outlasted any peer that caused it, with nothing pending).
    private func noteSetupRejected() {
        rejectionsInARow += 1
        let delay = RejectionBackoff.delayMs(rejections: rejectionsInARow)
        rejectionBackoffEndsMs = clock.nowMs() + delay
        guard peerSentRecord else {
            return diag("handshake rejected \(rejectionsInARow) times in a row: next attempt in \(delay) ms (this side failed before the peer sent anything: no peer is held responsible)")
        }
        let peer = port.lastPeer ?? AnyHashable(AnyPeer())
        let ofPeer = (rejectionsOfPeer[peer] ?? 0) + 1
        rejectionsOfPeer[peer] = ofPeer
        guard ofPeer >= LinkPolicy.rejectionExcludeAfterInARow else {
            return diag("handshake rejected \(rejectionsInARow) times in a row: next attempt in \(delay) ms")
        }
        excludedPeers.insert(peer)
        let window = Int64(LinkPolicy.rejectionBackoffMaxMs)
        port.excludeLastPeer(forMs: window)
        diag("handshake rejected \(rejectionsInARow) times in a row, \(ofPeer) by that peer: it is passed over for \(window) ms; the scan goes on, next attempt in \(delay) ms")
    }

    /// A definitive session-setup failure: the handshake rejected (Failed(AUTHENTICATE)) or NV1 rejected (Failed(NEGOTIATE)).
    /// Timeouts and lost links are transient (RECONNECTING) and never count.
    private static func isSetupRejection(_ event: LinkEvent) -> Bool {
        guard case .failed(let phase) = event else { return false }
        return phase == .authenticate || phase == .negotiate
    }

    /// Central: what is left of the rejection back-off (0: none runs).
    private func rejectionRestMs() -> Int64 {
        guard isCentral, rejectionsInARow > 0 else { return 0 }
        return max(0, rejectionBackoffEndsMs - clock.nowMs())
    }

    private func clearRejections(_ why: String) {
        guard rejectionsInARow > 0 else { return }
        diag("rejection back-off reset (\(why)) after \(rejectionsInARow) rejected handshake(s) in a row")
        if !excludedPeers.isEmpty { port.readmitExcludedPeers() }
        rejectionsInARow = 0
        rejectionBackoffEndsMs = 0
        rejectionsOfPeer = [:]
        excludedPeers = []
    }

    /// Central: the link ended (`cause`: the transport's loss, or the authenticate timeout) while AUTHENTICATING, after
    /// this side's first handshake record was handed to the transport and before any record from the peer (LINK.md 5.1
    /// "Unanswered handshakes"). A refused RECONNECT ends that way (the gateway sends nothing before a session and drops
    /// the central), and so do a gateway out of reach, a device posing as the gateway and a jammed link: nothing tells
    /// them apart, so this is diagnostics only. It is counted and logged, never a rejection (`noteSetupRejected`), never a
    /// peer passed over, never a pace or a timeout; the lost link or timeout stays transient. Called only from `linkLost`
    /// and the AUTHENTICATING timer: an LF1 error from the peer (it sent bytes) and a local close never count.
    private func noteUnanswered(_ cause: String) {
        guard isCentral, machine.state == .authenticating, !peerSentRecord else { return }
        guard let sentAt = firstHandshakeRecordSentAtMs else { return }
        let now = clock.nowMs()
        unansweredSinceReady += 1
        if unansweredSinceReady == 1 { firstUnansweredAtMs = now }
        diag("handshake unanswered: the link ended (\(cause)) \(now - sentAt) ms after this side's first handshake record, before any record from the peer: \(unansweredSinceReady) since the last authenticated READY (transient; nothing changed)")
        guard !hintDueLogged, unansweredHintDue() else { return }
        hintDueLogged = true
        diag("handshake unanswered \(unansweredSinceReady) times over \((now - firstUnansweredAtMs) / 1000) s since the last authenticated READY: the gateway may no longer know this iPhone, or the link is disturbed; nothing changed, the search goes on")
    }

    /// `notRecognisedHintDue`: on this driver's clock, now.
    private func unansweredHintDue() -> Bool {
        unansweredSinceReady >= LinkPolicy.unansweredHintAfterInARow
            && clock.nowMs() - firstUnansweredAtMs >= Int64(LinkPolicy.unansweredHintMinSpanMs)
    }

    /// Only an authenticated READY resets the unanswered count (`enterReady`); a new driver starts at zero.
    private func clearUnanswered(_ why: String) {
        guard unansweredSinceReady > 0 else { return }
        diag("unanswered handshakes reset (\(why)) after \(unansweredSinceReady)")
        unansweredSinceReady = 0
        firstUnansweredAtMs = 0
        hintDueLogged = false
    }

    /// CONNECTING: the link is up; the GATT setup limit (`gatt_setup`) now bounds service discovery and subscribing.
    private func noteLinkUp() {
        guard !linkIsUp else { return diag("link up again in CONNECTING: ignored") }
        linkIsUp = true
        cancelRefresh()
        diag("link up: service discovery and subscribing within \(LinkPolicy.gattSetupTimeoutMs) ms")
        stateTimer?.cancel()
        armStateTimer() // from link up: the GATT setup limit
    }

    private func startLooking() {
        port.startDiscovery()
        looking = true
    }

    private func stopLooking() {
        port.stopDiscovery()
        looking = false
    }

    /// `startDelayMs` > 0: the port's Bluetooth stack starts the connect that much later (`LinkPort.openConnection`). The
    /// connects the driver asks for all pass here: none is asked to start before the rejection back-off ends
    /// (`noteSetupRejected`).
    private func openConnection(startDelayMs: Int64 = 0) {
        let rest = rejectionRestMs()
        let delay = max(startDelayMs, rest)
        if rest > startDelayMs { diag("rejection back-off: the connect starts in \(rest) ms") }
        if delay > 0 { port.openConnection(startDelayMs: delay) } else { port.openConnection() }
        if isCentral { connectOpen = true }
    }

    /// Central: whether a connect is pending (CONNECTING before link up, or an attempt that found the peer).
    private var connectIsPending: Bool {
        guard isCentral else { return false }
        switch machine.state {
        case .connecting: return !linkIsUp
        case .reconnecting: return attemptStage == .connectPending
        default: return false
        }
    }

    /// Central: a connect still pending one discovery window (`LinkPolicy.discoveryTimeoutMs`) after it started is
    /// re-issued (`refresh`). Not a deadline: the wait for the peer goes on, and a late timer only re-issues it later. A
    /// connect can stay pending with no callback at all (B9: at least about 20 s, most likely about 38 s, while the
    /// gateway advertised; or lost in a Bluetooth reset), so the central never relies on one pending connect forever.
    /// Armed when the driver asks for the connect and again when the port reports that it issued it
    /// (`connectStarted`): a port that connects only at its scan's report gets the whole window from then. When the
    /// timer runs the refresh waits one turn of the driver's context (`refreshAfterATurn`).
    private func armRefresh(startDelayMs: Int64 = 0) {
        refreshTimer?.cancel()
        let ms = Int64(LinkPolicy.discoveryTimeoutMs) + max(startDelayMs, rejectionRestMs()) // from the connect's start
        let dueMs = clock.nowMs() + ms
        refreshTimer = clock.schedule(afterMs: ms) { [weak self] in
            self?.post {
                guard let self, self.connectIsPending else { return }
                self.refreshAfterATurn(late: self.clock.nowMs() - dueMs)
            }
        }
    }

    /// One turn later (`schedule(afterMs: 0)`: behind what is already queued on the driver's context), and only once: a
    /// grace, not a new wait (the app may run only briefly once woken, B9's condition (iii)). The Bluetooth event that
    /// woke the process may be queued behind the timer: a link up leaves nothing to refresh, and a connect the port
    /// issues meanwhile (`connectStarted`) arms a new window, which cancels this one. Every timer-driven refresh waits
    /// this turn, not only a late one: the driver's clock (iOS: uptime) stops while the phone sleeps, so how late the
    /// timer ran says little about how long the process was suspended. A timer more than `LinkPolicy.checkIntervalMs`
    /// late is logged.
    private func refreshAfterATurn(late: Int64) {
        if late > Int64(LinkPolicy.checkIntervalMs) {
            diag("refresh timer ran \(late) ms late: this side was paused, a link up queued behind it goes first")
        }
        refreshTimer = clock.schedule(afterMs: 0) { [weak self] in
            self?.post {
                if let self, self.connectIsPending { self.refresh("no link up within \(LinkPolicy.discoveryTimeoutMs) ms") }
            }
        }
    }

    private func cancelRefresh() {
        refreshTimer?.cancel()
        refreshTimer = nil
    }

    /// Central: the pending connect is cancelled with its scan, then the scan and the connect start again (the port
    /// connects to the peer its new scan reports). The state, the attempt and its count stay as they are.
    private func refresh(_ why: String) {
        diag("pending connect refreshed (\(why)): scanning and connecting again, not a failure")
        port.closeConnection()
        connectOpen = false
        looking = false
        startLooking()
        openConnection()
        armRefresh()
    }

    /// Central: never wait with nothing pending (LINK.md 5.1 "Pending work"). A connect or link the driver did not adopt
    /// failed or stalled: it is dropped. Then the service scan runs, so that a discovery can wake this process.
    private func lookAgain() {
        if connectOpen {
            port.closeConnection()
            connectOpen = false
            looking = false // the port may end its scan with the connect (the companion's transport does)
        }
        if !looking { startLooking() }
    }

    private func perform(_ action: LinkAction) {
        switch action {
        case .startScan: startLooking()
        case .stopScan: stopLooking()
        case .openConnection: openConnection()
        case .beginHandshake: beginHandshake()
        case .beginNegotiation: beginNegotiation()
        case .enterReady: enterReady()
        case .scheduleReconnect: scheduleReconnect()
        case .cleanup: cleanup()
        case .eraseTrust: port.eraseTrust()
        }
    }

    private func adopt(_ t: UnitTransport) {
        transport = t
        peerSentRecord = false
        firstHandshakeRecordSentAtMs = nil
        connectOpen = false
        let r = RecordLink(transport: t)
        r.onRecord = { [weak self, weak t] channel, bytes in
            guard let self, let t else { return }
            self.post { self.onRecord(t, channel, bytes) }
        }
        r.onError = { [weak self, weak t] code in
            guard let self, let t else { return }
            self.post { self.onFramingError(t, code) }
        }
        records = r
    }

    private func beginHandshake() {
        guard let r = records else { return }
        let epoch = machine.epoch
        resetSessionState()
        firstHandshakeRecordSentAtMs = nil
        handshake = authenticator.start(
            localRole: localRole,
            send: { [weak self] channel, bytes in
                do {
                    try r.send(channel, bytes)
                    // Only once the record was handed to the transport: a send that throws marks nothing.
                    if let self, self.firstHandshakeRecordSentAtMs == nil { self.firstHandshakeRecordSentAtMs = self.clock.nowMs() }
                } catch { self?.diag("handshake record not sent: \(error)") }
            },
            done: { [weak self] result in
                guard let self else { return }
                if self.inHandshakeRecord {
                    self.syncResult = result
                } else {
                    self.post { self.onHandshakeDone(epoch, result) }
                }
            })
    }

    private func onHandshakeDone(_ epoch: Int64, _ result: HandshakeResult) {
        guard machine.state == .authenticating, epoch == machine.epoch else {
            diag("handshake result for a superseded attempt: ignored")
            return
        }
        handshake = nil
        switch result {
        case .success(let s):
            session = s
            pendingCode = s.confirmationCode
            if !s.authenticated { diag("session is UNAUTHENTICATED (development build)") }
            feed(.authenticated, epoch)
        case .failure(let reason):
            diag("handshake failed: \(reason)")
            feed(.failed(.authenticate), epoch)
        }
    }

    private func beginNegotiation() {
        guard let s = session else { return }
        do {
            receiver = try EnvelopeReceiver(localRole: localRole, sessionID: s.sessionID)
        } catch {
            diag("EV1 receiver not created: \(error)")
            return
        }
        sessionStartMs = clock.nowMs()
        outSequence = 0
        let offer = NegotiationOffer.currentBuild(role: roleNumber)
        let role = localRole
        let version = appVersion
        sendEnvelope(.control) {
            var h = SCv1_Hello()
            h.role = role
            h.minProtocolMajor = offer.minProtocolMajor
            h.maxProtocolMajor = offer.maxProtocolMajor
            h.maxProtocolMinor = offer.maxProtocolMinor
            h.appVersion = version
            h.maxRecordBytes = offer.maxRecordBytes
            $0.hello = h
        }
    }

    private func enterReady() {
        attempt = 0
        idleFailures = 0
        failedAfterFound = 0
        if session?.authenticated == true { clearRejections("authenticated READY") }
        if session?.authenticated == true { clearUnanswered("authenticated READY") }
        guard let a = agreed else { return }
        readyAtMs = clock.nowMs()
        renewalDeferredLogged = false
        if let policy = sessionRenewal { armRenewal(afterMs: policy.maxSessionAgeMs) }
        if let code = pendingCode {
            // Logged here, not at the handshake's end: the initiator finishes XKpsk3 before the responder has
            // accepted message 3, so its code means nothing until the peer's first record opened (device run P5).
            pendingCode = nil
            diag("pairing confirmation code \(code)")
            listener?.linkPairingCode(code)
        }
        listener?.linkReady(
            .agreed(major: a.major, minor: a.minor, sendMaxRecordBytes: a.sendMax, receiveMaxRecordBytes: a.receiveMax),
            peerCapabilities: peerCapabilities, authenticated: session?.authenticated == true)
    }

    /// Send one probe Ping and arm its deadline (LINK.md 5.1). Its Pong is consumed here, not given to the app. Used by
    /// `probe()`, `sendAcknowledged` and on entering DEGRADED (a last chance to recover within the grace).
    private func sendProbe() {
        let id = Data(random.bytes(ProtocolLimits.messageIdBytes))
        let nonce = Data(random.bytes(8))
        let sent = sendEnvelope(.control) {
            $0.messageID = id
            var p = SCv1_Ping()
            p.nonce = nonce
            $0.ping = p
        }
        guard sent else { return }
        probes.append((id, clock.nowMs() + Int64(LinkPolicy.probeReplyMs)))
        if probeTimer == nil { armProbeTimer() }
    }

    private func armProbeTimer() {
        probeTimer?.cancel()
        probeTimer = nil
        guard let head = probes.first else { return }
        let epoch = machine.epoch
        let dueMs = head.dueMs
        probeTimer = clock.schedule(afterMs: max(0, dueMs - clock.nowMs())) { [weak self] in
            self?.post { [weak self] in self?.probeDeadline(epoch, dueMs) }
        }
    }

    /// The oldest probe's deadline. A deadline that runs more than `LinkPolicy.checkIntervalMs` late means this process
    /// was suspended: the Pong may be queued behind this check, so every outstanding probe gets a new full window instead
    /// of counting the pause as a failure. A probe missed while READY feeds QualityDropped; while DEGRADED the grace
    /// timer already decides.
    private func probeDeadline(_ epoch: Int64, _ dueMs: Int64) {
        probeTimer = nil
        guard epoch == machine.epoch, machine.state == .ready || machine.state == .degraded else { return }
        let now = clock.nowMs()
        let late = now - dueMs
        let probePaused = late > Int64(LinkPolicy.checkIntervalMs)
        if probePaused {
            diag("probe deadline ran \(late) ms late: this side was paused, the Pong is awaited another \(LinkPolicy.probeReplyMs) ms")
            probes = probes.map { ($0.id, now + Int64(LinkPolicy.probeReplyMs)) }
            armProbeTimer()
            return
        }
        guard let head = probes.first, head.dueMs <= now else { return armProbeTimer() }
        expiredProbes.append(contentsOf: probes.map(\.id))
        if expiredProbes.count > 16 { expiredProbes.removeFirst(expiredProbes.count - 16) }
        probes.removeAll()
        if machine.state == .ready {
            diag("no Pong within \(LinkPolicy.probeReplyMs) ms: link quality dropped")
            feed(.qualityDropped, epoch)
            if machine.state == .degraded { sendProbe() }
        }
    }

    /// A Pong of the current session: true when it answered one of the driver's probes (consumed).
    private func probeAnswered(_ correlationID: Data) -> Bool {
        guard let i = probes.firstIndex(where: { $0.id == correlationID }) else { return consumeExpiredProbe(correlationID) }
        // Records arrive in order: the Pong of a later probe also answers every earlier one.
        probes.removeFirst(i + 1)
        armProbeTimer()
        return true
    }

    private func consumeExpiredProbe(_ id: Data) -> Bool {
        guard let j = expiredProbes.firstIndex(of: id) else { return false }
        expiredProbes.remove(at: j)
        return true
    }

    private func cancelProbes() {
        probeTimer?.cancel()
        probeTimer = nil
        probes.removeAll()
        expiredProbes.removeAll()
    }

    /// `SessionRenewalPolicy`: a check when the session reaches its maximum age, then every check interval while due.
    private func armRenewal(afterMs delayMs: Int64) {
        renewalTimer?.cancel()
        let epoch = machine.epoch
        renewalTimer = clock.schedule(afterMs: max(0, delayMs)) { [weak self] in
            self?.post { [weak self] in
                guard let self else { return }
                self.renewalTimer = nil
                guard epoch == self.machine.epoch, self.machine.state == .ready || self.machine.state == .degraded else { return }
                if self.machine.state == .ready && self.renewIfDue(self.clock.nowMs()) { return }
                if epoch == self.machine.epoch && (self.machine.state == .ready || self.machine.state == .degraded) {
                    self.armRenewal(afterMs: Int64(LinkPolicy.checkIntervalMs))
                }
            }
        }
    }

    /// `SessionRenewalPolicy`: true when this check closed the session for renewal.
    private func renewIfDue(_ now: Int64) -> Bool {
        guard let policy = sessionRenewal else { return false }
        // Due by construction: the renewal timer is armed for maxSessionAgeMs at READY (mutation smoke S30).
        let age = now - readyAtMs
        guard policy.renewNow() else {
            if !renewalDeferredLogged { diag("session renewal due (age \(age) ms) but deferred: the link is in use") }
            renewalDeferredLogged = true
            return false
        }
        diag("session renewal: age \(age) ms, nothing in use: closing to reconnect with fresh session keys")
        sendCloseIfOpen(.shutdown)
        dropConnection()
        feed(.linkLost, machine.epoch)
        return true
    }

    /// A record of the current session arrived (READY or DEGRADED).
    private func noteReceived() {
        if machine.state == .degraded {
            diag("record received: link quality recovered")
            feed(.qualityRecovered, machine.epoch)
        }
    }

    private func scheduleReconnect() {
        dropConnection()
        attempt += 1
        if attempt > LinkPolicy.reconnectMaxAttempts {
            let epoch = machine.epoch
            post { if self.machine.state == .reconnecting { self.feed(.reconnectExhausted, epoch) } }
            return
        }
        let delay = ReconnectBackoff.delayMs(attempt: attempt, unitRandom: random.unit())
        diag("reconnect attempt \(attempt)/\(LinkPolicy.reconnectMaxAttempts) in \(delay) ms")
        // The central scans through the back-off (LINK.md 5.1 "Pending work"): with nothing pending, a suspended
        // process could not be woken, and its back-off timer could not fire.
        if isCentral { lookAgain() }
        backoffEndsMs = clock.nowMs() + delay
        let dueMs = backoffEndsMs
        attemptTimer = clock.schedule(afterMs: delay) { [weak self] in
            self?.post { [weak self] in
                guard let self else { return }
                self.beginAttempt(lateMs: self.clock.nowMs() - dueMs)
            }
        }
    }

    private func beginAttempt(lateMs: Int64) {
        guard machine.state == .reconnecting, !attemptRunning else { return }
        noteLate("reconnect attempt \(attempt): back-off timer", lateMs)
        attemptStage = .looking
        // The central's scan already runs since the back-off began; the peripheral advertises now.
        if !(isCentral && looking) { startLooking() }
        armAttemptTimeout()
    }

    /// Central, a discovery during the back-off (LINK.md 5.1 "Pending work"). It starts the next attempt at once, and
    /// its connect is issued at once: the back-off timer may never fire while iOS keeps this process suspended or the
    /// phone sleeps, and the scan has reported the peer now, maybe for the last time (a background scan reports a
    /// peripheral once), so only a pending connect can still wake this process for it. After a connection that failed
    /// once the peer was found the back-off is still a real pause, or a peer that keeps failing would be retried
    /// without one: the connect is issued with a start delay until the back-off ends, timed by the port's Bluetooth
    /// stack, not by a timer of this process (`LinkPort.openConnection(startDelayMs:)`). Never a discovery held without
    /// a connect.
    private func peerFoundInBackoff() {
        if failedAfterFound == 0 {
            startAttemptNow("peer found")
            return attemptFoundPeer()
        }
        let rest = max(0, backoffEndsMs - clock.nowMs())
        attemptTimer?.cancel()
        attemptTimer = nil
        attemptStage = .looking
        diag("reconnect attempt \(attempt): peer found during the back-off after \(failedAfterFound) failed connection(s): connecting, the connect starts when the back-off ends, in \(rest) ms")
        attemptFoundPeer(startDelayMs: rest)
    }

    /// A discovery or a link up during the back-off (central), or a central's connection (peripheral, EV-B04-BG-3 F12),
    /// starts the next attempt now, not when the timer fires.
    private func startAttemptNow(_ what: String) {
        attemptTimer?.cancel()
        attemptTimer = nil
        diag("reconnect attempt \(attempt): \(what) during the back-off, the attempt starts now")
        attemptStage = .looking
    }

    /// The attempt's scan found the peer: connect (`startDelayMs` > 0: paced, `peerFoundInBackoff`). No deadline before
    /// the link is up (the attempt's scan window, if one is armed, ends nothing now: `armAttemptTimeout`); the port keeps
    /// its scan next to the pending connect, and a connect that stays pending one discovery window after it started is
    /// re-issued (`armRefresh`).
    private func attemptFoundPeer(startDelayMs: Int64 = 0) {
        attemptStage = .connectPending
        stopLooking()
        openConnection(startDelayMs: startDelayMs)
        if isCentral { armRefresh(startDelayMs: startDelayMs) }
    }

    /// The attempt's link is up: service discovery and subscribing get the GATT setup limit (`gatt_setup`), bounded like
    /// the handshake (a late limit is not extended: it bounds an exchange with the peer, not a wait for it).
    private func attemptLinkUp() {
        guard attemptStage != .linkUp else {
            return diag(isCentral ? "link up again in RECONNECTING: ignored" : "central connected again in RECONNECTING: ignored")
        }
        attemptTimer?.cancel()
        cancelRefresh()
        attemptStage = .linkUp
        connectOpen = true
        diag(isCentral
            ? "link up: service discovery and subscribing within \(LinkPolicy.gattSetupTimeoutMs) ms"
            : "central connected: it must subscribe within \(LinkPolicy.gattSetupTimeoutMs) ms")
        let dueMs = clock.nowMs() + Int64(LinkPolicy.gattSetupTimeoutMs)
        attemptTimer = clock.schedule(afterMs: Int64(LinkPolicy.gattSetupTimeoutMs)) { [weak self] in
            self?.post {
                guard let self, self.machine.state == .reconnecting, self.attemptStage == .linkUp else { return }
                self.noteLate("reconnect attempt \(self.attempt): GATT setup limit", self.clock.nowMs() - dueMs)
                if self.isCentral {
                    self.endAttempt("service discovery and subscribing timed out")
                } else {
                    self.endAttempt("the central did not subscribe in time")
                }
            }
        }
    }

    /// The peripheral (gateway): a central connected, before it subscribes (EV-B04-BG-3 F12, LINK.md 5.1 "Gateway link
    /// up"). While DISCOVERING, and in any state but RECONNECTING, nothing changes: `peerFound` comes with `connected`
    /// at the subscription, as before. In RECONNECTING it is the attempt's link up: the attempt's limit counts from the
    /// central's connection (`gatt_setup`), not from the attempt's start, and a central that connects during the back-off
    /// starts the attempt at once instead of being closed at its subscription (B9 #1 of EV-B04-BG-3: the gateway cut two
    /// connections by its attempt window, 3.5 s and 2.0 s after the iPhone connected, and closed one in its back-off).
    private func peripheralLinkUp() {
        guard machine.state == .reconnecting else { return }
        if !attemptRunning { startAttemptNow("central connected") }
        attemptLinkUp() // the attempt's limit counts from the central's connection
    }

    /// While an attempt only scans it lasts at most `connect`. A timeout that runs more than `LinkPolicy.checkIntervalMs`
    /// late (this process was suspended while the scan went on) is not a failed attempt: the attempt gets another
    /// window, so suspended time never uses up the reconnect attempts (ADR-0009 decision 5). Once the peer is found the
    /// pending connect has no deadline, until link up: the window then ends nothing (the stage guard below).
    private func armAttemptTimeout() {
        let dueMs = clock.nowMs() + Int64(LinkPolicy.connectTimeoutMs)
        attemptTimer = clock.schedule(afterMs: Int64(LinkPolicy.connectTimeoutMs)) { [weak self] in
            self?.post {
                guard let self, self.machine.state == .reconnecting, self.attemptStage == .looking else { return }
                let late = self.clock.nowMs() - dueMs
                let attemptPaused = late > Int64(LinkPolicy.checkIntervalMs)
                if attemptPaused {
                    self.diag("reconnect attempt \(self.attempt): timer ran \(late) ms late: this side was paused, the attempt continues")
                    self.armAttemptTimeout()
                } else {
                    self.endAttempt("attempt timed out")
                }
            }
        }
    }

    private func endAttempt(_ reason: String) {
        let peerWasFound = attemptStage != .looking
        diag("reconnect attempt \(attempt): \(reason)")
        cancelAttempt()
        if isCentral && peerWasFound { failedAfterFound += 1 }
        if !isCentral {
            port.stopDiscovery()
            port.closeConnection()
        }
        // The central keeps looking: the next back-off drops what this attempt left pending and scans (lookAgain).
        scheduleReconnect()
    }

    private func cancelAttempt() {
        attemptTimer?.cancel()
        attemptTimer = nil
        cancelRefresh()
        attemptStage = nil
    }

    private func cleanup() {
        if isCentral {
            // Nothing is left pending once the link stops: a pending connect (also one with a start delay) is cancelled
            // with the port's connection; the scan is stopped. The pacing count starts again with the next round.
            if connectOpen {
                port.closeConnection()
                connectOpen = false
                looking = false
            }
            if looking { stopLooking() }
            failedAfterFound = 0
        } else if attemptRunning {
            port.stopDiscovery()
        }
        cancelAttempt()
        attempt = 0
        dropConnection()
    }

    private func dropConnection() {
        handshake?.cancel()
        handshake = nil
        resetSessionState()
        let t = transport
        transport = nil
        records = nil
        if let t {
            port.closeConnection()
            if isCentral { looking = false } // the central's port may end its scan with the connection
            t.close()
        }
    }

    private func resetSessionState() {
        syncResult = nil
        cancelProbes()
        renewalTimer?.cancel()
        renewalTimer = nil
        if let s = session {
            session = nil
            s.close()
        }
        lastSealed = nil
        receiver = nil
        agreed = nil
        peerCapabilities = []
        sentReady = false
        peerReady = false
    }

    // MARK: Records

    private func onFramingError(_ t: UnitTransport, _ code: LinkFramingError) {
        guard t === transport else { return }
        diag("LF1 error \(code): link dropped")
        dropConnection()
        feed(.linkLost, machine.epoch)
    }

    private func onRecord(_ t: UnitTransport, _ channel: LinkFraming.Channel, _ bytes: [UInt8]) {
        guard t === transport else { return }
        peerSentRecord = true
        switch machine.state {
        case .authenticating:
            guard let h = handshake else { return }
            let epoch = machine.epoch
            inHandshakeRecord = true
            h.onRecord(channel, bytes)
            inHandshakeRecord = false
            if let result = syncResult {
                syncResult = nil
                onHandshakeDone(epoch, result)
            }
        case .negotiating, .ready, .degraded: onSessionRecord(channel, bytes)
        default: diag("record in \(machine.state.rawValue): dropped")
        }
    }

    private func onSessionRecord(_ channel: LinkFraming.Channel, _ bytes: [UInt8]) {
        guard let s = session, var r = receiver else { return }
        guard let plain = s.open(bytes) else { return protocolFailure("record failed authentication") }
        if machine.state == .ready || machine.state == .degraded { noteReceived() }
        let verdict = r.accept(arrivalChannel: Int(channel.rawValue), payload: plain)
        receiver = r
        switch verdict {
        case .rejectedFatal(let reason):
            protocolFailure("EV1 \(reason.rawValue)")
        case .rejectedMessage(let reason, let field, _):
            if machine.state == .negotiating {
                protocolFailure("EV1 \(reason.rawValue) \(field) before READY")
            } else {
                diag("EV1 \(reason.rawValue) \(field): message ignored")
            }
        case .accepted(let e):
            onEnvelope(e)
        }
    }

    private func onEnvelope(_ e: SCv1_Envelope) {
        // EV1 accepts only envelopes with a body.
        guard let body = e.body else { return }
        if machine.state == .negotiating { return onNegotiationEnvelope(e, body) }
        switch body {
        case .ping(let p):
            sendEnvelope(.control) {
                $0.correlationID = e.messageID
                var pong = SCv1_Pong()
                pong.nonce = p.nonce
                $0.pong = pong
            }
        case .close(let c):
            diag("peer closed: \(c.reason)")
            if c.reason == .userDisconnect {
                feed(.stop, nil)
                if restartDiscoveryWhenIdle { feed(.startDiscovery, nil) }
            } else {
                dropConnection()
                feed(.linkLost, machine.epoch)
            }
        case .heartbeat:
            break // optional; any record received already counts in DEGRADED
        case .pong:
            if !probeAnswered(e.correlationID) { listener?.linkEnvelope(e) }
        case .hello, .ready, .capabilities:
            diag("\(bodyName(e)) after READY: ignored")
        default:
            listener?.linkEnvelope(e)
        }
    }

    private func onNegotiationEnvelope(_ e: SCv1_Envelope, _ body: SCv1_Envelope.OneOf_Body) {
        switch body {
        case .hello(let hello):
            guard agreed == nil else { return protocolFailure("second Hello") }
            let local = NegotiationOffer.currentBuild(role: roleNumber)
            switch VersionNegotiation.negotiate(local: local, peer: NegotiationOffer(hello: hello)) {
            case .rejected(let reason):
                diag("NV1 rejected: \(reason.rawValue)")
                sendCloseIfOpen(.protocolError)
                feed(.failed(.negotiate), machine.epoch)
            case .agreed(let major, let minor, let sendMax, let receiveMax):
                agreed = (major, minor, sendMax, receiveMax)
                diag("NV1 agreed \(major).\(minor), send limit \(sendMax) B")
                let caps = capabilities()
                sendEnvelope(.control) {
                    var c = SCv1_Capabilities()
                    c.reports = caps
                    $0.capabilities = c
                }
                sendEnvelope(.control) { $0.ready = SCv1_Ready() }
                sentReady = true
                maybeNegotiated()
            }
        case .capabilities(let c):
            if agreed == nil { protocolFailure("Capabilities before Hello") } else { peerCapabilities = c.reports }
        case .ready:
            if agreed == nil {
                protocolFailure("Ready before Hello")
            } else {
                peerReady = true
                maybeNegotiated()
            }
        case .close(let c):
            diag("peer closed during negotiation: \(c.reason)")
            if c.reason == .protocolError {
                feed(.failed(.negotiate), machine.epoch)
            } else {
                dropConnection()
                feed(.linkLost, machine.epoch)
            }
        default:
            protocolFailure("\(bodyName(e)) before READY")
        }
    }

    private func maybeNegotiated() {
        if sentReady && peerReady && machine.state == .negotiating { feed(.negotiated, machine.epoch) }
    }

    /// A protocol violation ends the session: definitive while negotiating, a reconnect once READY.
    private func protocolFailure(_ reason: String) {
        diag("protocol failure: \(reason)")
        sendCloseIfOpen(.protocolError)
        if machine.state == .negotiating {
            feed(.failed(.negotiate), machine.epoch)
        } else {
            dropConnection()
            feed(.linkLost, machine.epoch)
        }
    }

    /// The last record sealed and sent in the current session (ciphertext only), for `replayLastRecordForTest()`.
    private var lastSealed: (channel: LinkFraming.Channel, record: [UInt8])?

    private func sendCloseIfOpen(_ reason: SCv1_CloseReason) {
        guard session != nil, records != nil else { return }
        sendEnvelope(.control) {
            var c = SCv1_Close()
            c.reason = reason
            $0.close = c
        }
    }

    @discardableResult
    private func sendEnvelope(_ channel: LinkFraming.Channel, _ fill: (inout SCv1_Envelope) -> Void) -> Bool {
        guard let s = session, let r = records else { return false }
        var e = SCv1_Envelope()
        e.protocolMajor = agreed?.major ?? UInt32(ProtocolVersion.major)
        e.protocolMinor = agreed?.minor ?? UInt32(ProtocolVersion.minor)
        e.messageID = Data(random.bytes(ProtocolLimits.messageIdBytes))
        e.sessionID = Data(s.sessionID)
        e.direction = outboundDirection
        e.channel = SCv1_Channel(rawValue: Int(channel.rawValue)) ?? .unspecified
        e.sequence = outSequence + 1
        e.sentSessionMs = UInt64(max(0, clock.nowMs() - sessionStartMs))
        fill(&e)
        let plain: [UInt8]
        do { plain = try e.serializedBytes() } catch {
            diag("envelope not serialized: \(error)")
            return false
        }
        guard plain.count <= ProtocolLimits.maxLogicalPayloadBytes else {
            diag("envelope of \(plain.count) B exceeds the logical payload limit: not sent")
            return false
        }
        guard let sealed = s.seal(plain) else {
            diag("envelope of \(plain.count) B could not be sealed: not sent")
            return false
        }
        // Before NV1 agrees only Hello/Close are sent; they are far below the minimum peer limit (1024 B).
        let limit = Int(agreed?.sendMax ?? UInt32(ProtocolLimits.minPeerMaxRecordBytes))
        guard sealed.count <= limit else {
            diag("record of \(sealed.count) B exceeds the peer's limit of \(limit) B: not sent")
            return false
        }
        do { try r.send(channel, sealed) } catch {
            diag("record not sent: \(error)")
            return false
        }
        lastSealed = (channel, sealed)
        outSequence += 1
        return true
    }

    private func bodyName(_ e: SCv1_Envelope) -> String {
        guard let b = e.body else { return "no body" }
        return String(describing: b).split(separator: "(").first.map(String.init) ?? "body"
    }

    private func diag(_ line: String) { listener?.linkDiagnostic(line) }
}
