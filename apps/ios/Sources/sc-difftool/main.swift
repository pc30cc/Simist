// Differential-test tool (test support; not part of the app). Protocol shared with the Kotlin
// and Python tools, see packages/test-vectors/differential/README.md:
//   sc-difftool encode <corpus.json> <out.json>
//   sc-difftool decode <corpus.json> <out.json> <payloads.json>...
import Foundation
import SimCompanionProtocol
import SimCompanionWireSemantics

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func readJSON(_ path: String) -> JSONValue {
    do { return try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: URL(fileURLWithPath: path))) }
    catch { fail("cannot read \(path): \(error)") }
}

func writeJSON(_ value: JSONValue, _ path: String) {
    let enc = JSONEncoder()
    enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    do { try enc.encode(value).write(to: URL(fileURLWithPath: path)) }
    catch { fail("cannot write \(path): \(error)") }
}

func messages(_ corpus: JSONValue) -> [JSONValue] {
    guard case .array(let m)? = corpus["messages"] else { fail("corpus has no messages") }
    return m
}

func string(_ v: JSONValue?) -> String {
    guard case .string(let s)? = v else { fail("expected string") }
    return s
}

func verdictJSON(_ v: EnvelopeVerdict) -> JSONValue {
    switch v {
    case .accepted(let env):
        guard case .object(let b)? = WireSemantics.toSemantic(env)["body"].map({ $0 }), case .string(let t)? = b["type"] else {
            return .object(["outcome": .string("ACCEPT"), "body": .null])
        }
        return .object(["outcome": .string("ACCEPT"), "body": .string(t)])
    case .rejectedFatal(let r):
        return .object(["outcome": .string("REJECT_FATAL"), "reason": .string(r.rawValue)])
    case .rejectedMessage(let r, let field, _):
        return .object(["outcome": .string("REJECT_MESSAGE"), "reason": .string(r.rawValue), "field": .string(field)])
    }
}

let args = CommandLine.arguments
guard args.count >= 4 else { fail("usage: sc-difftool encode|decode <corpus.json> <out.json> [payloads.json...]") }
let corpus = readJSON(args[2])

switch args[1] {
case "encode":
    var payloads: [String: JSONValue] = [:]
    for m in messages(corpus) {
        guard let semantic = m["semantic"], semantic != .null else { continue }  // undecodable fixture
        do {
            let env = try WireSemantics.fromSemantic(semantic)
            let bytes: [UInt8] = try env.serializedBytes()
            payloads[string(m["name"])] = .string(bytes.map { String(format: "%02x", $0) }.joined())
        } catch {
            fail("encode \(string(m["name"])): \(error)")
        }
    }
    writeJSON(.object(["producer": .string("swift"), "payloads": .object(payloads)]), args[3])
case "decode":
    var results: [String: JSONValue] = [:]
    for path in args.dropFirst(4) {
        let file = readJSON(path)
        let producer = string(file["producer"])
        guard case .object(let payloads)? = file["payloads"] else { fail("no payloads in \(path)") }
        var perMessage: [String: JSONValue] = [:]
        for m in messages(corpus) {
            let name = string(m["name"])
            guard case .string(let hex)? = payloads[name] else { continue }
            let bytes = [UInt8]((try? WireSemantics.data(hex)) ?? Data())
            let ctx = m["context"]
            guard case .int(let channel)? = ctx?["arrival_channel"],
                  let last = UInt64(string(ctx?["last_sequence"])) else { fail("bad context for \(name)") }
            let role: SCv1_PeerRole = string(ctx?["local_role"]) == "IOS_COMPANION" ? .iosCompanion : .androidGateway
            let semantic: JSONValue = (try? SCv1_Envelope(serializedBytes: bytes)).map(WireSemantics.toSemantic) ?? .null
            do {
                var receiver = try EnvelopeReceiver(
                    localRole: role, sessionID: [UInt8](WireSemantics.data(string(ctx?["session_id_hex"]))),
                    initialLastSequence: last)
                let verdict = receiver.accept(arrivalChannel: Int(channel), payload: bytes)
                perMessage[name] = .object(["semantic": semantic, "verdict": verdictJSON(verdict)])
            } catch {
                fail("receiver setup for \(name): \(error)")
            }
        }
        results[producer] = .object(perMessage)
    }
    writeJSON(.object(["consumer": .string("swift"), "results": .object(results)]), args[3])
default:
    fail("unknown command \(args[1])")
}
