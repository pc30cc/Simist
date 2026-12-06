// The LK1 AUTHENTICATE phase over a Noise handshake (ADR-0005 candidate A, PROPOSED; LINK.md 5.2).
// All cryptography is in the secure-session library (packages/secure-session, a wrapper over snow);
// this file only carries its handshake messages over LF1 and builds the SecureSession.
// Mirrors NoiseLinkAuthenticator.kt.

/// Which handshake runs. The raw value is the first byte of the first handshake record.
public enum NoiseMode: UInt8, CaseIterable {
    /// First pairing, Noise_XKpsk3: the companion knows the gateway's static key and the PSK (QR).
    case pairing = 1
    /// Reconnect with both static keys pinned, Noise_KK.
    case reconnect = 2

    var name: String { self == .pairing ? "PAIRING" : "RECONNECT" }
}

/// One handshake, as the secure-session binding runs it. Every method throws on any failure.
public protocol NoiseHandshakeEngine: AnyObject {
    func writeMessage(_ payload: [UInt8]) throws -> [UInt8]
    func readMessage(_ message: [UInt8]) throws -> [UInt8]
    func isFinished() -> Bool
    func handshakeHash() throws -> [UInt8]
    /// Ends the handshake and returns its record protection; the engine is spent afterwards.
    func intoTransport() throws -> NoiseTransport
    /// Abandons the handshake.
    func close()
}

/// Record protection after the handshake. Both methods throw on any failure.
public protocol NoiseTransport: AnyObject {
    func seal(_ plaintext: [UInt8]) throws -> [UInt8]
    func open(_ ciphertext: [UInt8]) throws -> [UInt8]
    /// Frees the session's keys now; `seal` and `open` fail afterwards.
    func close()
}

public extension NoiseTransport {
    func close() {}
}

/// This side's keys, pinned peer and PSK: which handshakes it can run. Supplied by the app.
public protocol NoiseKeyring: AnyObject {
    /// Initiator only: `.reconnect` when the peer's key is pinned, else `.pairing`.
    func initiatorMode() -> NoiseMode
    /// A new handshake for `mode`, or nil when this side cannot run it (no pinned key, no PSK).
    func newHandshake(mode: NoiseMode, initiator: Bool, prologue: [UInt8]) throws -> NoiseHandshakeEngine?
    /// The PB1 binding of the pairing this side can run now (`PairingBootstrap.binding()`: marker, format, flags,
    /// attempt id; PAIRING.md section 5), or nil when it has no pairing bootstrap (gateway: no open window; companion:
    /// no scanned payload). A PAIRING handshake's prologue carries it, so both sides must hold the same attempt.
    func pairingBinding() -> [UInt8]?
    /// A handshake in `mode` (nil: the mode byte was not understood) failed or was refused. The gateway's pairing
    /// window counts these.
    func handshakeFailed(mode: NoiseMode?, initiator: Bool)
    /// Called once per session, when this side first opens a record the peer sealed with the session's keys: the peer
    /// has shown it holds the same keys (key confirmation). The PAIRING initiator must commit (pin the gateway) here and
    /// not when its handshake finishes: in XKpsk3 the PSK enters at message 3, which the initiator itself writes, so a
    /// finished handshake does not tell it whether the responder accepted the PSK. The responder learns that the
    /// initiator holds the PSK and its static key when message 3 opens, so it may commit when its handshake finishes.
    func sessionConfirmed(mode: NoiseMode, initiator: Bool)
}

public extension NoiseKeyring {
    func sessionConfirmed(mode: NoiseMode, initiator: Bool) {}
    func handshakeFailed(mode: NoiseMode?, initiator: Bool) {}
}

/// A `NoiseKeyring` that reports each handshake it is asked for: the mode, this side's role and whether it can run
/// it. Never reports key material. For diagnostics and device evidence. Mirrors the Kotlin class.
///
/// With a `clock` (EV-B04-BG-3 F12 option E) it also times each handshake's steps and reports them on a line of their
/// own, once, when the handshake finishes or ends before it finished: `Noise M handshake steps as R: keys N ms, message
/// k sent|read at N ms, …, finished at N ms` (or `ended at N ms before it finished`). `keys` is how long the keyring
/// took to give the engine (the apps read their keys per handshake); each time counts from the handshake's start. The
/// line is never appended to `Noise M as R`, whose end anchors the run report's pattern.
public final class ReportingNoiseKeyring: NoiseKeyring {
    private let inner: NoiseKeyring
    private let clock: LinkClock?
    private let report: (String) -> Void

    public init(_ inner: NoiseKeyring, clock: LinkClock? = nil, report: @escaping (String) -> Void) {
        self.inner = inner
        self.clock = clock
        self.report = report
    }

    public func initiatorMode() -> NoiseMode { inner.initiatorMode() }

    public func newHandshake(mode: NoiseMode, initiator: Bool, prologue: [UInt8]) throws -> NoiseHandshakeEngine? {
        let startMs = clock?.nowMs()
        let e = try inner.newHandshake(mode: mode, initiator: initiator, prologue: prologue)
        report("Noise \(mode.name) as \(Self.role(initiator))\(e == nil ? ": no keys for it" : "")")
        guard let e, let clock, let startMs else { return e }
        let steps = HandshakeSteps(head: "Noise \(mode.name) handshake steps as \(Self.role(initiator))",
                                   startMs: startMs, clock: clock, report: report)
        steps.add("keys \(clock.nowMs() - startMs) ms")
        return TimedEngine(e, steps)
    }

    public func pairingBinding() -> [UInt8]? { inner.pairingBinding() }

    public func sessionConfirmed(mode: NoiseMode, initiator: Bool) {
        report("Noise \(mode.name) confirmed as \(Self.role(initiator)): first record from the peer opened")
        inner.sessionConfirmed(mode: mode, initiator: initiator)
    }

    public func handshakeFailed(mode: NoiseMode?, initiator: Bool) {
        inner.handshakeFailed(mode: mode, initiator: initiator)
    }

    private static func role(_ initiator: Bool) -> String { initiator ? "initiator" : "responder" }

    /// One handshake's steps, reported once (`end`).
    private final class HandshakeSteps {
        private let head: String
        private let startMs: Int64
        private let clock: LinkClock
        private let report: (String) -> Void
        private var parts: [String] = []
        private var messages = 0
        private var reported = false

        init(head: String, startMs: Int64, clock: LinkClock, report: @escaping (String) -> Void) {
            self.head = head
            self.startMs = startMs
            self.clock = clock
            self.report = report
        }

        func add(_ part: String) { parts.append(part) }

        func message(_ what: String) {
            messages += 1
            add("message \(messages) \(what) at \(clock.nowMs() - startMs) ms")
        }

        func end(_ how: String) {
            if reported { return }
            reported = true
            report("\(head): \((parts + ["\(how) at \(clock.nowMs() - startMs) ms\(how == "ended" ? " before it finished" : "")"]).joined(separator: ", "))")
        }
    }

    /// The keyring's engine, timed: each message once it was written or read, the end once.
    private final class TimedEngine: NoiseHandshakeEngine {
        private let inner: NoiseHandshakeEngine
        private let steps: HandshakeSteps

        init(_ inner: NoiseHandshakeEngine, _ steps: HandshakeSteps) {
            self.inner = inner
            self.steps = steps
        }

        func writeMessage(_ payload: [UInt8]) throws -> [UInt8] {
            let m = try inner.writeMessage(payload)
            steps.message("sent")
            return m
        }

        func readMessage(_ message: [UInt8]) throws -> [UInt8] {
            let p = try inner.readMessage(message)
            steps.message("read")
            return p
        }

        func isFinished() -> Bool { inner.isFinished() }
        func handshakeHash() throws -> [UInt8] { try inner.handshakeHash() }

        func intoTransport() throws -> NoiseTransport {
            let t = try inner.intoTransport()
            steps.end("finished")
            return t
        }

        func close() {
            steps.end("ended")
            inner.close()
        }
    }
}

/// `LinkAuthenticator` over a `NoiseKeyring`. The companion (central) is the initiator.
///
/// Wire: each handshake message is one CONTROL record. The first record is
/// `mode (1 byte) || Noise message 1`; later records are bare Noise messages; every handshake payload
/// is empty. The prologue is `prologueBase` followed by the mode byte, so a changed mode byte fails
/// the handshake; a PAIRING prologue also carries the keyring's PB1 binding (PAIRING.md section 5), so
/// both sides must hold the same pairing attempt. The session id is the first 16 bytes of the Noise
/// handshake hash. Any failure is definitive and the handshake state is dropped. The first record of
/// the session that opens calls `NoiseKeyring.sessionConfirmed` (once). After a PAIRING the session
/// carries the confirmation code of PAIRING.md section 6.
public struct NoiseLinkAuthenticator: LinkAuthenticator {
    /// Prologue prefix (PROPOSED, ADR-0005 item 3); the mode byte follows it, then a PAIRING's PB1 binding.
    public static let prologueBase: [UInt8] = Array("SimCompanion LK1 Noise v0".utf8)

    public static func prologue(_ mode: NoiseMode, binding: [UInt8] = []) -> [UInt8] {
        prologueBase + [mode.rawValue] + binding
    }

    private let keyring: NoiseKeyring

    public init(keyring: NoiseKeyring) { self.keyring = keyring }

    public func start(localRole: SCv1_PeerRole,
                      send: @escaping (LinkFraming.Channel, [UInt8]) -> Void,
                      done: @escaping (HandshakeResult) -> Void) -> LinkHandshake {
        let run = Run(keyring: keyring, initiator: localRole == .iosCompanion, send: send, done: done)
        run.begin()
        return run
    }

    private final class Run: LinkHandshake {
        private let keyring: NoiseKeyring
        private let initiator: Bool
        private let send: (LinkFraming.Channel, [UInt8]) -> Void
        private let done: (HandshakeResult) -> Void
        private var engine: NoiseHandshakeEngine?
        private var mode: NoiseMode?
        private var over = false

        init(keyring: NoiseKeyring, initiator: Bool,
             send: @escaping (LinkFraming.Channel, [UInt8]) -> Void,
             done: @escaping (HandshakeResult) -> Void) {
            self.keyring = keyring
            self.initiator = initiator
            self.send = send
            self.done = done
        }

        func begin() {
            guard initiator else { return }
            step {
                let mode = keyring.initiatorMode()
                self.mode = mode
                guard let prologue = prologueFor(mode) else { return fail("no pairing bootstrap for \(mode.name)") }
                guard let e = try keyring.newHandshake(mode: mode, initiator: true, prologue: prologue) else {
                    return fail("no keys for \(mode.name)")
                }
                engine = e
                send(.control, [mode.rawValue] + (try e.writeMessage([])))
            }
        }

        func onRecord(_ channel: LinkFraming.Channel, _ record: [UInt8]) {
            if over { return }
            guard channel == .control else { return fail("handshake record on \(channel)") }
            step {
                var message = record
                let e: NoiseHandshakeEngine
                if let current = engine {
                    e = current
                } else {
                    // Responder: the first record names the mode.
                    guard !initiator, let first = record.first else { return fail("unexpected first record") }
                    guard let mode = NoiseMode(rawValue: first) else { return fail("unknown mode") }
                    self.mode = mode
                    guard let prologue = prologueFor(mode) else {
                        return fail("cannot run \(mode.name): no pairing window")
                    }
                    guard let created = try keyring.newHandshake(mode: mode, initiator: false, prologue: prologue) else {
                        return fail("cannot run \(mode.name)")
                    }
                    e = created
                    engine = created
                    message = Array(record.dropFirst())
                }
                guard try e.readMessage(message).isEmpty else { return fail("unexpected handshake payload") }
                if !e.isFinished() { send(.control, try e.writeMessage([])) }
                if e.isFinished() { try complete(e) }
            }
        }

        func cancel() {
            over = true
            engine?.close()
            engine = nil
        }

        private func complete(_ e: NoiseHandshakeEngine) throws {
            let hash = try e.handshakeHash()
            let sessionID = Array(hash.prefix(ProtocolLimits.sessionIdBytes))
            guard sessionID.count == ProtocolLimits.sessionIdBytes else { return fail("short handshake hash") }
            guard let m = mode else { return fail("no mode") }
            let code = m == .pairing ? PairingBootstrap.confirmationCode(handshakeHash: hash) : nil
            let t = try e.intoTransport()
            engine = nil
            over = true
            let keyring = self.keyring
            let initiator = self.initiator
            var confirmed = false
            done(.success(SecureSession(sessionID: sessionID, authenticated: true, seal: { try? t.seal($0) }, open: {
                guard let p = try? t.open($0) else { return nil }
                if !confirmed {
                    confirmed = true
                    keyring.sessionConfirmed(mode: m, initiator: initiator)
                }
                return p
            }, confirmationCode: code, close: { t.close() })))
        }

        private func prologueFor(_ mode: NoiseMode) -> [UInt8]? {
            switch mode {
            case .reconnect: return NoiseLinkAuthenticator.prologue(mode)
            case .pairing:
                guard let b = keyring.pairingBinding(), b.count == PairingConstants.bindingBytes else { return nil }
                return NoiseLinkAuthenticator.prologue(mode, binding: b)
            }
        }

        private func step(_ body: () throws -> Void) {
            do { try body() } catch { fail("noise \(type(of: error)).\(error)") }
        }

        private func fail(_ reason: String) {
            if over { return }
            over = true
            engine?.close()
            engine = nil
            keyring.handshakeFailed(mode: mode, initiator: initiator)
            done(.failure(reason))
        }
    }
}
