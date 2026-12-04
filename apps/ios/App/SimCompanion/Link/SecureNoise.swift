import Foundation
import SimCompanionProtocol
import SimCompanionSecure

// Adapters from the generated UniFFI binding (SimCompanionSecure) to the SimCompanionProtocol Noise
// protocols, and the B02 spike's debug fixture (ADR-0005 candidate A, PROPOSED). Mirrors NoiseKeys.kt
// and NoiseFixture.kt of the Android app.

/// `NoiseHandshakeEngine` over one UniFFI `NoiseHandshake`; `onFinished` gets the peer's static key.
final class UniffiNoiseEngine: NoiseHandshakeEngine {
    private let handshake: NoiseHandshake
    private let onFinished: (Data?) -> Void

    init(_ handshake: NoiseHandshake, onFinished: @escaping (Data?) -> Void = { _ in }) {
        self.handshake = handshake
        self.onFinished = onFinished
    }

    func writeMessage(_ payload: [UInt8]) throws -> [UInt8] { Array(try handshake.writeMessage(payload: Data(payload))) }
    func readMessage(_ message: [UInt8]) throws -> [UInt8] { Array(try handshake.readMessage(message: Data(message))) }
    func isFinished() -> Bool { handshake.isFinished() }

    func handshakeHash() throws -> [UInt8] {
        guard let h = handshake.handshakeHash() else { throw SecureError.NotFinished }
        return Array(h)
    }

    func intoTransport() throws -> NoiseTransport {
        let peer = handshake.peerStatic()
        let session = try handshake.intoSession()
        onFinished(peer)
        return UniffiNoiseTransport(session)
    }

    /// The Rust handshake is freed when the last reference to it goes.
    func close() {}
}

/// `NoiseTransport` over a UniFFI `NoiseSession`. `close()` drops this object's reference, so the Rust session is freed
/// at once (the driver calls it when the session ends) rather than when the driver's closures go.
final class UniffiNoiseTransport: NoiseTransport {
    private var session: NoiseSession?
    init(_ session: NoiseSession) { self.session = session }
    func seal(_ plaintext: [UInt8]) throws -> [UInt8] {
        guard let session else { throw NoiseTransportClosed() }
        return Array(try session.seal(plaintext: Data(plaintext)))
    }
    func open(_ ciphertext: [UInt8]) throws -> [UInt8] {
        guard let session else { throw NoiseTransportClosed() }
        return Array(try session.open(ciphertext: Data(ciphertext)))
    }
    func close() { session = nil }
}

struct NoiseTransportClosed: Error {}

/// Keys held in memory for the life of the process: the B02 device spike only. Not the product's key
/// storage (ADR-0005 item 6: Keychain, open); the PSK is not single-use. After a
/// successful pairing the gateway's key is pinned and later handshakes use `.reconnect`. The pairing
/// counts only once the gateway's first record opens (`sessionConfirmed`): this side writes XKpsk3's
/// message 3, which carries the PSK, so its finished handshake does not show the gateway accepted it.
/// Its PAIRING prologue carries the PB1 binding of the all-zero attempt id, as the gateway's InMemoryNoiseKeyring.
final class InMemoryNoiseKeyring: NoiseKeyring {
    private let localPrivate: Data
    private let gatewayPublic: Data
    private let psk: Data
    private(set) var pinned = false

    init(localPrivate: Data, gatewayPublic: Data, psk: Data) {
        self.localPrivate = localPrivate
        self.gatewayPublic = gatewayPublic
        self.psk = psk
    }

    func initiatorMode() -> NoiseMode { pinned ? .reconnect : .pairing }

    func newHandshake(mode: NoiseMode, initiator: Bool, prologue: [UInt8]) throws -> NoiseHandshakeEngine? {
        guard initiator else { return nil } // the companion is always the initiator
        let p = Data(prologue)
        switch mode {
        case .pairing:
            let h = try NoiseHandshake.pairingInitiator(localPrivate: localPrivate, gatewayPublic: gatewayPublic,
                                                        psk: psk, prologue: p)
            return UniffiNoiseEngine(h)
        case .reconnect:
            guard pinned else { return nil }
            let h = try NoiseHandshake.reconnect(initiator: true, localPrivate: localPrivate,
                                                 peerPublic: gatewayPublic, prologue: p)
            return UniffiNoiseEngine(h)
        }
    }

    func pairingBinding() -> [UInt8]? {
        PairingBootstrap.binding(format: PairingConstants.format, flags: 0,
                                 attemptId: [UInt8](repeating: 0, count: PairingConstants.attemptIdBytes))
    }

    func sessionConfirmed(mode: NoiseMode, initiator: Bool) {
        if mode == .pairing && initiator { pinned = true }
    }
}

/// The companion's keyring over a `PairingAttempt` (PAIRING.md section 4; ADR-0007 PROPOSED), mirroring
/// CompanionNoiseKeyring in NoiseKeys.kt: a PAIRING uses the scanned payload's gateway key, PSK and PB1 binding; at key
/// confirmation the gateway key used in that handshake is pinned and the payload erased. Later handshakes are
/// RECONNECT. The app's `CompanionPairing` stores the pin at key confirmation (PAIRING.md section 8) and starts the
/// keyring from it at the next launch (`pinnedPeer`).
///
/// `localPrivateKey` reads the companion's static private key for one handshake (the app: from the Keychain); the
/// keyring zeroes that copy once the handshake object exists and holds no private key between handshakes (DECISIONS
/// D19 item 4). Nil refuses the handshake. The copies the binding and `snow` make are RA-001's residual.
final class CompanionNoiseKeyring: NoiseKeyring {
    private let localPrivateKey: () -> Data?
    let attempt: PairingAttempt
    private let lock = NSLock()
    private var pinnedPeer: Data?
    /// The gateway key of the PAIRING in progress: pinned at confirmation, whatever the attempt holds by then.
    private var pairingWith: Data?

    init(localPrivateKey: @escaping () -> Data?, attempt: PairingAttempt, pinnedPeer: Data? = nil) {
        self.localPrivateKey = localPrivateKey
        self.attempt = attempt
        self.pinnedPeer = pinnedPeer
    }

    var pinned: Bool {
        lock.lock(); defer { lock.unlock() }
        return pinnedPeer != nil
    }

    /// The pinned gateway key (to store once the user confirmed the code).
    var pinnedPeerKey: Data? {
        lock.lock(); defer { lock.unlock() }
        return pinnedPeer
    }

    /// Forgets the pin and any scanned payload: later handshakes are PAIRING again, after a new scan.
    func unpair() {
        lock.lock()
        pinnedPeer = nil
        pairingWith = nil
        lock.unlock()
        attempt.cancel()
    }

    func initiatorMode() -> NoiseMode { pinned ? .reconnect : .pairing }

    func pairingBinding() -> [UInt8]? { attempt.bootstrap()?.binding() }

    func newHandshake(mode: NoiseMode, initiator: Bool, prologue: [UInt8]) throws -> NoiseHandshakeEngine? {
        guard initiator else { return nil } // the companion is always the initiator
        let p = Data(prologue)
        switch mode {
        case .pairing:
            guard let b = attempt.bootstrap() else { return nil }
            let gateway = Data(b.gatewayStaticPublic)
            var psk = Data(b.psk)
            defer { psk.resetBytes(in: 0..<psk.count) }
            guard var key = localPrivateKey() else { return nil }
            defer { key.resetBytes(in: 0..<key.count) }
            let h = try NoiseHandshake.pairingInitiator(localPrivate: key, gatewayPublic: gateway, psk: psk, prologue: p)
            lock.lock(); pairingWith = gateway; lock.unlock()
            return UniffiNoiseEngine(h)
        case .reconnect:
            lock.lock(); let peer = pinnedPeer; lock.unlock()
            guard let peer, var key = localPrivateKey() else { return nil }
            defer { key.resetBytes(in: 0..<key.count) }
            let h = try NoiseHandshake.reconnect(initiator: true, localPrivate: key, peerPublic: peer, prologue: p)
            return UniffiNoiseEngine(h)
        }
    }

    func sessionConfirmed(mode: NoiseMode, initiator: Bool) {
        guard mode == .pairing && initiator else { return }
        lock.lock()
        guard let gateway = pairingWith else { lock.unlock(); return }
        pinnedPeer = gateway
        pairingWith = nil
        lock.unlock()
        attempt.confirmed()
    }
}

/// The debug fixture: synthetic keys made for one test run on the Mac, passed as launch arguments
/// (`xcrun devicectl device process launch … -sc_noise_static <64 hex>` and then either
/// `-sc_noise_peer <64 hex> -sc_noise_psk <64 hex>` (lk1-noise-run.sh: `InMemoryNoiseKeyring`) or
/// `-sc_pairing_qr SCPB:…` (lk1-pair-run.sh: the PB1 text the gateway's QR would show, decoded by a `PairingAttempt`
/// as a scan would be; PAIRING.md, ADR-0007 PROPOSED). NOT the product's camera scan or key storage. No key material
/// is logged.
enum NoiseFixture {
    enum Outcome {
        case absent
        case invalid(String)
        case keys(InMemoryNoiseKeyring)
        case pairing(CompanionNoiseKeyring)
    }

    static func read(_ defaults: UserDefaults = .standard) -> Outcome {
        let s = defaults.string(forKey: "sc_noise_static")
        let peer = defaults.string(forKey: "sc_noise_peer")
        let psk = defaults.string(forKey: "sc_noise_psk")
        let qr = defaults.string(forKey: "sc_pairing_qr")
        if s == nil && peer == nil && psk == nil && qr == nil { return .absent }
        guard let key = s.flatMap(hex32) else { return .invalid("static key is not 32 bytes of hex") }
        if let qr {
            let attempt = PairingAttempt(now: { Int64(clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000) })
            if let r = attempt.scan(qr).rejection { return .invalid("pairing QR rejected: \(r.rawValue)") }
            return .pairing(CompanionNoiseKeyring(localPrivateKey: { key }, attempt: attempt))
        }
        guard let gw = peer.flatMap(hex32) else { return .invalid("gateway key is not 32 bytes of hex") }
        guard let k = psk.flatMap(hex32) else { return .invalid("PSK is not 32 bytes of hex") }
        return .keys(InMemoryNoiseKeyring(localPrivate: key, gatewayPublic: gw, psk: k))
    }

    private static func hex32(_ s: String) -> Data? {
        let chars = Array(s.utf8)
        guard chars.count == 64 else { return nil }
        var out = Data(capacity: 32)
        var i = 0
        while i < 64 {
            guard let b = UInt8(String(decoding: chars[i..<(i + 2)], as: UTF8.self), radix: 16) else { return nil }
            out.append(b)
            i += 2
        }
        return out
    }
}
