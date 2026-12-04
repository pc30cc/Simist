import Foundation
import Testing
@testable import SimCompanionProtocol

// PB1 golden vectors (Python reference) and the window and attempt rules of PAIRING.md sections 3–4
// (mirrors PairingBootstrapTest.kt).

private func pairingVectors() throws -> [String: Any] {
    try loadJSON("packages/test-vectors/pairing/pairing-v1.json")
}

private func hex(_ s: String) -> [UInt8] {
    var out: [UInt8] = []
    var i = s.startIndex
    while i < s.endIndex {
        let j = s.index(i, offsetBy: 2)
        out.append(UInt8(s[i..<j], radix: 16)!)
        i = j
    }
    return out
}

private func cases(_ root: [String: Any], _ key: String) -> [[String: Any]] {
    root[key] as? [[String: Any]] ?? []
}

@Suite struct PairingBootstrapTests {
    @Test func constantsMatchConstantsJson() throws {
        let c = try #require(try loadJSON("packages/protocol/constants.json")["pairing"] as? [String: Any])
        #expect(c["text_prefix"] as? String == PairingConstants.textPrefix)
        #expect((c["format"] as? NSNumber)?.intValue == Int(PairingConstants.format))
        #expect((c["payload_bytes"] as? NSNumber)?.intValue == PairingConstants.payloadBytes)
        #expect((c["attempt_id_bytes"] as? NSNumber)?.intValue == PairingConstants.attemptIdBytes)
        #expect((c["key_bytes"] as? NSNumber)?.intValue == PairingConstants.keyBytes)
        #expect((c["psk_bytes"] as? NSNumber)?.intValue == PairingConstants.pskBytes)
        #expect((c["max_text_chars"] as? NSNumber)?.intValue == PairingConstants.maxTextChars)
        #expect((c["window_ms"] as? NSNumber)?.int64Value == PairingConstants.windowMs)
        #expect((c["max_failures"] as? NSNumber)?.intValue == PairingConstants.maxFailures)
        #expect(c["prologue_marker"] as? String == PairingConstants.prologueMarker)
        #expect((c["confirmation_code_digits"] as? NSNumber)?.intValue == PairingConstants.confirmationCodeDigits)
        #expect(c["rejections"] as? [String] == PairingRejection.allCases.map(\.rawValue))
    }

    @Test func encodeVectors() throws {
        let all = cases(try pairingVectors(), "encode")
        #expect(all.count == 3)
        for c in all {
            let b = try #require(PairingBootstrap(attemptId: hex(c["attempt_id"] as! String),
                                                  gatewayStaticPublic: hex(c["gateway_static_public"] as! String),
                                                  psk: hex(c["psk"] as! String)))
            #expect(b.encode() == c["text"] as? String, "\(c["id"]!)")
            #expect(NoiseLinkAuthenticator.prologue(.pairing, binding: b.binding()) == hex(c["prologue"] as! String))
        }
    }

    @Test func decodeVectors() throws {
        let all = cases(try pairingVectors(), "decode")
        #expect(all.count == 31)
        var reasons = Set<String>()
        for c in all {
            let id = c["id"] as! String
            let e = c["expect"] as! [String: Any]
            let r = PairingBootstrap.decode(c["text"] as! String)
            if e["result"] as? String == "OK" {
                let b = try #require(r.bootstrap, "\(id): \(r)")
                #expect(b.attemptId == hex(e["attempt_id"] as! String), "\(id)")
                #expect(b.gatewayStaticPublic == hex(e["gateway_static_public"] as! String), "\(id)")
                #expect(b.psk == hex(e["psk"] as! String), "\(id)")
                #expect(NoiseLinkAuthenticator.prologue(.pairing, binding: b.binding()) == hex(e["prologue"] as! String))
                #expect(b.encode() == c["text"] as? String, "\(id): canonical")
            } else {
                let reason = e["reason"] as! String
                reasons.insert(reason)
                #expect(r.rejection?.rawValue == reason, "\(id): \(r)")
            }
        }
        #expect(reasons == Set(PairingRejection.allCases.map(\.rawValue)), "every rejection has a vector")
    }

    @Test func confirmationCodeVectors() throws {
        let all = cases(try pairingVectors(), "confirmation_code")
        #expect(all.count == 7)
        for c in all {
            #expect(PairingBootstrap.confirmationCode(handshakeHash: hex(c["handshake_hash"] as! String)) == c["code"] as? String,
                    "\(c["id"]!)")
        }
        #expect(PairingBootstrap.confirmationCode(handshakeHash: [UInt8](repeating: 1, count: 20)) == nil)
    }

    @Test func randomPayloadsRoundTrip() throws {
        var g = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            let attempt = (0..<8).map { _ in UInt8.random(in: 0...255, using: &g) }
            var key = (0..<32).map { _ in UInt8.random(in: 0...255, using: &g) }
            key[0] = 1
            var psk = (0..<32).map { _ in UInt8.random(in: 0...255, using: &g) }
            psk[31] = 1
            let text = try #require(PairingBootstrap(attemptId: attempt, gatewayStaticPublic: key, psk: psk)).encode()
            #expect(text.count == 124)
            let b = try #require(PairingBootstrap.decode(text).bootstrap)
            #expect(b.attemptId == attempt && b.gatewayStaticPublic == key && b.psk == psk)
        }
    }

    @Test func noSingleCharacterChangeOfAValidTextDecodesToTheSamePayload() throws {
        let text = Array(try #require(cases(try pairingVectors(), "encode").first?["text"] as? String))
        let original = try #require(PairingBootstrap.decode(String(text)).bootstrap).payload()
        for i in PairingConstants.textPrefix.count..<text.count {
            for c in "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567" where c != text[i] {
                var changed = text
                changed[i] = c
                if let b = PairingBootstrap.decode(String(changed)).bootstrap {
                    #expect(b.payload() != original, "position \(i)")
                }
            }
        }
    }

    @Test func descriptionNeverShowsThePsk() throws {
        let b = try #require(PairingBootstrap(attemptId: [UInt8](repeating: 1, count: 8),
                                              gatewayStaticPublic: [UInt8](repeating: 2, count: 32),
                                              psk: [UInt8](repeating: 0x5a, count: 32)))
        #expect(b.description == "PairingBootstrap(format=1)")
        #expect(!"\(PairingDecodeResult.ok(b))".lowercased().contains("5a"))
    }

    @Test func eraseZeroesThePsk() throws {
        let b = try #require(PairingBootstrap(attemptId: [UInt8](repeating: 0, count: 8),
                                              gatewayStaticPublic: [UInt8](repeating: 2, count: 32),
                                              psk: [UInt8](repeating: 3, count: 32)))
        b.erase()
        #expect(b.psk == [UInt8](repeating: 0, count: 32))
        #expect(b.gatewayStaticPublic == [UInt8](repeating: 2, count: 32))
    }

    @Test func thePayloadAndTheQrTextAreUnchangedByTheirZeroing() throws {
        // ADR-0005 item 5: payload() is built in one buffer and encode() zeroes its copy after use.
        let b = try #require(PairingBootstrap(attemptId: [UInt8](repeating: 1, count: 8),
                                              gatewayStaticPublic: [UInt8](repeating: 2, count: 32),
                                              psk: [UInt8](repeating: 3, count: 32)))
        let expected: [UInt8] = [1, 0] + [UInt8](repeating: 1, count: 8) + [UInt8](repeating: 2, count: 32)
            + [UInt8](repeating: 3, count: 32)
        #expect(b.payload() == expected)
        let text = b.encode()
        #expect(b.psk == [UInt8](repeating: 3, count: 32), "encode() zeroes its payload copy, not the PSK")
        #expect(PairingBootstrap.decode(text).bootstrap?.payload() == expected)
    }

    @Test func theInitializerRefusesBadFields() {
        let one = [UInt8](repeating: 1, count: 32)
        #expect(PairingBootstrap(attemptId: [UInt8](repeating: 0, count: 7), gatewayStaticPublic: one, psk: one) == nil)
        #expect(PairingBootstrap(attemptId: [UInt8](repeating: 0, count: 8), gatewayStaticPublic: [UInt8](repeating: 0, count: 32),
                                 psk: one) == nil)
        #expect(PairingBootstrap(attemptId: [UInt8](repeating: 0, count: 8), gatewayStaticPublic: one,
                                 psk: [UInt8](repeating: 0, count: 32)) == nil)
        #expect(PairingBootstrap(attemptId: [UInt8](repeating: 0, count: 8), gatewayStaticPublic: Array(one.prefix(31)),
                                 psk: one) == nil)
    }

    // MARK: Pairing window (gateway)

    private final class Fake {
        var now: Int64 = 1_000
        var next: UInt8 = 1
        func random(_ n: Int) -> [UInt8] {
            (0..<n).map { _ in
                defer { next &+= 1 }
                return next
            }
        }
    }

    private let gatewayKey = [UInt8](repeating: 9, count: 32)

    private func window(_ f: Fake) -> PairingWindow {
        PairingWindow(gatewayStaticPublic: gatewayKey, now: { f.now }, random: { f.random($0) })
    }

    @Test func aWindowGivesItsPayloadUntilItExpires() throws {
        let f = Fake()
        let w = window(f)
        #expect(w.state == .idle && w.bootstrap() == nil)
        let b = try #require(w.open())
        #expect(w.state == .open)
        #expect(b.gatewayStaticPublic == gatewayKey)
        #expect(b.attemptId == (1...8).map { UInt8($0) })
        #expect(w.remainingMs() == PairingConstants.windowMs)
        f.now += PairingConstants.windowMs - 1
        #expect(w.bootstrap() != nil && w.remainingMs() == 1)
        f.now += 1
        #expect(w.bootstrap() == nil, "expired at window_ms")
        #expect(w.state == .expired)
        #expect(b.psk == [UInt8](repeating: 0, count: 32), "the PSK is erased")
        #expect(w.remainingMs() == 0)
    }

    @Test func aWindowIsSingleUse() throws {
        let f = Fake()
        let w = window(f)
        let b = try #require(w.open())
        #expect(w.paired(), "the first PAIRING consumes the open window")
        #expect(w.state == .consumed && w.bootstrap() == nil)
        #expect(b.psk == [UInt8](repeating: 0, count: 32))
        w.handshakeFailed()
        #expect(!w.paired(), "a second PAIRING on a consumed window is refused")
        #expect(w.state == .consumed, "a closed window stays closed")
    }

    @Test func aClosedWindowPairsNothing() throws {
        // A PAIRING whose message 3 opens after the window closed (expired, cancelled, failures, never opened) is refused.
        let cases: [(String, (PairingWindow, Fake) -> Void)] = [
            ("never opened", { _, _ in }),
            ("expired", { w, f in _ = w.open(); f.now += PairingConstants.windowMs }),
            ("cancelled", { w, _ in _ = w.open(); w.cancel() }),
            ("too many failures", { w, _ in _ = w.open(); for _ in 0..<PairingConstants.maxFailures { w.handshakeFailed() } }),
        ]
        for (name, close) in cases {
            let f = Fake()
            let w = window(f)
            close(w, f)
            let before = w.state
            #expect(!w.paired(), "\(name)")
            #expect(w.state == before, "\(name): the state is unchanged")
        }
    }

    @Test func ofConcurrentPairingsOnOneWindowOnlyOneConsumesIt() throws {
        let f = Fake()
        let w = window(f)
        _ = try #require(w.open())
        let wins = Counter()
        DispatchQueue.concurrentPerform(iterations: 8) { _ in if w.paired() { wins.add() } }
        #expect(wins.value == 1)
        #expect(w.state == .consumed)
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func add() { lock.lock(); n += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return n }
    }

    @Test func aWindowClosesAfterMaxFailures() throws {
        let f = Fake()
        let w = window(f)
        _ = try #require(w.open())
        for _ in 0..<(PairingConstants.maxFailures - 1) { w.handshakeFailed() }
        #expect(w.state == .open)
        w.handshakeFailed()
        #expect(w.state == .tooManyFailures && w.bootstrap() == nil)
    }

    @Test func reopeningGivesANewAttemptAndPskAndResetsTheFailures() throws {
        let f = Fake()
        let w = window(f)
        let first = try #require(w.open())
        for _ in 0..<(PairingConstants.maxFailures - 1) { w.handshakeFailed() }
        let second = try #require(w.open())
        #expect(first.psk == [UInt8](repeating: 0, count: 32), "the previous window's PSK is erased")
        #expect(first.attemptId != second.attemptId)
        w.handshakeFailed()
        #expect(w.state == .open, "failures counted per window")
        w.cancel()
        #expect(w.state == .cancelled)
    }

    @Test func aWindowRefusesARandomSourceThatGivesZeros() {
        let w = PairingWindow(gatewayStaticPublic: gatewayKey, now: { 0 }, random: { [UInt8](repeating: 0, count: $0) })
        #expect(w.open() == nil && w.bootstrap() == nil)
    }

    // MARK: Pairing attempt (companion)

    @Test func anAttemptHoldsAScannedPayloadForTheWindowLength() throws {
        let f = Fake()
        let a = PairingAttempt(now: { f.now })
        #expect(a.state == .empty)
        let text = try #require(cases(try pairingVectors(), "encode").first?["text"] as? String)
        #expect(a.scan(text).bootstrap != nil)
        #expect(a.state == .held)
        f.now += PairingConstants.windowMs - 1
        #expect(a.bootstrap() != nil)
        f.now += 1
        #expect(a.bootstrap() == nil && a.state == .expired)
        #expect(a.confirmed() == nil)
    }

    @Test func aRejectedScanHoldsNothingAndKeepsAnEarlierPayload() throws {
        let a = PairingAttempt(now: { 0 })
        #expect(a.scan("hello").rejection == .badPrefix)
        #expect(a.bootstrap() == nil)
        a.scan(try #require(cases(try pairingVectors(), "encode").first?["text"] as? String))
        a.scan("SCPB:")
        #expect(a.bootstrap() != nil, "a bad scan does not drop the payload already held")
    }

    @Test func confirmationErasesThePskAndKeepsTheGatewayKey() throws {
        let a = PairingAttempt(now: { 0 })
        let c = try #require(cases(try pairingVectors(), "encode").first)
        a.scan(c["text"] as! String)
        let held = try #require(a.bootstrap())
        #expect(a.confirmed() == hex(c["gateway_static_public"] as! String))
        #expect(a.state == .confirmed && a.bootstrap() == nil)
        #expect(held.psk == [UInt8](repeating: 0, count: 32))
    }

    @Test func cancellingErasesThePayload() throws {
        let a = PairingAttempt(now: { 0 })
        a.scan(try #require(cases(try pairingVectors(), "encode").first?["text"] as? String))
        let held = try #require(a.bootstrap())
        a.cancel()
        #expect(a.state == .cancelled && a.bootstrap() == nil)
        #expect(held.psk == [UInt8](repeating: 0, count: 32))
    }
}
