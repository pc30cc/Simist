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

    @Test func theHappyPathPersistsOnlyWhenTheUserConfirms() {
        let f = PairingFlow()
        #expect(f.on(.begin) == PairingFlow.Transition(from: .unpaired, to: .pendingLocalConsent, actions: []))
        let c = f.on(.keyConfirmed(code: "004217"))
        #expect(c?.to == .verifyingPeer && c?.actions == [])
        #expect(f.code == "004217")
        #expect(f.on(.userConfirmed)?.actions == [.persistPeer])
        #expect(f.state == .paired)
        #expect(f.code == nil)
    }

    @Test func rejectingCancellingOrTimingOutTheCodeForgetsThePeerAndClosesTheSession() {
        for (e, to) in [(PairingEvent.userRejected, PairingState.unpaired), (.cancel, .unpaired), (.attemptExpired, .expiredPairingAttempt)] {
            let f = PairingFlow()
            f.on(.begin)
            f.on(.keyConfirmed(code: "123456"))
            let t = f.on(e)
            #expect(t?.to == to, "\(e)")
            #expect(t?.actions == [.forgetPeer, .closeSession], "\(e)")
            #expect(f.code == nil)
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
        #expect(f.on(.unpair)?.actions == [.forgetPeer, .closeSession])
        #expect(f.state == .revoked)
        #expect(f.on(.begin)?.to == .pendingLocalConsent)
    }

    @Test func lostKeysRequireARepairThatStartsFromAClearedStore() {
        let f = PairingFlow(.paired)
        #expect(f.on(.trustUnreadable)?.actions == [.clearTrust])
        #expect(f.state == .repairRequired)
        #expect(f.on(.begin)?.to == .pendingLocalConsent)
    }

    @Test func eventsThatDoNotApplyChangeNothing() {
        let refused: [(PairingState, [PairingEvent])] = [
            (.unpaired, [.keyConfirmed(code: "123456"), .userConfirmed, .userRejected, .unpair, .cancel, .attemptExpired]),
            (.pendingLocalConsent, [.begin, .userConfirmed, .userRejected, .unpair, .trustUnreadable,
                                    .keyConfirmed(code: "12345"), .keyConfirmed(code: "1234567"), .keyConfirmed(code: "12a456"),
                                    .keyConfirmed(code: "١٢٣٤٥٦")]),
            (.verifyingPeer, [.begin, .keyConfirmed(code: "123456"), .trustUnreadable]),
            (.paired, [.begin, .keyConfirmed(code: "123456"), .userConfirmed, .cancel, .attemptExpired]),
            (.revoked, [.unpair, .userConfirmed, .trustUnreadable]),
        ]
        for (s, events) in refused {
            for e in events {
                let f: PairingFlow
                if s == .verifyingPeer {
                    f = PairingFlow()
                    f.on(.begin)
                    f.on(.keyConfirmed(code: "123456"))
                } else {
                    f = PairingFlow(s)
                }
                let before = (f.state, f.code)
                #expect(f.on(e) == nil, "\(s) + \(e)")
                #expect(f.state == before.0 && f.code == before.1, "\(s) + \(e)")
            }
        }
    }

    @Test func everyStateIsReachable() {
        var seen: Set<PairingState> = [.unpaired]
        let f = PairingFlow()
        for e in [PairingEvent.begin, .attemptExpired, .begin, .keyConfirmed(code: "999999"), .userConfirmed, .trustUnreadable, .unpair] {
            if let t = f.on(e) { seen.insert(t.to) }
        }
        #expect(seen == Set(PairingState.allCases))
    }
}
