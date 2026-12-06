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

    /// Holds the private key: the caller zeroes it after use. Built in one buffer, so no intermediate array holds it.
    public func encode() -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(Self.headerBytes + 3 * Self.keyBytes)
        out.append(contentsOf: [Self.version, role.rawValue, peerPublic == nil ? 0 : Self.flagPeer])
        out.append(contentsOf: localPrivate)
        out.append(contentsOf: localPublic)
        out.append(contentsOf: peerPublic ?? [])
        return out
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

/// One phone's pairing state (spec §11; ADR-0007 decision 8, revision 2). The spec's VERIFYING_PEER step is the
/// handshake's key confirmation, which runs inside the session started in PENDING_LOCAL_CONSENT; since revision 2 no
/// phone waits in a separate state for a person to compare codes (DECISIONS D15, 2026-12-04).
public enum PairingState: String, CaseIterable {
    case unpaired = "UNPAIRED", pendingLocalConsent = "PENDING_LOCAL_CONSENT", paired = "PAIRED",
         expiredPairingAttempt = "EXPIRED_PAIRING_ATTEMPT", repairRequired = "REPAIR_REQUIRED", revoked = "REVOKED"
}

public enum PairingEvent: Equatable {
    /// The user started pairing on this phone: the gateway opened its window, the companion scanned a payload.
    case begin
    /// The window or the scanned payload expired or closed on failures.
    case attemptExpired
    case cancel
    /// A PAIRING session finished key confirmation (LINK.md 5.2): the peer proved the QR's PSK and its static key, this
    /// phone opened the peer's first transport record, and the session is READY. The peer is stored now.
    case keyConfirmed
    case unpair
    /// The stored trust is there but cannot be read.
    case trustUnreadable
    /// The paired peer unpaired and said so with Revoke, sealed in an authenticated session of this pairing in READY or
    /// DEGRADED (ADR-0007 decision 10 amendment, PROPOSED; `LinkDriverListener.linkPeerRevoked`). Only the companion
    /// applies it, and only after its own check that the session is its stored pairing's (`PeerRevokeGate`); no
    /// unauthenticated signal (a drop, a timeout, a record before authentication) ever leads here. The pin is forgotten
    /// and the session closed; nothing else is deleted.
    case peerRevoked
}

/// What the app must do for a transition, in this order. `sendRevoke`: tell the peer with Revoke, sealed in the current
/// session, before it closes; sent only in READY or DEGRADED of an authenticated session (`LinkDriver.sendRevokeIfOpen`),
/// otherwise nothing is sent. It comes first, so that it goes out before `closeSession`'s Close (ADR-0007 decision 10
/// amendment, PROPOSED).
public enum PairingAction: String {
    case sendRevoke = "SEND_REVOKE", eraseAttempt = "ERASE_ATTEMPT", forgetPeer = "FORGET_PEER",
         closeSession = "CLOSE_SESSION", persistPeer = "PERSIST_PEER", clearTrust = "CLEAR_TRUST"
}

/// The pairing state machine (ADR-0007 decision 8, revision 2): trust is persisted only when a PAIRING session finished
/// key confirmation (`.keyConfirmed`); nothing a person taps and no debug switch stores a peer. A paired phone must
/// unpair before it pairs again. Unpair while PAIRED tells the peer first (`.sendRevoke`); the peer's Revoke
/// (`.peerRevoked`) forgets the pin and closes the session, only from PAIRED, and never clears the stored record
/// (ADR-0007 decision 10 amendment, PROPOSED). An event that does not apply is refused (nil) and changes nothing. Not
/// thread-safe. Mirrors PairingFlow.kt.
public final class PairingFlow {
    public struct Transition: Equatable {
        public let from: PairingState
        public let to: PairingState
        public let actions: [PairingAction]
    }

    public private(set) var state: PairingState

    public init(_ initial: PairingState = .unpaired) { state = initial }

    @discardableResult
    public func on(_ event: PairingEvent) -> Transition? {
        let from = state
        guard let (to, actions) = Self.next(from, event) else { return nil }
        state = to
        return Transition(from: from, to: to, actions: actions)
    }

    private static func next(_ s: PairingState, _ e: PairingEvent) -> (PairingState, [PairingAction])? {
        switch (e, s) {
        case (.begin, .unpaired), (.begin, .expiredPairingAttempt), (.begin, .revoked), (.begin, .repairRequired):
            return (.pendingLocalConsent, [])
        case (.attemptExpired, .pendingLocalConsent): return (.expiredPairingAttempt, [.eraseAttempt])
        case (.cancel, .pendingLocalConsent): return (.unpaired, [.eraseAttempt])
        case (.keyConfirmed, .pendingLocalConsent): return (.paired, [.eraseAttempt, .persistPeer])
        case (.unpair, .paired): return (.revoked, [.sendRevoke, .forgetPeer, .closeSession])
        // Keys lost: no session of this pairing can be authenticated, so there is nobody to tell.
        case (.unpair, .repairRequired): return (.revoked, [.forgetPeer, .closeSession])
        // The peer's Revoke: no sendRevoke back, no clearTrust (this phone's own key and its record stay).
        case (.peerRevoked, .paired): return (.revoked, [.forgetPeer, .closeSession]) // peer's Revoke
        case (.trustUnreadable, .unpaired), (.trustUnreadable, .paired): return (.repairRequired, [.clearTrust])
        default: return nil
        }
    }
}
