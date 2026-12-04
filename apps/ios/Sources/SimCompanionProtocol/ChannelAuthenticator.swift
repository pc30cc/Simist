// The handshake of an L2CAP channel session (LINK.md 5.3; ADR-0008 PROPOSED): mode 3 CHANNEL =
// Noise_KK_25519_ChaChaPoly_SHA256 with the pinned static keys, companion initiator, prologue = ChannelPrologue.
// All cryptography is in the secure-session library, reached through `ChannelKeyring`; this file only moves the
// handshake messages (one LS1 record each, bare Noise messages, empty payloads) and builds the channel's
// SecureSession. Mirrors ChannelAuthenticator.kt.

/// Hands out KK handshakes with this side's static key and the pinned peer key (a channel-only keyring).
public protocol ChannelKeyring: AnyObject {
    /// A KK handshake over `prologue`, or nil when no peer key is pinned or the private key cannot be read.
    func newChannelHandshake(initiator: Bool, prologue: [UInt8]) throws -> NoiseHandshakeEngine?
}

/// One channel handshake in progress.
public protocol ChannelHandshake: AnyObject {
    /// One LS1 record received on the channel before the handshake finished.
    func onRecord(_ record: [UInt8])
    /// Abandons the handshake (channel closed, offer expired, control session ended).
    func cancel()
}

public enum ChannelHandshakeResult {
    /// `session` is the channel's own record protection; its id is the first 16 bytes of the channel's handshake hash.
    case success(SecureSession)
    case failure(String)
}

public struct ChannelAuthenticator {
    private let keyring: ChannelKeyring

    public init(keyring: ChannelKeyring) { self.keyring = keyring }

    /// Starts the handshake of the channel bound to `controlSessionId`, `offerId` and `purpose`. `send` writes one LS1
    /// record; `done` is called once. On success the caller switches its `StreamDeframer` to the full record limit
    /// before it feeds the next bytes, and the companion sends `l2cap_bind` as the first sealed record.
    public func start(initiator: Bool, controlSessionId: [UInt8], offerId: [UInt8], purpose: Int,
                      send: @escaping ([UInt8]) -> Void,
                      done: @escaping (ChannelHandshakeResult) -> Void) -> ChannelHandshake {
        let run = Run(keyring: keyring, initiator: initiator, send: send, done: done)
        run.begin(ChannelPrologue.build(controlSessionId: controlSessionId, offerId: offerId, purpose: purpose))
        return run
    }

    private final class Run: ChannelHandshake {
        private let keyring: ChannelKeyring
        private let initiator: Bool
        private let send: ([UInt8]) -> Void
        private let done: (ChannelHandshakeResult) -> Void
        private var engine: NoiseHandshakeEngine?
        private var over = false

        init(keyring: ChannelKeyring, initiator: Bool, send: @escaping ([UInt8]) -> Void,
             done: @escaping (ChannelHandshakeResult) -> Void) {
            self.keyring = keyring
            self.initiator = initiator
            self.send = send
            self.done = done
        }

        func begin(_ prologue: Result<[UInt8], ChannelPrologueError>) {
            step {
                let p: [UInt8]
                switch prologue {
                case .success(let bytes): p = bytes
                case .failure(let e): return fail("no channel prologue: \(e.rawValue)")
                }
                guard let e = try keyring.newChannelHandshake(initiator: initiator, prologue: p) else {
                    return fail("no keys for CHANNEL")
                }
                engine = e
                if initiator { send(try e.writeMessage([])) }
            }
        }

        func onRecord(_ record: [UInt8]) {
            if over { return }
            step {
                guard let e = engine else { return fail("no handshake") }
                guard try e.readMessage(record).isEmpty else { return fail("unexpected handshake payload") }
                if !e.isFinished() { send(try e.writeMessage([])) }
                if e.isFinished() { try complete(e) }
            }
        }

        func cancel() {
            over = true
            engine?.close()
            engine = nil
        }

        private func complete(_ e: NoiseHandshakeEngine) throws {
            let id = Array(try e.handshakeHash().prefix(ProtocolLimits.sessionIdBytes))
            let t = try e.intoTransport()
            engine = nil
            over = true
            done(.success(SecureSession(
                sessionID: id, authenticated: true,
                seal: { try? t.seal($0) }, open: { try? t.open($0) },
                close: { t.close() })))
        }

        private func step(_ body: () throws -> Void) {
            do { try body() } catch { fail("noise \(type(of: error))") }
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
