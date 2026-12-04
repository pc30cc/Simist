// Stored trust (PAIRING.md section 8; ADR-0007 decision 9, PROPOSED) and the pairing state machine (decision 8).
// Mirrors TrustRecord.kt and PairingFlow.kt. The record holds a private key: the iOS app keeps it only in the Keychain
// and never logs it; `description` shows no key bytes.

import Foundation

/// A phone's own static key pair and, once a pairing is confirmed, the peer's static public key.
/// Encoding, version 1: `version || role || flags || local private (32) || local public (32) [|| peer public (32)]`.
public final class TrustRecord: CustomStringConvertible {
    public enum Role: UInt8 { case gateway = 1, companion = 2 }

    public static let version: UInt8 = 1
    public static let keyBytes = 32
    public static let headerBytes = 3
    public static let flagPeer: UInt8 = 1

    public let role: Role
    public private(set) var localPrivate: [UInt8]
    public let localPublic: [UInt8]
    public let peerPublic: [UInt8]?

    /// Nil for a key of the wrong size or an all-zero key.
    public init?(role: Role, localPrivate: [UInt8], localPublic: [UInt8], peerPublic: [UInt8]? = nil) {
        let k = Self.keyBytes
        guard localPrivate.count == k, localPublic.count == k, peerPublic.map({ $0.count == k }) ?? true,
              !Self.allZero(localPrivate), !Self.allZero(localPublic), !(peerPublic.map(Self.allZero) ?? false) else {
            return nil
        }
        self.role = role
        self.localPrivate = localPrivate
        self.localPublic = localPublic
        self.peerPublic = peerPublic
    }

    public func withPeer(_ peer: [UInt8]?) -> TrustRecord? {
        TrustRecord(role: role, localPrivate: localPrivate, localPublic: localPublic, peerPublic: peer)
    }

    public func encode() -> [UInt8] {
        [Self.version, role.rawValue, peerPublic == nil ? 0 : Self.flagPeer] + localPrivate + localPublic + (peerPublic ?? [])
    }

    /// Best effort: zeroes this object's copy of the private key.
    public func erase() {
        for i in localPrivate.indices { localPrivate[i] = 0 }
    }

    public var description: String { "TrustRecord(role=\(role), peer=\(peerPublic != nil))" }

    /// Fail-closed: any other length, version, role or flag value, or an all-zero key, gives nil (REPAIR_REQUIRED).
    public static func decode(_ b: [UInt8]) -> TrustRecord? {
        guard b.count >= headerBytes, b[0] == version, let role = Role(rawValue: b[1]), b[2] & ~flagPeer == 0 else { return nil }
        let hasPeer = b[2] == flagPeer
        guard b.count == headerBytes + 2 * keyBytes + (hasPeer ? keyBytes : 0) else { return nil }
        func key(_ i: Int) -> [UInt8] { Array(b[(headerBytes + i * keyBytes)..<(headerBytes + (i + 1) * keyBytes)]) }
        return TrustRecord(role: role, localPrivate: key(0), localPublic: key(1), peerPublic: hasPeer ? key(2) : nil)
    }

    private static func allZero(_ b: [UInt8]) -> Bool { b.allSatisfy { $0 == 0 } }
}

/// One phone's pairing state (spec §11).
public enum PairingState: String, CaseIterable {
    case unpaired = "UNPAIRED", pendingLocalConsent = "PENDING_LOCAL_CONSENT", verifyingPeer = "VERIFYING_PEER",
         paired = "PAIRED", expiredPairingAttempt = "EXPIRED_PAIRING_ATTEMPT", repairRequired = "REPAIR_REQUIRED",
         revoked = "REVOKED"
}

public enum PairingEvent: Equatable {
    /// The user started pairing on this phone: the gateway opened its window, the companion scanned a payload.
    case begin
    /// The window or the scanned payload expired or closed on failures, or the user did not confirm in time.
    case attemptExpired
    case cancel
    /// A PAIRING session finished key confirmation; the code is shown for the user to compare.
    case keyConfirmed(code: String)
    case userConfirmed
    case userRejected
    case unpair
    /// The stored trust is there but cannot be read.
    case trustUnreadable
}

/// What the app must do for a transition, in this order.
public enum PairingAction: String {
    case eraseAttempt = "ERASE_ATTEMPT", forgetPeer = "FORGET_PEER", closeSession = "CLOSE_SESSION",
         persistPeer = "PERSIST_PEER", clearTrust = "CLEAR_TRUST"
}

/// The pairing state machine: trust is persisted only when the user confirms the code; a paired phone must unpair
/// before it pairs again; an event that does not apply is refused (nil) and changes nothing. Not thread-safe.
public final class PairingFlow {
    public struct Transition: Equatable {
        public let from: PairingState
        public let to: PairingState
        public let actions: [PairingAction]
    }

    public private(set) var state: PairingState
    /// The confirmation code while VERIFYING_PEER, else nil.
    public private(set) var code: String?

    public init(_ initial: PairingState = .unpaired) { state = initial }

    @discardableResult
    public func on(_ event: PairingEvent) -> Transition? {
        let from = state
        guard let (to, actions) = Self.next(from, event) else { return nil }
        state = to
        if case .keyConfirmed(let c) = event, to == .verifyingPeer { code = c } else { code = nil }
        return Transition(from: from, to: to, actions: actions)
    }

    private static func next(_ s: PairingState, _ e: PairingEvent) -> (PairingState, [PairingAction])? {
        switch (e, s) {
        case (.begin, .unpaired), (.begin, .expiredPairingAttempt), (.begin, .revoked), (.begin, .repairRequired):
            return (.pendingLocalConsent, [])
        case (.attemptExpired, .pendingLocalConsent): return (.expiredPairingAttempt, [.eraseAttempt])
        case (.attemptExpired, .verifyingPeer): return (.expiredPairingAttempt, [.forgetPeer, .closeSession])
        case (.cancel, .pendingLocalConsent): return (.unpaired, [.eraseAttempt])
        case (.cancel, .verifyingPeer): return (.unpaired, [.forgetPeer, .closeSession])
        case (.keyConfirmed(let c), .pendingLocalConsent) where isCode(c): return (.verifyingPeer, [])
        case (.userConfirmed, .verifyingPeer): return (.paired, [.persistPeer])
        case (.userRejected, .verifyingPeer): return (.unpaired, [.forgetPeer, .closeSession])
        case (.unpair, .paired), (.unpair, .verifyingPeer), (.unpair, .repairRequired): return (.revoked, [.forgetPeer, .closeSession])
        case (.trustUnreadable, .unpaired), (.trustUnreadable, .paired): return (.repairRequired, [.clearTrust])
        default: return nil
        }
    }

    private static func isCode(_ c: String) -> Bool {
        c.utf8.count == PairingConstants.confirmationCodeDigits && c.utf8.allSatisfy { $0 >= 48 && $0 <= 57 }
    }
}
