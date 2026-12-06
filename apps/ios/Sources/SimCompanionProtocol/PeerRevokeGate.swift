// The iPhone's check before it acts on the gateway's Revoke (ADR-0007 decision 10 amendment, PROPOSED, not merged until
// the owner accepts it; LINK.md 5.1 "Close session and Unpair"). The driver reports a Revoke only in READY or DEGRADED
// of an authenticated session (`LinkDriverListener.linkPeerRevoked`); a Revoke before READY is a protocol failure. The
// app applies `PairingEvent.peerRevoked` (FORGET_PEER and CLOSE_SESSION: the pin goes, the session stops; nothing is
// deleted, the Keychain item's protection is untouched) only when this gate accepts. It is pure, so it is host tested
// (PeerRevokeGateTests); the app's wiring (LinkSessionModel) is not.

public enum PeerRevokeGate {
    /// Whether the iPhone forgets its pin on a Revoke from the gateway: the session that carried it is authenticated,
    /// the pairing is PAIRED, and that session is the stored pairing's own (never debug fixture keys, never a development
    /// session without authentication).
    public static func accepts(authenticated: Bool, pairingState: PairingState, storedPairingSession: Bool) -> Bool {
        authenticated && pairingState == .paired && storedPairingSession
    }
}
