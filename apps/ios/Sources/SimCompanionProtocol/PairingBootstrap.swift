// PB1 pairing bootstrap (packages/protocol/PAIRING.md; ADR-0007 PROPOSED): the QR payload the gateway shows and the
// companion scans, the gateway's pairing window and the companion's pairing attempt. No cryptography here: the PSK and
// keys are handed to the secure-session library by the app's keyring. The PSK is bootstrap material: never log it;
// `description` never shows it. Mirrors PairingBootstrap.kt.

import Foundation

/// constants.json → pairing.
public enum PairingConstants {
    public static let textPrefix = "SCPB:"
    public static let format: UInt8 = 1
    public static let payloadBytes = 74
    public static let attemptIdBytes = 8
    public static let keyBytes = 32
    public static let pskBytes = 32
    public static let maxTextChars = 256
    public static let windowMs: Int64 = 120_000
    public static let maxFailures = 5
    public static let prologueMarker = "PB"
    public static let confirmationCodeDigits = 6
    /// Bytes the PAIRING prologue carries after the mode byte: marker, format, flags, attempt id.
    public static let bindingBytes = 2 + 2 + attemptIdBytes
}

/// PAIRING.md section 2, in check order.
public enum PairingRejection: String, CaseIterable, Equatable {
    case tooLong = "TOO_LONG"
    case badPrefix = "BAD_PREFIX"
    case badEncoding = "BAD_ENCODING"
    case unsupportedFormat = "UNSUPPORTED_FORMAT"
    case badLength = "BAD_LENGTH"
    case reservedFlags = "RESERVED_FLAGS"
    case badGatewayKey = "BAD_GATEWAY_KEY"
    case weakPsk = "WEAK_PSK"
}

public enum PairingDecodeResult {
    case ok(PairingBootstrap)
    case rejected(PairingRejection)

    public var rejection: PairingRejection? {
        if case .rejected(let r) = self { return r }
        return nil
    }

    public var bootstrap: PairingBootstrap? {
        if case .ok(let b) = self { return b }
        return nil
    }
}

/// One PB1 payload (format 1, flags 0). `erase()` zeroes the PSK.
public final class PairingBootstrap: CustomStringConvertible {
    public let attemptId: [UInt8]
    public let gatewayStaticPublic: [UInt8]
    public private(set) var psk: [UInt8]

    /// Returns nil for a field of the wrong size or an all-zero key or PSK.
    public init?(attemptId: [UInt8], gatewayStaticPublic: [UInt8], psk: [UInt8]) {
        guard attemptId.count == PairingConstants.attemptIdBytes,
              gatewayStaticPublic.count == PairingConstants.keyBytes, !Self.allZero(gatewayStaticPublic),
              psk.count == PairingConstants.pskBytes, !Self.allZero(psk) else { return nil }
        self.attemptId = attemptId
        self.gatewayStaticPublic = gatewayStaticPublic
        self.psk = psk
    }

    /// The 74-byte payload of PAIRING.md section 1 (holds the PSK: the caller zeroes it after use). Built in one
    /// buffer, so no intermediate array holds the PSK.
    public func payload() -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(PairingConstants.payloadBytes)
        out.append(PairingConstants.format)
        out.append(0)
        out.append(contentsOf: attemptId)
        out.append(contentsOf: gatewayStaticPublic)
        out.append(contentsOf: psk)
        return out
    }

    /// The QR text: `SCPB:` + base32 of `payload()`.
    public func encode() -> String {
        var p = payload()
        defer { for i in p.indices { p[i] = 0 } }
        return PairingConstants.textPrefix + Base32.encode(p)
    }

    /// What the PAIRING prologue carries after the mode byte (PAIRING.md section 5).
    public func binding() -> [UInt8] { Self.binding(format: PairingConstants.format, flags: 0, attemptId: attemptId) }

    /// Best effort: zeroes this object's copy of the PSK.
    public func erase() {
        for i in psk.indices { psk[i] = 0 }
    }

    public var description: String { "PairingBootstrap(format=\(PairingConstants.format))" }

    public static func binding(format: UInt8, flags: UInt8, attemptId: [UInt8]) -> [UInt8] {
        Array(PairingConstants.prologueMarker.utf8) + [format, flags] + attemptId
    }

    /// PAIRING.md section 2: fail-closed, checks in order.
    public static func decode(_ text: String) -> PairingDecodeResult {
        let scalars = Array(text.unicodeScalars)
        if scalars.count > PairingConstants.maxTextChars { return .rejected(.tooLong) }
        let prefix = Array(PairingConstants.textPrefix.unicodeScalars)
        guard scalars.count >= prefix.count, Array(scalars[0..<prefix.count]) == prefix else { return .rejected(.badPrefix) }
        guard var data = Base32.decode(Array(scalars[prefix.count...])) else { return .rejected(.badEncoding) }
        defer { for i in data.indices { data[i] = 0 } }
        guard let format = data.first, format == PairingConstants.format else { return .rejected(.unsupportedFormat) }
        guard data.count == PairingConstants.payloadBytes else { return .rejected(.badLength) }
        guard data[1] == 0 else { return .rejected(.reservedFlags) }
        let k0 = 2 + PairingConstants.attemptIdBytes
        let p0 = k0 + PairingConstants.keyBytes
        let key = Array(data[k0..<p0])
        let psk = Array(data[p0...])
        if allZero(key) { return .rejected(.badGatewayKey) }
        if allZero(psk) { return .rejected(.weakPsk) }
        guard let b = PairingBootstrap(attemptId: Array(data[2..<k0]), gatewayStaticPublic: key, psk: psk) else {
            return .rejected(.badLength) // unreachable: every field was checked above
        }
        return .ok(b)
    }

    /// PAIRING.md section 6: `uint32_be(hash[16..20]) mod 10^6`, six digits. Nil unless the hash has 32 bytes.
    public static func confirmationCode(handshakeHash h: [UInt8]) -> String? {
        guard h.count == 32 else { return nil }
        let v = h[16..<20].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let s = String(v % 1_000_000)
        return String(repeating: "0", count: PairingConstants.confirmationCodeDigits - s.count) + s
    }

    private static func allZero(_ b: [UInt8]) -> Bool { b.allSatisfy { $0 == 0 } }
}

/// RFC 4648 base32, upper case, no padding; decoding is strict (PAIRING.md section 2, check 3).
enum Base32 {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".unicodeScalars)

    static func encode(_ data: [UInt8]) -> String {
        var out = String.UnicodeScalarView()
        var value = 0
        var bits = 0
        for b in data {
            value = (value << 8) | Int(b)
            bits += 8
            while bits >= 5 {
                bits -= 5
                out.append(alphabet[(value >> bits) & 31])
            }
            value &= (1 << bits) - 1
        }
        if bits > 0 { out.append(alphabet[(value << (5 - bits)) & 31]) }
        return String(out)
    }

    /// Nil for any character outside the alphabet, a length that cannot end on a whole byte, or non-zero unused bits.
    static func decode(_ text: [Unicode.Scalar]) -> [UInt8]? {
        if [1, 3, 6].contains(text.count % 8) { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(text.count * 5 / 8)
        var value = 0
        var bits = 0
        for c in text {
            guard let i = alphabet.firstIndex(of: c) else {
                for j in out.indices { out[j] = 0 }
                return nil
            }
            value = (value << 5) | i
            bits += 5
            if bits >= 8 {
                bits -= 8
                out.append(UInt8(value >> bits))
                value &= (1 << bits) - 1
            }
        }
        if value != 0 {
            for j in out.indices { out[j] = 0 }
            return nil
        }
        return out
    }
}

/// The gateway's pairing window (PAIRING.md section 3). `now` is a monotonic clock in ms; `random` gives secure random
/// bytes (the app passes SecRandomCopyBytes; tests pass a fixed source). Thread-safe: the UI and the link share it
/// (every mutable field is read and written under `lock`, hence `@unchecked Sendable`).
public final class PairingWindow: @unchecked Sendable {
    public enum State: String { case idle = "IDLE", open = "OPEN", consumed = "CONSUMED", expired = "EXPIRED",
                                     tooManyFailures = "TOO_MANY_FAILURES", cancelled = "CANCELLED" }

    private let gatewayStaticPublic: [UInt8]
    private let now: () -> Int64
    private let random: (Int) -> [UInt8]
    private let lock = NSLock()
    private var current: PairingBootstrap?
    private var expiresAt: Int64 = 0
    private var failures = 0
    private var closedAs = State.idle

    public init(gatewayStaticPublic: [UInt8], now: @escaping () -> Int64, random: @escaping (Int) -> [UInt8]) {
        self.gatewayStaticPublic = gatewayStaticPublic
        self.now = now
        self.random = random
    }

    /// Opens a new window with a new attempt id and PSK; any previous window's PSK is erased. Nil if the random source
    /// gave zeros or the gateway key is invalid.
    public func open() -> PairingBootstrap? {
        lock.lock(); defer { lock.unlock() }
        close(.cancelled)
        let attemptId = random(PairingConstants.attemptIdBytes) // drawn before the PSK, as in Kotlin
        let psk = random(PairingConstants.pskBytes)
        guard psk.contains(where: { $0 != 0 }),
              let b = PairingBootstrap(attemptId: attemptId, gatewayStaticPublic: gatewayStaticPublic, psk: psk) else {
            return nil
        }
        current = b
        expiresAt = now() + PairingConstants.windowMs
        failures = 0
        return b
    }

    public var state: State {
        lock.lock(); defer { lock.unlock() }
        expire()
        return current != nil ? .open : closedAs
    }

    /// The open window's payload (QR text, PSK and prologue binding), or nil when no window is open.
    public func bootstrap() -> PairingBootstrap? {
        lock.lock(); defer { lock.unlock() }
        expire()
        return current
    }

    /// Milliseconds until the window expires, 0 when it is not open.
    public func remainingMs() -> Int64 {
        lock.lock(); defer { lock.unlock() }
        expire()
        return current == nil ? 0 : expiresAt - now()
    }

    /// A PAIRING handshake on this window failed.
    public func handshakeFailed() {
        lock.lock(); defer { lock.unlock() }
        expire()
        guard current != nil else { return }
        failures += 1
        if failures >= PairingConstants.maxFailures { close(.tooManyFailures) }
    }

    /// The responder's message 3 opened. True when this call consumed the open window (the PSK is used up); false when
    /// the window had closed in the meantime (consumed by another PAIRING, expired, cancelled or closed on failures):
    /// that PAIRING must then be refused, so of two PAIRINGs that finish on one window only the first can pair.
    @discardableResult
    public func paired() -> Bool {
        lock.lock(); defer { lock.unlock() }
        expire()
        guard current != nil else { return false }
        close(.consumed)
        return true
    }

    public func cancel() {
        lock.lock(); defer { lock.unlock() }
        close(.cancelled)
    }

    private func expire() {
        if current != nil && now() >= expiresAt { close(.expired) }
    }

    private func close(_ reason: State) {
        guard let b = current else { return }
        b.erase()
        current = nil
        closedAs = reason
    }
}

/// The companion's scanned payload (PAIRING.md section 4). `now` is a monotonic clock in ms. Thread-safe (every
/// mutable field is read and written under `lock`, hence `@unchecked Sendable`).
public final class PairingAttempt: @unchecked Sendable {
    public enum State: String { case empty = "EMPTY", held = "HELD", confirmed = "CONFIRMED", expired = "EXPIRED",
                                     cancelled = "CANCELLED" }

    private let now: () -> Int64
    private let lock = NSLock()
    private var held: PairingBootstrap?
    private var expiresAt: Int64 = 0
    private var lastState = State.empty

    public init(now: @escaping () -> Int64) { self.now = now }

    /// Decodes `text`; on success holds the payload for the window's length (replacing any earlier one).
    @discardableResult
    public func scan(_ text: String) -> PairingDecodeResult {
        let r = PairingBootstrap.decode(text)
        if case .ok(let b) = r {
            lock.lock(); defer { lock.unlock() }
            held?.erase()
            held = b
            expiresAt = now() + PairingConstants.windowMs
            lastState = .held
        }
        return r
    }

    public var state: State {
        lock.lock(); defer { lock.unlock() }
        expire()
        return lastState
    }

    /// The held payload, or nil when none is held or it expired.
    public func bootstrap() -> PairingBootstrap? {
        lock.lock(); defer { lock.unlock() }
        expire()
        return held
    }

    /// Key confirmation: erases the PSK and keeps only the gateway's static key, which the keyring pins.
    @discardableResult
    public func confirmed() -> [UInt8]? {
        lock.lock(); defer { lock.unlock() }
        expire()
        guard let b = held else { return nil }
        let key = b.gatewayStaticPublic
        b.erase()
        held = nil
        lastState = .confirmed
        return key
    }

    public func cancel() {
        lock.lock(); defer { lock.unlock() }
        guard let b = held else { return }
        b.erase()
        held = nil
        lastState = .cancelled
    }

    private func expire() {
        guard let b = held, now() >= expiresAt else { return }
        b.erase()
        held = nil
        lastState = .expired
    }
}
