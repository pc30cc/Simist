import Foundation
@testable import SimCompanionProtocol

// NOT cryptography. A deterministic stand-in for the secure-session library so that the driver tests
// can run NoiseLinkAuthenticator's message flow without native code (mirrors ToyNoise.kt). The real
// library is tested through the binding in packages/secure-session/swift and in Rust.

struct ToyRejected: Error {}

/// A side whose handshakes succeed only against a peer holding the same `secret`.
final class ToyNoiseKeyring: NoiseKeyring {
    /// Handshakes succeed only against a peer with the same secret (changeable between handshakes).
    var secret: UInt8
    var pinned = false
    var modes: [NoiseMode] = []

    init(secret: UInt8) { self.secret = secret }

    func initiatorMode() -> NoiseMode { pinned ? .reconnect : .pairing }

    func newHandshake(mode: NoiseMode, initiator: Bool, prologue: [UInt8]) throws -> NoiseHandshakeEngine? {
        modes.append(mode)
        return ToyEngine(total: mode == .pairing ? 3 : 2, initiator: initiator, secret: secret, prologue: prologue) {
            [weak self] in if mode == .pairing { self?.pinned = true }
        }
    }
}

final class ToyEngine: NoiseHandshakeEngine {
    private let total: Int
    private let initiator: Bool
    private let secret: UInt8
    private let onFinished: () -> Void
    private var index = 0
    private var transcript: [UInt8]

    init(total: Int, initiator: Bool, secret: UInt8, prologue: [UInt8], onFinished: @escaping () -> Void) {
        self.total = total
        self.initiator = initiator
        self.secret = secret
        self.transcript = prologue
        self.onFinished = onFinished
    }

    private var myTurn: Bool { (index % 2 == 0) == initiator }

    func writeMessage(_ payload: [UInt8]) throws -> [UInt8] {
        guard index < total, myTurn else { throw ToyRejected() }
        let m = [UInt8(index), secret] + payload
        transcript += m
        index += 1
        return m
    }

    func readMessage(_ message: [UInt8]) throws -> [UInt8] {
        guard index < total, !myTurn, message.count >= 2, message[0] == UInt8(index), message[1] == secret else {
            throw ToyRejected()
        }
        transcript += message
        index += 1
        return Array(message.dropFirst(2))
    }

    func isFinished() -> Bool { index == total }

    /// Not a hash: the transcript folded into 32 bytes, equal on both sides.
    func handshakeHash() throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 32)
        for (i, b) in transcript.enumerated() { out[i % 32] = out[i % 32] &* 31 &+ b &+ UInt8(truncatingIfNeeded: i) }
        return out
    }

    func intoTransport() throws -> NoiseTransport {
        guard isFinished() else { throw ToyRejected() }
        onFinished()
        return ToyTransport(secret: secret)
    }

    func close() {}
}

final class ToyTransport: NoiseTransport {
    private let secret: UInt8
    init(secret: UInt8) { self.secret = secret }
    func seal(_ plaintext: [UInt8]) throws -> [UInt8] { [secret] + plaintext }
    func open(_ ciphertext: [UInt8]) throws -> [UInt8] {
        guard ciphertext.first == secret else { throw ToyRejected() }
        return Array(ciphertext.dropFirst())
    }
}
