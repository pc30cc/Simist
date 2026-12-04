import Foundation
import SwiftProtobuf
import Testing
@testable import SimCompanionProtocol
import SimCompanionWireSemantics

struct EnvelopeCase: CustomTestStringConvertible, Sendable {
    let index: Int
    let name: String
    var testDescription: String { name }
}

func loadRawEnvelopeCases() -> [[String: Any]] {
    guard let root = try? loadJSON("packages/test-vectors/envelope/envelope-v1.json"),
          let cases = root["cases"] as? [[String: Any]] else { return [] }
    return cases
}

/// The same vector file as typed JSON, for semantic comparison of `decoded` expectations.
let envelopeVectorsJSON: JSONValue? = {
    guard let data = try? Data(contentsOf: repoRoot.appendingPathComponent("packages/test-vectors/envelope/envelope-v1.json"))
    else { return nil }
    return try? JSONDecoder().decode(JSONValue.self, from: data)
}()

func loadEnvelopeCases() -> [EnvelopeCase] {
    loadRawEnvelopeCases().enumerated().map { EnvelopeCase(index: $0.offset, name: $0.element["name"] as! String) }
}

func bodyName(_ b: SCv1_Envelope.OneOf_Body) -> String {
    switch b {
    case .hello: "hello"
    case .capabilities: "capabilities"
    case .ready: "ready"
    case .heartbeat: "heartbeat"
    case .close: "close"
    case .revoke: "revoke"
    case .ping: "ping"
    case .pong: "pong"
    case .error: "error"
    case .deviceStatus: "device_status"
    default: CatalogueValidator.name(b) ?? "?"
    }
}

/// Runs every case of packages/test-vectors/envelope/envelope-v1.json (Python reference, EV1).
@Suite struct EnvelopeVectorTests {
    @Test func vectorFileHasFullSet() {
        #expect(loadEnvelopeCases().count >= 114)
    }

    @Test(arguments: loadEnvelopeCases())
    func vector(_ ec: EnvelopeCase) throws {
        let c = loadRawEnvelopeCases()[ec.index]
        let role: SCv1_PeerRole = (c["local_role"] as! String) == "IOS_COMPANION" ? .iosCompanion : .androidGateway
        var r = try EnvelopeReceiver(
            localRole: role,
            sessionID: hexBytes(c["session_id_hex"] as! String),
            initialLastSequence: try #require(UInt64(c["initial_last_sequence"] as! String))
        )
        for (i, step) in (c["steps"] as! [[String: Any]]).enumerated() {
            let payload = hexBytes(step["payload_hex"] as! String)
            let expect = step["expect"] as! [String: Any]
            let verdict = r.accept(arrivalChannel: step["arrival_channel"] as! Int, payload: payload)
            let ctx = Comment(rawValue: "\(ec.name) step \(i): \(verdict)")
            switch expect["outcome"] as! String {
            case "ACCEPT":
                guard case .accepted(let env) = verdict else { Issue.record(ctx); continue }
                #expect(env.body.map(bodyName) == (expect["body"] as! String), ctx)
                // Semantic comparison of parsed values (ENVELOPE.md §3, §10); never re-serialized bytes.
                guard case .array(let cases)? = envelopeVectorsJSON?["cases"],
                      case .array(let steps)? = cases[ec.index]["steps"] else { Issue.record("vector JSON"); continue }
                #expect(WireSemantics.toSemantic(env) == steps[i]["expect"]?["decoded"], ctx)
            case "REJECT_FATAL":
                #expect(verdict == .rejectedFatal(try #require(EnvelopeRejection(rawValue: expect["reason"] as! String))), ctx)
                #expect(r.state == .failed, ctx)
            case "REJECT_MESSAGE":
                guard case .rejectedMessage(let reason, let field, _) = verdict else { Issue.record(ctx); continue }
                #expect(reason.rawValue == (expect["reason"] as! String), ctx)
                #expect(field == (expect["field"] as! String), ctx)
                #expect(r.state == .open, ctx)
            default:
                Issue.record("unknown outcome")
            }
        }
    }
}

@Suite struct EnvelopeReceiverPropertyTests {
    let sid: [UInt8] = (0..<16).map { UInt8(0x40 + $0) }

    func validPing(_ seq: UInt64) throws -> [UInt8] {
        var e = SCv1_Envelope()
        e.protocolMajor = 1
        e.messageID = Data((0..<16).map { UInt8(truncatingIfNeeded: seq &+ UInt64($0)) })
        e.sessionID = Data(sid)
        e.direction = .gatewayToCompanion
        e.channel = .control
        e.sequence = seq
        var p = SCv1_Ping()
        p.nonce = Data([1, 2, 3])
        e.ping = p
        return try e.serializedBytes()
    }

    func companion() throws -> EnvelopeReceiver { try EnvelopeReceiver(localRole: .iosCompanion, sessionID: sid) }

    @Test func builtEnvelopeIsAccepted() throws {
        var r = try companion()
        guard case .accepted = r.accept(arrivalChannel: 1, payload: try validPing(1)) else {
            Issue.record("expected accept"); return
        }
    }

    @Test func mutatedAndRandomInputsNeverCrashAndFailClosed() throws {
        var rng = XorShift(state: 0x5C0FFEE)
        let base = try validPing(1)
        for iteration in 0..<20_000 {
            var input: [UInt8]
            switch iteration % 4 {
            case 0:
                input = base
                for _ in 0..<(1 + rng.next(4)) { input[rng.next(input.count)] = UInt8(rng.next(256)) }
            case 1:
                input = Array(base.prefix(rng.next(base.count + 1)))
            case 2:
                input = base + (0..<rng.next(64)).map { _ in UInt8(rng.next(256)) }
            default:
                input = (0..<rng.next(512)).map { _ in UInt8(rng.next(256)) }
            }
            var r = try companion()
            switch r.accept(arrivalChannel: 1 + rng.next(3), payload: input) {
            case .rejectedFatal:
                #expect(r.state == .failed)
            case .rejectedMessage, .accepted:
                #expect(r.state == .open)
                #expect(r.lastSequence > 0)
            }
        }
    }

    @Test func failedStateIsSticky() throws {
        var r = try companion()
        #expect(r.accept(arrivalChannel: 1, payload: [0x0F]) == .rejectedFatal(.malformedEncoding))
        for s in 2...4 {
            #expect(r.accept(arrivalChannel: 1, payload: try validPing(UInt64(s))) == .rejectedFatal(.failed))
        }
    }

    @Test func sequenceIsStrictlyIncreasingUnsigned() throws {
        var r = try companion()
        guard case .accepted = r.accept(arrivalChannel: 1, payload: try validPing(UInt64.max - 1)) else {
            Issue.record("expected accept"); return
        }
        guard case .accepted = r.accept(arrivalChannel: 1, payload: try validPing(UInt64.max)) else {
            Issue.record("expected accept"); return
        }
        #expect(r.accept(arrivalChannel: 1, payload: try validPing(UInt64.max)) == .rejectedFatal(.sequenceReplay))
    }

    @Test func initializerValidatesInputs() {
        #expect(throws: EnvelopeReceiver.ConfigurationError.badSessionID) {
            try EnvelopeReceiver(localRole: .iosCompanion, sessionID: Array(repeating: 0, count: 15))
        }
        #expect(throws: EnvelopeReceiver.ConfigurationError.badLocalRole) {
            try EnvelopeReceiver(localRole: .unspecified, sessionID: sid)
        }
    }
}

extension XorShift {
    /// Uniform integer in 0..<n (n > 0).
    mutating func next(_ n: Int) -> Int { Int(next(upperBound: UInt64(n))) }
}
