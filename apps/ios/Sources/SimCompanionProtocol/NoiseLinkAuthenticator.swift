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
}

/// This side's keys, pinned peer and PSK: which handshakes it can run. Supplied by the app.
public protocol NoiseKeyring: AnyObject {
    /// Initiator only: `.reconnect` when the peer's key is pinned, else `.pairing`.
    func initiatorMode() -> NoiseMode
    /// A new handshake for `mode`, or nil when this side cannot run it (no pinned key, no PSK).
    func newHandshake(mode: NoiseMode, initiator: Bool, prologue: [UInt8]) throws -> NoiseHandshakeEngine?
}

/// A `NoiseKeyring` that reports each handshake it is asked for: the mode, this side's role and whether it can run
/// it. Never reports key material. For diagnostics and device evidence. Mirrors the Kotlin class.
public final class ReportingNoiseKeyring: NoiseKeyring {
    private let inner: NoiseKeyring
    private let report: (String) -> Void

    public init(_ inner: NoiseKeyring, report: @escaping (String) -> Void) {
        self.inner = inner
        self.report = report
    }

    public func initiatorMode() -> NoiseMode { inner.initiatorMode() }

    public func newHandshake(mode: NoiseMode, initiator: Bool, prologue: [UInt8]) throws -> NoiseHandshakeEngine? {
        let e = try inner.newHandshake(mode: mode, initiator: initiator, prologue: prologue)
        report("Noise \(mode.name) as \(initiator ? "initiator" : "responder")\(e == nil ? ": no keys for it" : "")")
        return e
    }
}

/// `LinkAuthenticator` over a `NoiseKeyring`. The companion (central) is the initiator.
///
/// Wire: each handshake message is one CONTROL record. The first record is
/// `mode (1 byte) || Noise message 1`; later records are bare Noise messages; every handshake payload
/// is empty. The prologue is `prologueBase` followed by the mode byte, so a changed mode byte fails
/// the handshake. The session id is the first 16 bytes of the Noise handshake hash. Any failure is
/// definitive and the handshake state is dropped.
public struct NoiseLinkAuthenticator: LinkAuthenticator {
    /// Prologue prefix (PROPOSED, ADR-0005 item 3); the mode byte follows it.
    public static let prologueBase: [UInt8] = Array("SimCompanion LK1 Noise v0".utf8)

    public static func prologue(_ mode: NoiseMode) -> [UInt8] { prologueBase + [mode.rawValue] }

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
                guard let e = try keyring.newHandshake(mode: mode, initiator: true,
                                                       prologue: NoiseLinkAuthenticator.prologue(mode)) else {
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
                    guard let created = try keyring.newHandshake(mode: mode, initiator: false,
                                                                 prologue: NoiseLinkAuthenticator.prologue(mode)) else {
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
            let sessionID = Array(try e.handshakeHash().prefix(ProtocolLimits.sessionIdBytes))
            guard sessionID.count == ProtocolLimits.sessionIdBytes else { return fail("short handshake hash") }
            let t = try e.intoTransport()
            engine = nil
            over = true
            done(.success(SecureSession(sessionID: sessionID, authenticated: true,
                                        seal: { try? t.seal($0) }, open: { try? t.open($0) })))
        }

        private func step(_ body: () throws -> Void) {
            do { try body() } catch { fail("noise \(type(of: error)).\(error)") }
        }

        private func fail(_ reason: String) {
            if over { return }
            over = true
            engine?.close()
            engine = nil
            done(.failure(reason))
        }
    }
}
