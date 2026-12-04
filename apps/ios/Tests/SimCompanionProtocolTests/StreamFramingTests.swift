import Foundation
import Testing
@testable import SimCompanionProtocol

// LS1 golden vectors, the channel prologue and the offer scenarios (Python reference,
// packages/test-vectors/framing/stream-framing-v1.json), LS1 properties, and the channel handshake's message flow with
// the toy engine. Mirrors StreamFramingVectorTest.kt, StreamFramingPropertyTest.kt and ChannelAuthenticatorTest.kt.

private func vectors() -> [String: Any] {
    (try? loadJSON("packages/test-vectors/framing/stream-framing-v1.json")) ?? [:]
}

private func cases(_ key: String) -> [[String: Any]] { vectors()[key] as? [[String: Any]] ?? [] }

/// A byte string: hex, or {"fill": b, "len": n}.
private func bytes(_ v: Any?) -> [UInt8] {
    if let s = v as? String { return hexBytes(s) }
    let o = v as! [String: Any]
    return [UInt8](repeating: UInt8(o["fill"] as! Int), count: o["len"] as! Int)
}

private func int(_ o: [String: Any], _ k: String) -> Int { o[k] as! Int }
private func str(_ o: [String: Any], _ k: String) -> String { o[k] as! String }

@Suite struct StreamFramingVectorTests {
    @Test func constantsMatchConstantsJson() throws {
        let l = try #require(try loadJSON("packages/protocol/constants.json")["l2cap"] as? [String: Any])
        #expect(str(l, "stream_framing") == "LS1")
        #expect(str(l, "length_byte_order") == "big")
        #expect(int(l, "length_prefix_bytes") == L2capConstants.lengthPrefixBytes)
        #expect(int(l, "min_record_bytes") == L2capConstants.minRecordBytes)
        #expect(int(l, "max_channel_handshake_record_bytes") == L2capConstants.maxChannelHandshakeRecordBytes)
        #expect(int(l, "channel_mode") == Int(L2capConstants.channelMode))
        #expect(str(l, "binding_marker") == L2capConstants.bindingMarker)
        #expect(int(l, "offer_id_bytes") == L2capConstants.offerIdBytes)
        #expect(int(l, "prologue_bytes") == L2capConstants.prologueBytes)
        #expect(int(l, "max_tracked_offers") == L2capConstants.maxTrackedOffers)
        #expect(str(l, "max_record_bytes_ref") == "limits.max_record_bytes")
        #expect(str(l, "control_session_id_bytes_ref") == "limits.session_id_bytes")
        #expect(l["catalogue_limits_ref"] as? [String]
            == ["catalogue.l2cap_min_psm", "catalogue.l2cap_max_psm", "catalogue.max_l2cap_offer_valid_ms"])
        #expect(l["purposes"] as? [String: Int]
            == Dictionary(uniqueKeysWithValues: ChannelPurpose.allCases.map { ($0.name, Int($0.rawValue)) }))
        #expect(l["purpose_channels"] as? [String: String]
            == Dictionary(uniqueKeysWithValues: ChannelPurpose.allCases.map { ($0.name, $0.channel == .bulk ? "bulk" : "media") }))
        #expect(SCv1_L2capPurpose.bulk.rawValue == Int(ChannelPurpose.bulk.rawValue))
        #expect(SCv1_L2capPurpose.media.rawValue == Int(ChannelPurpose.media.rawValue))
        #expect(l["stream_errors"] as? [String] == StreamFramingError.allCases.map(\.rawValue))
        #expect(l["prologue_rejections"] as? [String] == ChannelPrologueError.allCases.map(\.rawValue))
        #expect(l["offer_open_refusals"] as? [String] == OfferOpenRefusal.allCases.map(\.rawValue))
        #expect(l["offer_check_rejections"] as? [String] == OfferCheckRejection.allCases.map(\.rawValue))
        #expect(l["offer_take_refusals"] as? [String] == OfferTakeRefusal.allCases.map(\.rawValue))
        let reasons: [SCv1_L2capReleaseReason: String] = [.sessionEnded: "SESSION_ENDED", .bindRefused: "BIND_REFUSED",
                                                          .expired: "EXPIRED"]
        #expect(l["bind_refusals"] as? [String: String]
            == Dictionary(uniqueKeysWithValues: BindRefusal.allCases.map { ($0.rawValue, reasons[$0.releaseReason]!) }))
        #expect(vectors()["max_record_bytes"] as? Int == ProtocolLimits.maxRecordBytes)
    }

    @Test func encode() throws {
        let cs = cases("encode")
        #expect(cs.count >= 8)
        for c in cs {
            let record = bytes(c["record"])
            if let err = c["error"] as? String {
                #expect(throws: StreamFramingError(rawValue: err)!) { try StreamFraming.encode(record, limit: int(c, "limit")) }
            } else {
                let frame = try StreamFraming.encode(record, limit: int(c, "limit"))
                #expect(hexString(Array(frame.prefix(4))) == str(c, "header"), "\(str(c, "id"))")
                if let f = c["frame"] as? String { #expect(hexString(frame) == f) }
                #expect(Array(frame.dropFirst(4)) == record)
            }
        }
    }

    @Test func decode() {
        let cs = cases("decode")
        #expect(cs.count >= 20)
        for c in cs {
            let hs = c["handshake_records"] as? Int
            let d = StreamDeframer()
            if hs == 0 { d.handshakeFinished() }
            var delivered = 0
            var events: [String] = []
            for s in c["steps"] as! [Any] {
                let err: StreamFramingError?
                if let e = s as? String, e == "end" {
                    err = d.end()
                    if err == nil { events.append("end") }
                } else {
                    err = d.feed(bytes(s)) { r in
                        events.append("record:" + hexString(r))
                        delivered += 1
                        if delivered == hs { d.handshakeFinished() }
                    }
                }
                if let err { events.append("error:" + err.rawValue) }
                #expect(d.bufferedCapacity <= 4 + d.limit)
            }
            let expected: [String] = (c["events"] as! [[String: Any]]).map { e in
                if let r = e["record"] { return "record:" + hexString(bytes(r)) }
                if e["end"] != nil { return "end" }
                return "error:" + str(e, "error")
            }
            #expect(events == expected, "\(str(c, "id"))")
        }
    }

    @Test func prologue() {
        let cs = cases("prologue")
        #expect(cs.count >= 10)
        for c in cs {
            let r = ChannelPrologue.build(controlSessionId: hexBytes(str(c, "control_session_id")),
                                          offerId: hexBytes(str(c, "offer_id")), purpose: int(c, "purpose"))
            switch r {
            case .success(let p): #expect(hexString(p) == c["prologue"] as? String, "\(str(c, "id"))")
            case .failure(let e): #expect(e.rawValue == c["error"] as? String, "\(str(c, "id"))")
            }
        }
    }

    @Test func offerBook() {
        let cs = cases("offer_book")
        #expect(cs.count >= 12)
        for c in cs {
            var now: Int64 = 0
            var draws: [[UInt8]] = []
            let book = L2capOfferBook(now: { now }, random: { n in
                let d = draws.removeFirst()
                precondition(d.count == n)
                return d
            })
            for (i, op) in (c["ops"] as! [[String: Any]]).enumerated() {
                if let t = op["now"] as? Int { now = Int64(t) }
                let expect = op["expect"] as! [String: Any]
                let msg = Comment(rawValue: "\(str(c, "id")) op #\(i) \(str(op, "op"))")
                switch str(op, "op") {
                case "start_session": book.startSession()
                case "end_session":
                    #expect(book.endSession().map { hexString($0.offerId) } == expect["closed"] as? [String], msg)
                case "open":
                    draws = (op["draws"] as! [String]).map(hexBytes)
                    switch book.open(purpose: int(op, "purpose"), psm: int(op, "psm"), validForMs: int(op, "valid_for_ms")) {
                    case .success(let o):
                        #expect(expect["result"] as? String == "OK", msg)
                        #expect(hexString(o.offerId) == expect["offer_id"] as? String, msg)
                        #expect(o.expiresAt == Int64(expect["expires_at"] as! Int), msg)
                        #expect(o.psm == int(op, "psm"), msg)
                    case .failure(let r): #expect(r.rawValue == expect["result"] as? String, msg)
                    }
                case "bind":
                    switch book.bind(channelOfferId: hexBytes(str(op, "channel_offer_id")), offerId: hexBytes(str(op, "offer_id")),
                                     purpose: int(op, "purpose")) {
                    case .success: #expect(expect["result"] as? String == "OK", msg)
                    case .failure(let r):
                        #expect(r.rawValue == expect["result"] as? String, msg)
                        #expect(BindRefusal(rawValue: expect["result"] as! String)?.releaseReason == r.releaseReason, msg)
                    }
                case "release":
                    #expect(book.release(offerId: hexBytes(str(op, "offer_id"))) == expect["released"] as? Bool, msg)
                case "expire":
                    #expect(book.expire().map { hexString($0.offerId) } == expect["expired"] as? [String], msg)
                case "in_use": #expect(book.inUse() == expect["in_use"] as? Bool, msg)
                default: Issue.record(msg)
                }
            }
        }
    }

    @Test func offerCheck() {
        let cs = cases("offer_check")
        #expect(cs.count >= 6)
        for c in cs {
            var now: Int64 = 0
            let check = L2capOfferCheck(now: { now })
            for (i, op) in (c["ops"] as! [[String: Any]]).enumerated() {
                if let t = op["now"] as? Int { now = Int64(t) }
                let expect = op["expect"] as! [String: Any]
                let msg = Comment(rawValue: "\(str(c, "id")) op #\(i) \(str(op, "op"))")
                switch str(op, "op") {
                case "start_session": check.startSession()
                case "end_session": check.endSession()
                case "receive":
                    switch check.receive(offerId: hexBytes(str(op, "offer_id")), psm: int(op, "psm"), purpose: int(op, "purpose"),
                                         validForMs: int(op, "valid_for_ms")) {
                    case .success(let o):
                        #expect(expect["result"] as? String == "OK", msg)
                        #expect(o.deadline == Int64(expect["deadline"] as! Int), msg)
                    case .failure(let r): #expect(r.rawValue == expect["result"] as? String, msg)
                    }
                case "take":
                    switch check.take(offerId: hexBytes(str(op, "offer_id"))) {
                    case .success(let o):
                        #expect(expect["result"] as? String == "OK", msg)
                        #expect(o.psm == expect["psm"] as? Int, msg)
                        #expect(Int(o.purpose.rawValue) == expect["purpose"] as? Int, msg)
                    case .failure(let r): #expect(r.rawValue == expect["result"] as? String, msg)
                    }
                case "release":
                    #expect(check.release(offerId: hexBytes(str(op, "offer_id"))) == expect["released"] as? Bool, msg)
                case "in_use": #expect(check.inUse() == expect["in_use"] as? Bool, msg)
                default: Issue.record(msg)
                }
            }
        }
    }
}

/// Deterministic generator for the property tests (SplitMix64; synthetic bytes only).
private struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func bytes(_ n: Int) -> [UInt8] { (0..<n).map { _ in UInt8.random(in: 0...255, using: &self) } }
}

@Suite struct StreamFramingPropertyTests {
    private func decode(_ chunks: [[UInt8]], handshakeRecords: Int?) -> [String] {
        let d = StreamDeframer()
        var out: [String] = []
        var n = 0
        if handshakeRecords == 0 { d.handshakeFinished() }
        for c in chunks {
            let e = d.feed(c) { r in
                out.append(hexString(r))
                n += 1
                if n == handshakeRecords { d.handshakeFinished() }
            }
            precondition(d.bufferedCapacity <= 4 + d.limit)
            if let e { out.append("error:" + e.rawValue) }
        }
        out.append(d.end().map { "error:" + $0.rawValue } ?? "end")
        return out
    }

    private func split(_ rng: inout SplitMix, _ data: [UInt8]) -> [[UInt8]] {
        var out: [[UInt8]] = []
        var i = 0
        while i < data.count {
            let n: Int
            switch Int.random(in: 0..<4, using: &rng) {
            case 0: n = 1
            case 1: n = Int.random(in: 1...4, using: &rng)
            case 2: n = 0
            default: n = Int.random(in: 1...700, using: &rng)
            }
            out.append(Array(data[i..<min(data.count, i + n)]))
            i += n
        }
        return out
    }

    @Test func randomChunkingEqualsOneShot() throws {
        var rng = SplitMix(state: 20261204)
        for _ in 0..<200 {
            let handshake = Int.random(in: 0..<4, using: &rng)
            var records: [[UInt8]] = (0..<handshake).map { _ in rng.bytes(Int.random(in: 1...256, using: &rng)) }
            for _ in 0..<Int.random(in: 0..<6, using: &rng) {
                let big = Int.random(in: 0..<20, using: &rng) == 0
                records.append(rng.bytes(Int.random(in: 1...(big ? ProtocolLimits.maxRecordBytes : 3000), using: &rng)))
            }
            var stream: [UInt8] = []
            for (i, r) in records.enumerated() {
                stream += try StreamFraming.encode(r, limit: i < handshake ? 256 : ProtocolLimits.maxRecordBytes)
            }
            let whole = decode([stream], handshakeRecords: handshake)
            #expect(whole.count == records.count + 1)
            #expect(decode(split(&rng, stream), handshakeRecords: handshake) == whole)
            if stream.count > 1 {
                let cut = Int.random(in: 1..<stream.count, using: &rng)
                let partial = decode(split(&rng, Array(stream.prefix(cut))), handshakeRecords: handshake)
                #expect(Array(partial.dropLast()) == Array(whole.prefix(partial.count - 1)))
                #expect(partial.last == "end" || partial.last!.hasPrefix("error:TRUNCATED_"))
            }
        }
    }

    @Test func garbageNeverCrashesOrOverAllocates() {
        var rng = SplitMix(state: 77)
        for _ in 0..<2000 {
            let d = StreamDeframer()
            if Bool.random(using: &rng) { d.handshakeFinished() }
            var failed = false
            for _ in 0..<Int.random(in: 1...8, using: &rng) {
                let chunk = rng.bytes(Int.random(in: 0..<64, using: &rng))
                let e = d.feed(chunk) { r in #expect((1...d.limit).contains(r.count)) }
                #expect(d.bufferedCapacity <= 4 + d.limit)
                if failed { #expect(e == .failed) }
                if e != nil { failed = true }
            }
        }
    }

    @Test func forgedLengthReservesNothing() {
        let d = StreamDeframer()
        d.handshakeFinished()
        #expect(d.feed([0xFF, 0xFF, 0xFF, 0xFF]) { _ in } == .tooLong)
        #expect(d.bufferedCapacity == 4)
        let ok = StreamDeframer()
        ok.handshakeFinished()
        #expect(ok.feed([0, 1, 4, 0]) { _ in } == nil)
        #expect(ok.bufferedCapacity == 4 + 0x10400)
    }

    @Test func closingFromInsideOnRecordStopsDelivery() throws {
        let d = StreamDeframer()
        var got: [UInt8] = []
        let two = try StreamFraming.encode([1], limit: 256) + StreamFraming.encode([2], limit: 256)
        #expect(d.feed(two) { r in got.append(r[0]); d.close() } == .failed)
        #expect(got == [1])
        #expect(d.end() == .failed)
    }
}

private final class ToyChannelKeyring: ChannelKeyring {
    let secret: UInt8
    let pinned: Bool
    var prologues: [[UInt8]] = []
    init(_ secret: UInt8, pinned: Bool = true) {
        self.secret = secret
        self.pinned = pinned
    }

    func newChannelHandshake(initiator: Bool, prologue: [UInt8]) throws -> NoiseHandshakeEngine? {
        guard pinned else { return nil }
        prologues.append(prologue)
        return ToyEngine(total: 2, initiator: initiator, secret: secret, psk: nil, prologue: prologue) {}
    }
}

@Suite struct ChannelAuthenticatorTests {
    let sid = (0..<16).map { UInt8(0x10 + $0) }
    let offer = (0..<16).map { UInt8(0xA0 + $0) }

    private func run(_ companion: ToyChannelKeyring, _ gateway: ToyChannelKeyring, offerId: [UInt8]? = nil,
                     sessionId: [UInt8]? = nil, purpose: Int = 1) -> (ChannelHandshakeResult?, ChannelHandshakeResult?, Int) {
        var cRes: ChannelHandshakeResult?
        var gRes: ChannelHandshakeResult?
        var toGateway: [[UInt8]] = []
        var toCompanion: [[UInt8]] = []
        var wire = 0
        let cDef = StreamDeframer()
        let gDef = StreamDeframer()
        let g = ChannelAuthenticator(keyring: gateway).start(
            initiator: false, controlSessionId: sid, offerId: offer, purpose: 1,
            send: { toCompanion.append(try! StreamFraming.encode($0, limit: 256)); wire += 1 },
            done: { gRes = $0; gDef.handshakeFinished() })
        let c = ChannelAuthenticator(keyring: companion).start(
            initiator: true, controlSessionId: sessionId ?? sid, offerId: offerId ?? offer, purpose: purpose,
            send: { toGateway.append(try! StreamFraming.encode($0, limit: 256)); wire += 1 },
            done: { cRes = $0; cDef.handshakeFinished() })
        while !toGateway.isEmpty || !toCompanion.isEmpty {
            if !toGateway.isEmpty {
                for b in toGateway.removeFirst() { #expect(gDef.feed([b]) { g.onRecord($0) } == nil) }
            }
            if !toCompanion.isEmpty {
                for b in toCompanion.removeFirst() { #expect(cDef.feed([b]) { c.onRecord($0) } == nil) }
            }
        }
        return (cRes, gRes, wire)
    }

    @Test func bothSidesFinishWithEqualSessionIds() throws {
        let companion = ToyChannelKeyring(7)
        let gateway = ToyChannelKeyring(7)
        let (c, g, wire) = run(companion, gateway)
        guard case .success(let cs) = c, case .success(let gs) = g else {
            Issue.record("expected success, got \(String(describing: c)) / \(String(describing: g))")
            return
        }
        #expect(wire == 2)
        #expect(cs.sessionID == gs.sessionID)
        let expected = try ChannelPrologue.build(controlSessionId: sid, offerId: offer, purpose: 1).get()
        #expect(companion.prologues == [expected])
        #expect(gateway.prologues == [expected])
        #expect(gs.open(cs.seal([42])!) == [42])
    }

    @Test func aStaleOfferAnotherSessionOrPurposeFailsAtMessageOne() {
        for (o, s, p) in [([UInt8](repeating: 9, count: 16), sid, 1), (offer, [UInt8](repeating: 0, count: 16), 1), (offer, sid, 2)] {
            let (c, g, wire) = run(ToyChannelKeyring(7), ToyChannelKeyring(7), offerId: o, sessionId: s, purpose: p)
            guard case .failure = g else { Issue.record("gateway: \(String(describing: g))"); continue }
            #expect(c == nil)
            #expect(wire == 1)
        }
    }

    @Test func anotherKeyFails() {
        let (_, g, _) = run(ToyChannelKeyring(7), ToyChannelKeyring(8))
        guard case .failure = g else { Issue.record("\(String(describing: g))"); return }
    }

    @Test func noPinnedKeyOrBadPrologueInputsFailWithoutSending() {
        var reasons: [String] = []
        var sent = 0
        let record: (ChannelHandshakeResult) -> Void = { if case .failure(let r) = $0 { reasons.append(r) } }
        _ = ChannelAuthenticator(keyring: ToyChannelKeyring(1, pinned: false))
            .start(initiator: true, controlSessionId: sid, offerId: offer, purpose: 1, send: { _ in sent += 1 }, done: record)
        _ = ChannelAuthenticator(keyring: ToyChannelKeyring(1))
            .start(initiator: true, controlSessionId: Array(sid.prefix(15)), offerId: offer, purpose: 1, send: { _ in sent += 1 }, done: record)
        _ = ChannelAuthenticator(keyring: ToyChannelKeyring(1))
            .start(initiator: true, controlSessionId: sid, offerId: offer, purpose: 3, send: { _ in sent += 1 }, done: record)
        #expect(reasons == ["no keys for CHANNEL", "no channel prologue: BAD_SESSION_ID", "no channel prologue: UNKNOWN_PURPOSE"])
        #expect(sent == 0)
    }

    @Test func aHandshakePayloadFailsAndDoneIsCalledOnce() throws {
        var results: [String] = []
        let h = ChannelAuthenticator(keyring: ToyChannelKeyring(5)).start(
            initiator: false, controlSessionId: sid, offerId: offer, purpose: 1, send: { _ in },
            done: { if case .failure(let r) = $0 { results.append(r) } })
        let p = try ChannelPrologue.build(controlSessionId: sid, offerId: offer, purpose: 1).get()
        let initiator = ToyEngine(total: 2, initiator: true, secret: 5, psk: nil, prologue: p) {}
        h.onRecord(try initiator.writeMessage([1]))
        h.onRecord([0])
        #expect(results == ["unexpected handshake payload"])
    }
}
