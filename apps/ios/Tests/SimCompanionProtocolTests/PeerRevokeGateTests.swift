import Testing
@testable import SimCompanionProtocol

// The iPhone's check before it acts on the gateway's Revoke (PeerRevokeGate.swift; ADR-0007 decision 10 amendment,
// PROPOSED). The driver's side (sent and reported only in READY or DEGRADED of an authenticated session) is tested in
// LinkDriverTests; the flow's PeerRevoked transition in TrustAndPairingFlowTests.
@Suite struct PeerRevokeGateTests {
    @Test func acceptedForAnAuthenticatedSessionOfTheStoredPairingWhilePaired() {
        #expect(PeerRevokeGate.accepts(authenticated: true, pairingState: .paired, storedPairingSession: true))
    }

    @Test func aSessionOfOtherKeysIsRefused() {
        // Debug fixture keys: authenticated, but not the stored pairing's session.
        #expect(!PeerRevokeGate.accepts(authenticated: true, pairingState: .paired, storedPairingSession: false))
    }

    @Test func aSessionWithoutAuthenticationIsRefused() {
        for stored in [true, false] {
            #expect(!PeerRevokeGate.accepts(authenticated: false, pairingState: .paired, storedPairingSession: stored))
        }
    }

    @Test func noOtherPairingStateAcceptsIt() {
        // Pending (a scanned code), unpaired, an expired attempt, repair needed and already revoked: nothing to forget.
        for state in PairingState.allCases where state != .paired {
            #expect(!PeerRevokeGate.accepts(authenticated: true, pairingState: state, storedPairingSession: true), "\(state)")
        }
    }
}
