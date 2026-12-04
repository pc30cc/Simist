import Foundation
import SwiftProtobuf
import Testing
@testable import SimCompanionProtocol
import SimCompanionWireSemantics

private let cataloguePath = "packages/test-vectors/catalogue/catalogue-v1.json"

private func loadRawCatalogueCases() -> [[String: Any]] {
    guard let root = try? loadJSON(cataloguePath), let cases = root["cases"] as? [[String: Any]] else { return [] }
    return cases
}

private let catalogueVectorsJSON: JSONValue? = {
    guard let data = try? Data(contentsOf: repoRoot.appendingPathComponent(cataloguePath)) else { return nil }
    return try? JSONDecoder().decode(JSONValue.self, from: data)
}()

private func loadCatalogueCases() -> [EnvelopeCase] {
    loadRawCatalogueCases().enumerated().map { EnvelopeCase(index: $0.offset, name: $0.element["name"] as! String) }
}

/// Application message catalogue (MESSAGES.md): vectors, constants parity, admission table, intents.
@Suite struct CatalogueTests {
    @Test func vectorFileHasFullSet() {
        #expect(loadCatalogueCases().count >= 229)
    }

    @Test(arguments: loadCatalogueCases())
    func vector(_ ec: EnvelopeCase) throws {
        let c = loadRawCatalogueCases()[ec.index]
        let role: SCv1_PeerRole = (c["local_role"] as! String) == "IOS_COMPANION" ? .iosCompanion : .androidGateway
        var r = try EnvelopeReceiver(localRole: role, sessionID: hexBytes(c["session_id_hex"] as! String),
                                     initialLastSequence: try #require(UInt64(c["initial_last_sequence"] as! String)))
        for (i, step) in (c["steps"] as! [[String: Any]]).enumerated() {
            let expect = step["expect"] as! [String: Any]
            let verdict = r.accept(arrivalChannel: step["arrival_channel"] as! Int, payload: hexBytes(step["payload_hex"] as! String))
            let ctx = Comment(rawValue: "\(ec.name) step \(i): \(verdict)")
            switch expect["outcome"] as! String {
            case "ACCEPT":
                guard case .accepted(let env) = verdict else { Issue.record(ctx); continue }
                #expect(env.body.map(bodyName) == (expect["body"] as! String), ctx)
                guard case .array(let cases)? = catalogueVectorsJSON?["cases"],
                      case .array(let steps)? = cases[ec.index]["steps"] else { Issue.record("vector JSON"); continue }
                #expect(WireSemantics.toSemantic(env) == steps[i]["expect"]?["decoded"], ctx)
            case "REJECT_FATAL":
                #expect(verdict == .rejectedFatal(try #require(EnvelopeRejection(rawValue: expect["reason"] as! String))), ctx)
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

    @Test func limitsMatchConstants() throws {
        let cat = try #require(try loadJSON("packages/protocol/constants.json")["catalogue"] as? [String: Any])
        var expected: [String: Int] = [:]
        for (k, v) in cat where k != "$comment" && k != "bodies" { expected[k] = v as? Int }
        #expect(expected == CatalogueLimits.all)
    }

    @Test func admissionTableMatchesConstants() throws {
        let cat = try #require(try loadJSON("packages/protocol/constants.json")["catalogue"] as? [String: Any])
        let bodies = try #require(cat["bodies"] as? [String: [String: Any]])
        #expect(Set(bodies.keys) == Set(CatalogueValidator.admission.keys))
        let numbers = ["control": 1, "bulk": 2, "media": 3]
        for (name, a) in CatalogueValidator.admission {
            let spec = try #require(bodies[name])
            #expect(spec["direction"] as? String == a.flow.rawValue, "\(name)")
            #expect(Set((spec["channels"] as! [String]).map { numbers[$0]! }) == a.channels, "\(name)")
        }
    }

    @Test func intentComparesParsedValues() {
        var send = SCv1_SmsSend()
        send.simRef = Data(repeating: 0x51, count: 8)
        send.destination = "+15550100142"
        send.body = "Synthetic"
        func env(_ set: (inout SCv1_Envelope) -> Void) -> SCv1_Envelope { var e = SCv1_Envelope(); set(&e); return e }
        let a = OperationIntent.of(env { $0.smsSend = send })
        #expect(a != nil)
        #expect(a == OperationIntent.of(env { $0.smsSend = send }))
        var other = send
        other.body = "Synthetic!"
        #expect(a != OperationIntent.of(env { $0.smsSend = other }))
        other = send
        other.requestDeliveryReport = true
        #expect(a != OperationIntent.of(env { $0.smsSend = other }))
        var m1 = SCv1_SmsModify()
        m1.action = .delete
        m1.ids = [3, 1]
        var m2 = m1
        m2.ids = [1, 3]
        #expect(OperationIntent.of(env { $0.smsModify = m1 }) == OperationIntent.of(env { $0.smsModify = m2 }))
        m2.action = .markRead
        #expect(OperationIntent.of(env { $0.smsModify = m1 }) != OperationIntent.of(env { $0.smsModify = m2 }))
        #expect(OperationIntent.of(env { $0.statusRequest = SCv1_StatusRequest() }) == nil)
    }
}
