import Foundation
import Testing
@testable import SimCompanionProtocol

// NV1 golden vectors (Python reference) and properties from NEGOTIATION.md §5.

private func loadNegotiationCases() -> [[String: Any]] {
    guard let root = try? loadJSON("packages/test-vectors/negotiation/negotiation-v1.json"),
          let cases = root["cases"] as? [[String: Any]] else { return [] }
    return cases
}

private func u32(_ o: [String: Any], _ k: String) -> UInt32 {
    UInt32((o[k] as! NSNumber).uint64Value)
}

private func offer(_ o: [String: Any]) -> NegotiationOffer {
    NegotiationOffer(role: (o["role"] as! NSNumber).intValue,
                     minProtocolMajor: u32(o, "min_protocol_major"),
                     maxProtocolMajor: u32(o, "max_protocol_major"),
                     maxProtocolMinor: u32(o, "max_protocol_minor"),
                     maxRecordBytes: u32(o, "max_record_bytes"))
}

private func expected(_ e: [String: Any]) -> NegotiationOutcome {
    switch e["result"] as! String {
    case "AGREED":
        return .agreed(major: u32(e, "major"), minor: u32(e, "minor"),
                       sendMaxRecordBytes: u32(e, "send_max_record_bytes"),
                       receiveMaxRecordBytes: u32(e, "receive_max_record_bytes"))
    default:
        return .rejected(NegotiationRejection(rawValue: e["reason"] as! String)!)
    }
}

struct NegotiationCase: CustomTestStringConvertible, Sendable {
    let index: Int
    let id: String
    var testDescription: String { id }
}

private func negotiationCases() -> [NegotiationCase] {
    loadNegotiationCases().enumerated().map { NegotiationCase(index: $0.offset, id: $0.element["id"] as! String) }
}

/// Deterministic generator (SplitMix64) so the property test is reproducible on every platform.
private struct SplitMix64 {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func int(_ range: Range<Int>) -> Int { range.lowerBound + Int(next() % UInt64(range.count)) }
}

@Suite struct NegotiationTests {
    @Test func vectorFileHasFullSet() {
        #expect(negotiationCases().count >= 25)
    }

    @Test(arguments: negotiationCases())
    func vector(_ nc: NegotiationCase) {
        let c = loadNegotiationCases()[nc.index]
        let local = offer(c["local"] as! [String: Any])
        let peer = offer(c["peer"] as! [String: Any])
        #expect(VersionNegotiation.negotiate(local: local, peer: peer) == expected(c["expect"] as! [String: Any]))
        #expect(VersionNegotiation.negotiate(local: peer, peer: local) == expected(c["expect_swapped"] as! [String: Any]))
    }

    @Test func everyRejectionHasAVector() {
        var seen = Set<String>()
        for c in loadNegotiationCases() {
            for k in ["expect", "expect_swapped"] {
                if let r = (c[k] as! [String: Any])["reason"] as? String { seen.insert(r) }
            }
        }
        #expect(seen == Set(NegotiationRejection.allCases.map(\.rawValue)))
    }

    @Test func rejectionNamesMatchConstants() throws {
        let c = try loadJSON("packages/protocol/constants.json")
        #expect((c["negotiation_rejections"] as! [String]) == NegotiationRejection.allCases.map(\.rawValue))
        #expect((c["protocol"] as! [String: Any])["min_supported_major"] as? Int == ProtocolVersion.minSupportedMajor)
    }

    @Test func offerFromHelloKeepsUnsignedValues() {
        var h = SCv1_Hello()
        h.role = .iosCompanion
        h.minProtocolMajor = 1
        h.maxProtocolMajor = .max
        h.maxProtocolMinor = .max
        h.appVersion = "ignored"
        h.maxRecordBytes = UInt32(ProtocolLimits.maxRecordBytes)
        #expect(NegotiationOffer(hello: h) == NegotiationOffer(role: 2, minProtocolMajor: 1, maxProtocolMajor: .max,
                                                             maxProtocolMinor: .max,
                                                             maxRecordBytes: UInt32(ProtocolLimits.maxRecordBytes)))
    }

    @Test func currentBuildPairAgrees() {
        let out = VersionNegotiation.negotiate(
            local: .currentBuild(role: NegotiationOffer.roleIOSCompanion),
            peer: .currentBuild(role: NegotiationOffer.roleAndroidGateway, maxRecordBytes: ProtocolLimits.minPeerMaxRecordBytes))
        #expect(out == .agreed(major: UInt32(ProtocolVersion.major), minor: UInt32(ProtocolVersion.minor),
                               sendMaxRecordBytes: UInt32(ProtocolLimits.minPeerMaxRecordBytes),
                               receiveMaxRecordBytes: UInt32(ProtocolLimits.maxRecordBytes)))
    }

    @Test func symmetryAndBoundsOnRandomOffers() {
        var r = SplitMix64(state: 20_261_204)
        func major() -> UInt32 {
            switch r.int(0..<10) {
            case 0: return 0
            case 1: return .max
            default: return UInt32(r.int(1..<5))
            }
        }
        func randomOffer(role: Int) -> NegotiationOffer {
            let a = major()
            let b = r.int(0..<8) == 0 ? major() : a &+ UInt32(r.int(0..<3))
            let rec: Int
            switch r.int(0..<6) {
            case 0: rec = ProtocolLimits.minPeerMaxRecordBytes - 1
            case 1: rec = ProtocolLimits.maxRecordBytes + 1
            case 2: rec = ProtocolLimits.minPeerMaxRecordBytes
            default: rec = r.int(ProtocolLimits.minPeerMaxRecordBytes..<(ProtocolLimits.maxRecordBytes + 1))
            }
            return NegotiationOffer(role: role, minProtocolMajor: a, maxProtocolMajor: b,
                                    maxProtocolMinor: UInt32(r.int(0..<6)), maxRecordBytes: UInt32(rec))
        }
        var agreed = 0
        var seen = Set<NegotiationRejection>()
        for _ in 0..<20_000 {
            let localRole = r.int(1..<3)
            let peerRole: Int
            switch r.int(0..<10) {
            case 0: peerRole = localRole
            case 1: peerRole = r.int(0..<2) == 0 ? 0 : 3
            default: peerRole = 3 - localRole
            }
            let l = randomOffer(role: localRole)
            let p = randomOffer(role: peerRole)
            let ab = VersionNegotiation.negotiate(local: l, peer: p)
            let ba = VersionNegotiation.negotiate(local: p, peer: l)
            switch (ab, ba) {
            case let (.agreed(m1, n1, s1, r1), .agreed(m2, n2, s2, r2)):
                agreed += 1
                #expect(m1 == m2 && n1 == n2 && s1 == r2 && r1 == s2)
                #expect(m1 >= max(l.minProtocolMajor, p.minProtocolMajor) && m1 <= min(l.maxProtocolMajor, p.maxProtocolMajor))
                for o in [l, p] where o.maxProtocolMajor == m1 { #expect(n1 <= o.maxProtocolMinor) }
            case let (.rejected(x), .rejected(y)):
                seen.insert(x)
                switch x {
                case .peerTooOld: #expect(y == .localTooOld)
                case .localTooOld: #expect(y == .peerTooOld)
                case .roleConflict: #expect(y == .roleConflict)
                default: break
                }
            default:
                Issue.record("asymmetric outcome: \(ab) vs \(ba)")
            }
        }
        #expect(agreed > 1_500)
        #expect(seen == Set(NegotiationRejection.allCases))
    }
}
