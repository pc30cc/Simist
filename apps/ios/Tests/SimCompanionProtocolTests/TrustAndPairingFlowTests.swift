import Foundation
import Testing
@testable import SimCompanionProtocol

// TrustRecord (PAIRING.md section 8) and PairingFlow (ADR-0007 decision 8); mirrors TrustAndPairingFlowTest.kt.
// Keys are synthetic.

private func key(_ seed: Int) -> [UInt8] { (0..<32).map { UInt8(truncatingIfNeeded: seed + $0) } }

@Suite struct TrustAndPairingFlowTests {
    let priv = key(1)
    let pub = key(40)
    let peer = key(90)

    @Test func aRecordRoundTripsWithAndWithoutAPeer() throws {
        for p in [nil, peer] {
            let r = try #require(TrustRecord(role: .gateway, localPrivate: priv, localPublic: pub, peerPublic: p))
            let b = r.encode()
            #expect(b.count == (p == nil ? 67 : 99))
            #expect(Array(b.prefix(3)) == [1, 1, p == nil ? 0 : 1])
            let back = try #require(TrustRecord.decode(b))
            #expect(back.role == .gateway)
            #expect(back.localPrivate == priv)
            #expect(back.localPublic == pub)
            #expect(back.peerPublic == p)
        }
    }

    @Test func decodingIsFailClosed() throws {
        let good = try #require(TrustRecord(role: .companion, localPrivate: priv, localPublic: pub, peerPublic: peer)).encode()
        func with(_ f: (inout [UInt8]) -> Void) -> [UInt8] { var b = good; f(&b); return b }
        let bad: [[UInt8]] = [
            [], Array(good.prefix(2)), Array(good.prefix(98)), good + [0],
            with { $0[0] = 2 }, with { $0[0] = 0 }, with { $0[1] = 0 }, with { $0[1] = 3 },
            with { $0[2] = 0 }, with { $0[2] = 3 }, with { $0[2] = 0x81 },
            with { for i in 3..<35 { $0[i] = 0 } }, with { for i in 35..<67 { $0[i] = 0 } }, with { for i in 67..<99 { $0[i] = 0 } },
            { var b = Array(good.prefix(67)); b[2] = 1; return b }(),
            // An unpinned record whose only fault is a reserved flag bit: refused on the flags, not on the length.
            { var b = Array(good.prefix(67)); b[2] = 2; return b }(),
            { var b = Array(good.prefix(67)); b[2] = 0x80; return b }(),
        ]
        for (i, b) in bad.enumerated() { #expect(TrustRecord.decode(b) == nil, "case \(i)") }
    }

    @Test func aRecordRefusesBadKeysAndHidesThemInItsDescription() throws {
        #expect(TrustRecord(role: .gateway, localPrivate: Array(priv.prefix(31)), localPublic: pub) == nil)
        #expect(TrustRecord(role: .gateway, localPrivate: [UInt8](repeating: 0, count: 32), localPublic: pub) == nil)
        #expect(TrustRecord(role: .gateway, localPrivate: priv, localPublic: pub, peerPublic: [UInt8](repeating: 0, count: 32)) == nil)
        let r = try #require(TrustRecord(role: .gateway, localPrivate: priv, localPublic: pub, peerPublic: peer))
        #expect(r.description == "TrustRecord(role=gateway, peer=true)")
        r.erase()
        #expect(r.localPrivate == [UInt8](repeating: 0, count: 32))
    }

    @Test func withPeerSetsOrClearsThePin() throws {
        let r = try #require(TrustRecord(role: .companion, localPrivate: priv, localPublic: pub))
        #expect(r.withPeer(peer)?.peerPublic == peer)
        #expect(r.withPeer(peer)?.withPeer(nil)?.peerPublic == nil)
    }

    @Test func keyConfirmationPairsAndPersistsWithoutAnyUserStep() {
        // ADR-0007 rev 2 (owner, 2026-12-04): no code comparison; key confirmation is the commit point.
        let f = PairingFlow()
        #expect(f.on(.begin) == PairingFlow.Transition(from: .unpaired, to: .pendingLocalConsent, actions: []))
        #expect(f.on(.keyConfirmed) == PairingFlow.Transition(from: .pendingLocalConsent, to: .paired,
                                                              actions: [.eraseAttempt, .persistPeer]))
        #expect(f.state == .paired)
    }

    @Test func nothingIsPersistedBeforeKeyConfirmation() {
        for e in [PairingEvent.cancel, .attemptExpired] {
            let f = PairingFlow()
            f.on(.begin)
            let t = f.on(e)
            #expect(t != nil && t?.actions.contains(.persistPeer) == false, "\(e)")
            #expect(f.on(.keyConfirmed) == nil, "a key confirmation after \(e) pairs nothing")
        }
    }

    @Test func anAttemptThatEndsBeforeKeyConfirmationErasesItsPsk() {
        for (e, to) in [(PairingEvent.cancel, PairingState.unpaired), (.attemptExpired, .expiredPairingAttempt)] {
            let f = PairingFlow()
            f.on(.begin)
            #expect(f.on(e) == PairingFlow.Transition(from: .pendingLocalConsent, to: to, actions: [.eraseAttempt]))
        }
    }

    @Test func aPairedPhoneMustUnpairBeforePairingAgain() {
        let f = PairingFlow(.paired)
        #expect(f.on(.begin) == nil)
        #expect(f.on(.unpair)?.actions == [.sendRevoke, .forgetPeer, .closeSession])
        #expect(f.state == .revoked)
        #expect(f.on(.begin)?.to == .pendingLocalConsent)
    }

    // ADR-0007 decision 10 amendment (PROPOSED): Unpair while PAIRED tells the peer with an authenticated Revoke first.

    @Test func pairedUnpairSendsRevokeFirst() {
        let f = PairingFlow(.paired)
        #expect(f.on(.unpair) == PairingFlow.Transition(from: .paired, to: .revoked,
                                                        actions: [.sendRevoke, .forgetPeer, .closeSession]))
    }

    @Test func repairRequiredUnpairSendsNoRevoke() {
        // The keys are lost: no session of this pairing can be authenticated, so there is nobody to tell.
        let f = PairingFlow(.repairRequired)
        #expect(f.on(.unpair) == PairingFlow.Transition(from: .repairRequired, to: .revoked,
                                                        actions: [.forgetPeer, .closeSession]))
    }

    @Test func peerRevokedFromPairedForgetsThePeerAndClosesTheSession() {
        let f = PairingFlow(.paired)
        let t = f.on(.peerRevoked)
        // The pin goes and the session closes; no Revoke back, and the stored record (this phone's own key) stays.
        #expect(t == PairingFlow.Transition(from: .paired, to: .revoked, actions: [.forgetPeer, .closeSession]))
        #expect(t?.actions.contains(.clearTrust) == false)
        #expect(t?.actions.contains(.sendRevoke) == false)
        // A new pairing needs a new QR, as after a local Unpair.
        #expect(f.on(.begin)?.to == .pendingLocalConsent)
    }

    @Test func peerRevokedIsRefusedOutsidePaired() {
        for s in PairingState.allCases where s != .paired {
            let f = PairingFlow(s)
            #expect(f.on(.peerRevoked) == nil, "\(s)")
            #expect(f.state == s, "\(s)")
        }
    }

    @Test func lostKeysRequireARepairThatStartsFromAClearedStore() {
        let f = PairingFlow(.paired)
        #expect(f.on(.trustUnreadable)?.actions == [.clearTrust])
        #expect(f.state == .repairRequired)
        #expect(f.on(.begin)?.to == .pendingLocalConsent)
    }

    @Test func eventsThatDoNotApplyChangeNothing() {
        let refused: [(PairingState, [PairingEvent])] = [
            (.unpaired, [.keyConfirmed, .unpair, .cancel, .attemptExpired, .peerRevoked]),
            (.pendingLocalConsent, [.begin, .unpair, .trustUnreadable, .peerRevoked]),
            (.paired, [.begin, .keyConfirmed, .cancel, .attemptExpired]),
            (.expiredPairingAttempt, [.keyConfirmed, .unpair, .cancel, .attemptExpired, .trustUnreadable, .peerRevoked]),
            (.repairRequired, [.keyConfirmed, .cancel, .attemptExpired, .trustUnreadable, .peerRevoked]),
            (.revoked, [.keyConfirmed, .unpair, .trustUnreadable, .peerRevoked, .cancel, .attemptExpired]),
        ]
        for (s, events) in refused {
            for e in events {
                let f = PairingFlow(s)
                #expect(f.on(e) == nil, "\(s) + \(e)")
                #expect(f.state == s, "\(s) + \(e)")
            }
        }
        // Totality: every (state, event) pair is either refused above or a transition.
        let all: [PairingEvent] = [.begin, .attemptExpired, .cancel, .keyConfirmed, .unpair, .trustUnreadable, .peerRevoked]
        for s in PairingState.allCases {
            let refusedHere = refused.first { $0.0 == s }?.1 ?? []
            for e in all where !refusedHere.contains(e) {
                #expect(PairingFlow(s).on(e) != nil, "\(s) + \(e) is neither refused nor a transition")
            }
        }
    }

    @Test func everyStateIsReachable() {
        var seen: Set<PairingState> = [.unpaired]
        let f = PairingFlow()
        for e in [PairingEvent.begin, .attemptExpired, .begin, .keyConfirmed, .trustUnreadable, .unpair] {
            if let t = f.on(e) { seen.insert(t.to) }
        }
        #expect(seen == Set(PairingState.allCases))
    }
}
