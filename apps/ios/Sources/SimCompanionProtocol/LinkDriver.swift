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
/// calls these on its serialized context; the port reports back through `peerFound()`,
/// `connected(_:)`, `connectFailed()` and `linkLost(_:)` on the same context.
public protocol LinkPort: AnyObject {
    /// Central: scan for the service. Peripheral: advertise.
    func startDiscovery()
    func stopDiscovery()
    /// Central: connect to the peer last reported by `peerFound()`. Peripheral: nothing to do.
    func openConnection()
    /// Drop the current connection, if any. Must not call back into the driver synchronously.
    func closeConnection()
    /// Delete stored pairing material (Revoke).
    func eraseTrust()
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

    // Reconnect pacing.
    private var attempt = 0
    private var attemptTimer: LinkTimer?
    private var attemptRunning = false

    // restartDiscoveryWhenIdle after a failed AUTHENTICATE / NEGOTIATE: failures since the last READY, and the pause.
    private var idleFailures = 0
    private var idleTimer: LinkTimer?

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
            self.feed(.revoked, nil)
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
            } else if self.machine.state == .reconnecting && self.attemptRunning {
                self.port.stopDiscovery()
                self.port.openConnection()
            } else {
                self.diag("peer found in \(self.machine.state.rawValue): ignored")
            }
        }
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

    /// Central only: the connection attempt failed before it opened.
    public func connectFailed() {
        post {
            if self.machine.state == .connecting {
                self.feed(.failed(.connect), self.machine.epoch)
            } else if self.machine.state == .reconnecting && self.attemptRunning {
                self.endAttempt("connect failed")
            } else {
                self.diag("connect failure in \(self.machine.state.rawValue): ignored")
            }
        }
    }

    /// The connection carried by `t` is gone. Callbacks for an older connection are ignored.
    public func linkLost(_ t: UnitTransport) {
        post {
            guard t === self.transport else {
                self.diag("loss of a superseded connection: ignored")
                return
            }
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
        for action in out.actions { perform(action) }
        armStateTimer()
        listener?.linkStatus(out.to, indication: out.indication)
        afterSettled(event)
    }

    private func armStateTimer() {
        let ms: Int
        switch machine.state {
        case .discovering: ms = LinkPolicy.discoveryTimeoutMs
        case .connecting: ms = LinkPolicy.connectTimeoutMs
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
    /// handshake phases keep their bounded timeouts unchanged.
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
                    self.feed(.timeout, epoch)
                }
            }
        }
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

    private func perform(_ action: LinkAction) {
        switch action {
        case .startScan: port.startDiscovery()
        case .stopScan: port.stopDiscovery()
        case .openConnection: port.openConnection()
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
        handshake = authenticator.start(
            localRole: localRole,
            send: { [weak self] channel, bytes in
                do { try r.send(channel, bytes) } catch { self?.diag("handshake record not sent: \(error)") }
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
        attemptTimer = clock.schedule(afterMs: delay) { [weak self] in
            self?.post { self?.beginAttempt() }
        }
    }

    private func beginAttempt() {
        guard machine.state == .reconnecting else { return }
        attemptRunning = true
        port.startDiscovery()
        armAttemptTimeout()
    }

    /// An attempt lasts at most `connect`. A timeout that runs more than `LinkPolicy.checkIntervalMs` late (this process
    /// was suspended while the scan went on) is not a failed attempt: the attempt gets another window, so suspended time
    /// never uses up the reconnect attempts (ADR-0009 decision 5).
    private func armAttemptTimeout() {
        let dueMs = clock.nowMs() + Int64(LinkPolicy.connectTimeoutMs)
        attemptTimer = clock.schedule(afterMs: Int64(LinkPolicy.connectTimeoutMs)) { [weak self] in
            self?.post {
                guard let self, self.machine.state == .reconnecting, self.attemptRunning else { return }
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
        diag("reconnect attempt \(attempt): \(reason)")
        cancelAttempt()
        port.stopDiscovery()
        port.closeConnection()
        scheduleReconnect()
    }

    private func cancelAttempt() {
        attemptTimer?.cancel()
        attemptTimer = nil
        attemptRunning = false
    }

    private func cleanup() {
        if attemptRunning { port.stopDiscovery() }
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
