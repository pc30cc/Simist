// The Rust secure-session core through its Swift binding (UniFFI), on the Mac with the macOS slice
// built with `vector-testing` (ADR-0005 checklist items 5 and 7; spike, PROPOSED).
import Foundation
import XCTest
@testable import SimCompanionSecure

final class SecureSessionBindingTests: XCTestCase {
    private func hex(_ s: String) -> Data {
        var out = Data()
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2)
            out.append(UInt8(s[i..<j], radix: 16)!)
            i = j
        }
        return out
    }

    private func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }

    private struct Vector {
        let raw: [String: Any]
        func str(_ k: String) -> String { raw[k] as! String }
        func optStr(_ k: String) -> String? { raw[k] as? String }
        func psk(_ k: String) -> String? { (raw[k] as? [String])?.first }
        var messages: [[String: String]] { raw["messages"] as! [[String: String]] }
    }

    private func vectors() throws -> [Vector] {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("tests/vectors/cacophony-subset.json")
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        return (root["vectors"] as! [[String: Any]]).map(Vector.init)
    }

    private let psk = Data((0..<32).map { UInt8(truncatingIfNeeded: $0 * 37 + 11) }) // synthetic test PSK
    private let prologue = Data("simcompanion test prologue v0".utf8)

    func testLibraryIsTheVectorTestingHostBuild() {
        XCTAssertTrue(vectorTestingEnabled(), "swift test needs the macOS slice built with vector-testing")
        XCTAssertEqual(pairingPattern(), "Noise_XKpsk3_25519_ChaChaPoly_SHA256")
        XCTAssertEqual(reconnectPattern(), "Noise_KK_25519_ChaChaPoly_SHA256")
        XCTAssertEqual(maxPayloadLen(), 65_535 - 16)
    }

    func testPublishedVectorsReplayThroughTheSwiftBinding() throws {
        var names: [String] = []
        var count = 0
        for v in try vectors() {
            let name = v.str("protocol_name")
            names.append(name)
            let initiator = try vectorTestingHandshake(
                pattern: name, initiator: true, localPrivate: hex(v.str("init_static")),
                remotePublic: v.optStr("init_remote_static").map(hex), psk: v.psk("init_psks").map(hex),
                prologue: hex(v.str("init_prologue")), ephemeralPrivate: hex(v.str("init_ephemeral")))
            let responder = try vectorTestingHandshake(
                pattern: name, initiator: false, localPrivate: hex(v.str("resp_static")),
                remotePublic: v.optStr("resp_remote_static").map(hex), psk: v.psk("resp_psks").map(hex),
                prologue: hex(v.str("resp_prologue")), ephemeralPrivate: hex(v.str("resp_ephemeral")))
            let msgs = v.messages
            var i = 0
            while !initiator.isFinished() {
                let (s, r) = i % 2 == 0 ? (initiator, responder) : (responder, initiator)
                let wire = try s.writeMessage(payload: hex(msgs[i]["payload"]!))
                XCTAssertEqual(hex(wire), msgs[i]["ciphertext"], "\(name) handshake message \(i)")
                XCTAssertEqual(try r.readMessage(message: wire), hex(msgs[i]["payload"]!))
                i += 1
            }
            XCTAssertEqual(initiator.handshakeHash().map(hex), v.str("handshake_hash"), "\(name) handshake hash")
            XCTAssertEqual(initiator.handshakeHash(), responder.handshakeHash())
            let si = try initiator.intoSession()
            let sr = try responder.intoSession()
            for j in i..<msgs.count {
                let (s, r) = j % 2 == 0 ? (si, sr) : (sr, si)
                let wire = try s.seal(plaintext: hex(msgs[j]["payload"]!))
                XCTAssertEqual(hex(wire), msgs[j]["ciphertext"], "\(name) transport message \(j)")
                XCTAssertEqual(try r.open(ciphertext: wire), hex(msgs[j]["payload"]!))
            }
            count += msgs.count
        }
        XCTAssertEqual(names.sorted(), ["Noise_KK_25519_ChaChaPoly_SHA256", "Noise_XKpsk3_25519_ChaChaPoly_SHA256"])
        XCTAssertEqual(count, 12)
    }

    private func pair() throws -> (c: NoiseHandshake, g: NoiseHandshake, gateway: StaticKeypair, companion: StaticKeypair) {
        let gateway = try generateStaticKeypair()
        let companion = try generateStaticKeypair()
        let c = try NoiseHandshake.pairingInitiator(
            localPrivate: companion.privateKey, gatewayPublic: gateway.publicKey, psk: psk, prologue: prologue)
        let g = try NoiseHandshake.pairingResponder(localPrivate: gateway.privateKey, psk: psk, prologue: prologue)
        _ = try g.readMessage(message: c.writeMessage(payload: Data()))
        _ = try c.readMessage(message: g.writeMessage(payload: Data()))
        let hello = Data("hello gateway".utf8)
        XCTAssertEqual(try g.readMessage(message: c.writeMessage(payload: hello)), hello)
        return (c, g, gateway, companion)
    }

    func testPairingThenReconnectThroughTheBinding() throws {
        let p = try pair()
        XCTAssertTrue(p.c.isFinished() && p.g.isFinished())
        XCTAssertEqual(p.g.peerStatic(), p.companion.publicKey, "the gateway learns the companion's key")
        let cs = try p.c.intoSession()
        let gs = try p.g.intoSession()
        for n in 0..<20 {
            let rec = Data((0..<(n * 100 + 1)).map { UInt8(truncatingIfNeeded: $0 ^ n) })
            XCTAssertEqual(try gs.open(ciphertext: cs.seal(plaintext: rec)), rec)
            XCTAssertEqual(try cs.open(ciphertext: gs.seal(plaintext: rec)), rec)
        }
        let c2 = try NoiseHandshake.reconnect(
            initiator: true, localPrivate: p.companion.privateKey, peerPublic: p.gateway.publicKey, prologue: prologue)
        let g2 = try NoiseHandshake.reconnect(
            initiator: false, localPrivate: p.gateway.privateKey, peerPublic: p.companion.publicKey, prologue: prologue)
        _ = try g2.readMessage(message: c2.writeMessage(payload: Data()))
        _ = try c2.readMessage(message: g2.writeMessage(payload: Data()))
        let msg = Data("after reconnect".utf8)
        XCTAssertEqual(try g2.intoSession().open(ciphertext: c2.intoSession().seal(plaintext: msg)), msg)
    }

    private func assertError(_ expected: SecureError, _ body: () throws -> Void, line: UInt = #line) {
        XCTAssertThrowsError(try body(), line: line) { XCTAssertEqual($0 as? SecureError, expected, line: line) }
    }

    func testErrorsArriveAsSecureErrorAndPoisonTheObject() throws {
        let gateway = try generateStaticKeypair()
        let companion = try generateStaticKeypair()
        var wrongPsk = psk
        wrongPsk[0] ^= 1
        let c = try NoiseHandshake.pairingInitiator(
            localPrivate: companion.privateKey, gatewayPublic: gateway.publicKey, psk: wrongPsk, prologue: prologue)
        let g = try NoiseHandshake.pairingResponder(localPrivate: gateway.privateKey, psk: psk, prologue: prologue)
        _ = try g.readMessage(message: c.writeMessage(payload: Data()))
        _ = try c.readMessage(message: g.writeMessage(payload: Data()))
        let m3 = try c.writeMessage(payload: Data())
        assertError(.Rejected) { _ = try g.readMessage(message: m3) }
        XCTAssertTrue(g.isPoisoned())
        assertError(.Poisoned) { _ = try g.readMessage(message: m3) }
        assertError(.Poisoned) { _ = try g.intoSession() }

        assertError(.InvalidKey) { _ = try NoiseHandshake.pairingResponder(localPrivate: Data(count: 31), psk: self.psk, prologue: self.prologue) }
        assertError(.InvalidKey) { _ = try NoiseHandshake.pairingResponder(localPrivate: gateway.privateKey, psk: Data(count: 16), prologue: self.prologue) }
        let early = try NoiseHandshake.pairingResponder(localPrivate: gateway.privateKey, psk: psk, prologue: prologue)
        assertError(.OutOfTurn) { _ = try early.writeMessage(payload: Data()) }
    }

    func testRecordsAreFailClosedAndASpentHandshakeIsRefused() throws {
        let p = try pair()
        let cs = try p.c.intoSession()
        let gs = try p.g.intoSession()
        XCTAssertTrue(p.c.isPoisoned(), "the handshake object is spent after intoSession")
        assertError(.Poisoned) { _ = try p.c.writeMessage(payload: Data()) }
        let r1 = try cs.seal(plaintext: Data("record 1".utf8))
        let r2 = try cs.seal(plaintext: Data("record 2".utf8))
        assertError(.Rejected) { _ = try gs.open(ciphertext: r2) } // out of order
        XCTAssertTrue(gs.isPoisoned())
        assertError(.Poisoned) { _ = try gs.open(ciphertext: r1) }
        assertError(.TooLarge) { _ = try cs.seal(plaintext: Data(count: Int(maxPayloadLen()) + 1)) }
        XCTAssertFalse(cs.isPoisoned(), "an oversized record is refused without using a nonce")
    }

    func testEveryBitFlipOfMessage3IsRejectedThroughTheBinding() throws {
        let gateway = try generateStaticKeypair()
        let companion = try generateStaticKeypair()
        let ce = Data(repeating: 7, count: 32)
        let ge = Data(repeating: 9, count: 32)
        func fresh() throws -> (NoiseHandshake, NoiseHandshake) {
            (try vectorTestingHandshake(pattern: pairingPattern(), initiator: true, localPrivate: companion.privateKey,
                                        remotePublic: gateway.publicKey, psk: psk, prologue: prologue, ephemeralPrivate: ce),
             try vectorTestingHandshake(pattern: pairingPattern(), initiator: false, localPrivate: gateway.privateKey,
                                        remotePublic: nil, psk: psk, prologue: prologue, ephemeralPrivate: ge))
        }
        let (c0, g0) = try fresh()
        let m1 = try c0.writeMessage(payload: Data()); _ = try g0.readMessage(message: m1)
        let m2 = try g0.writeMessage(payload: Data()); _ = try c0.readMessage(message: m2)
        let payload = Data("payload".utf8)
        let m3 = try c0.writeMessage(payload: payload)
        var checked = 0
        for byte in 0..<m3.count {
            for bit in 0..<8 {
                let (c, g) = try fresh()
                XCTAssertEqual(try c.writeMessage(payload: Data()), m1); _ = try g.readMessage(message: m1)
                XCTAssertEqual(try g.writeMessage(payload: Data()), m2); _ = try c.readMessage(message: m2)
                var bad = m3
                bad[bad.startIndex + byte] ^= UInt8(1 << bit)
                XCTAssertThrowsError(try g.readMessage(message: bad))
                XCTAssertTrue(g.isPoisoned())
                checked += 1
            }
        }
        // XKpsk3 message 3: encrypted static key (32 + 16 tag) + payload (7 + 16 tag).
        XCTAssertEqual(checked, (32 + 16 + 7 + 16) * 8)
        XCTAssertEqual(try g0.readMessage(message: m3), payload, "the unmodified message still completes")
        XCTAssertTrue(g0.isFinished())
    }
}
