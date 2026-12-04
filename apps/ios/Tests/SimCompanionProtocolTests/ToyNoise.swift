import Foundation
@testable import SimCompanionProtocol

// NOT cryptography. A deterministic stand-in for the secure-session library so that the driver tests
// can run NoiseLinkAuthenticator's message flow without native code (mirrors ToyNoise.kt). The real
// library is tested through the binding in packages/secure-session/swift and in Rust.

struct ToyRejected: Error {}

/// A side whose handshakes succeed only against a peer holding the same `secret`. Like XKpsk3, a PAIRING also carries
/// `psk` in its third message only, which the initiator writes: a wrong PSK is seen by the responder alone, after the
/// initiator's handshake has finished. Pins like the apps' keyrings: the responder when its PAIRING finishes, the
/// initiator only at `sessionConfirmed`. `binding` is the PB1 binding the PAIRING prologue carries (nil: no pairing
/// bootstrap); like Noise, a prologue mismatch fails message 1.
final class ToyNoiseKeyring: NoiseKeyring {
    /// Handshakes succeed only against a peer with the same secret (changeable between handshakes).
    var secret: UInt8
    var psk: UInt8 = 0
    var binding: [UInt8]? = PairingBootstrap.binding(format: 1, flags: 0,
                                                     attemptId: [UInt8](repeating: 0, count: PairingConstants.attemptIdBytes))
    var pinned = false
    var modes: [NoiseMode] = []
    var confirmations: [String] = []
    var failures: [String] = []
    var prologues: [[UInt8]] = []

    init(secret: UInt8) { self.secret = secret }

    func initiatorMode() -> NoiseMode { pinned ? .reconnect : .pairing }

    func pairingBinding() -> [UInt8]? { binding }

    func handshakeFailed(mode: NoiseMode?, initiator: Bool) {
        failures.append("\(mode?.name ?? "nil") \(initiator ? "initiator" : "responder")")
    }

    func newHandshake(mode: NoiseMode, initiator: Bool, prologue: [UInt8]) throws -> NoiseHandshakeEngine? {
        modes.append(mode)
        prologues.append(prologue)
        let pairing = mode == .pairing
        return ToyEngine(total: pairing ? 3 : 2, initiator: initiator, secret: secret, psk: pairing ? psk : nil,
                         prologue: prologue) { [weak self] in if pairing && !initiator { self?.pinned = true } }
    }

    func sessionConfirmed(mode: NoiseMode, initiator: Bool) {
        confirmations.append("\(mode.name) \(initiator ? "initiator" : "responder")")
        if mode == .pairing && initiator { pinned = true }
    }
}

final class ToyEngine: NoiseHandshakeEngine {
    private let total: Int
    private let initiator: Bool
    private let secret: UInt8
    /// Carried by message 3 (index 2) only, as in XKpsk3; nil for a handshake without a PSK.
    private let psk: UInt8?
    private let onFinished: () -> Void
    private var index = 0
    private var transcript: [UInt8]
    /// Message 1 carries a tag of the prologue, so a different prologue fails it, as in Noise.
    private let prologueTag: UInt8

    init(total: Int, initiator: Bool, secret: UInt8, psk: UInt8?, prologue: [UInt8], onFinished: @escaping () -> Void) {
        self.total = total
        self.initiator = initiator
        self.secret = secret
        self.psk = psk
        self.transcript = prologue
        self.prologueTag = prologue.reduce(UInt8(0)) { $0 &* 31 &+ $1 }
        self.onFinished = onFinished
    }

    private var myTurn: Bool { (index % 2 == 0) == initiator }

    private var header: [UInt8] {
        [UInt8(index), secret] + (index == 0 ? [prologueTag] : []) + (index == 2 ? psk.map { [$0] } ?? [] : [])
    }

    func writeMessage(_ payload: [UInt8]) throws -> [UInt8] {
        guard index < total, myTurn else { throw ToyRejected() }
        let m = header + payload
        transcript += m
        index += 1
        return m
    }

    func readMessage(_ message: [UInt8]) throws -> [UInt8] {
        let h = header
        guard index < total, !myTurn, message.count >= h.count, Array(message.prefix(h.count)) == h else {
            throw ToyRejected()
        }
        transcript += message
        index += 1
        return Array(message.dropFirst(h.count))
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
