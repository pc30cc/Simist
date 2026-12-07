import Foundation
import Testing
@testable import SimCompanionProtocol

/// Repository root derived from this file's location (apps/ios/Tests/<target>/<file>).
let repoRoot: URL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

func loadJSON(_ relative: String) throws -> [String: Any] {
    let data = try Data(contentsOf: repoRoot.appendingPathComponent(relative))
    return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

func hexBytes(_ s: String) -> [UInt8] {
    var out: [UInt8] = []
    out.reserveCapacity(s.count / 2)
    var i = s.startIndex
    while i < s.endIndex {
        let j = s.index(i, offsetBy: 2)
        out.append(UInt8(s[i..<j], radix: 16)!)
        i = j
    }
    return out
}

func hexString(_ b: [UInt8]) -> String {
    b.map { String(format: "%02x", $0) }.joined()
}

struct VectorCase: CustomTestStringConvertible, Sendable {
    let index: Int
    let id: String
    var testDescription: String { id }
}

func loadRawVectorCases() -> [[String: Any]] {
    guard let root = try? loadJSON("packages/test-vectors/framing/link-framing-v1.json"),
          let cases = root["cases"] as? [[String: Any]] else { return [] }
    return cases
}

func loadVectorCases() -> [VectorCase] {
    loadRawVectorCases().enumerated().map { VectorCase(index: $0.offset, id: $0.element["id"] as! String) }
}

@Suite struct LinkFramingVectorTests {
    @Test func vectorFileHasFullSet() {
        #expect(loadVectorCases().count >= 30)
    }

    @Test(arguments: loadVectorCases())
    func vector(_ vc: VectorCase) throws {
        let c = loadRawVectorCases()[vc.index]
        #expect(c["id"] as? String == vc.id)
        switch c["type"] as! String {
        case "encode":
            let channel = try #require(LinkFraming.Channel(rawValue: UInt8(c["channel"] as! Int)))
            let units = try LinkFraming.encode(
                channel: channel,
                recordSeq: c["record_seq"] as! Int,
                record: hexBytes(c["record_hex"] as! String),
                maxUnitSize: c["max_unit_size"] as! Int
            )
            #expect(units.map(hexString) == (c["units_hex"] as! [String]))
        case "decode":
            let lim = c["limits"] as! [String: Any]
            var r = LinkReassembler(
                maxRecordBytes: lim["max_record_bytes"] as! Int,
                maxReassemblyBytes: lim["max_reassembly_bytes"] as! Int,
                maxConcurrentIncomplete: lim["max_concurrent_incomplete"] as! Int
            )
            let units = (c["units_hex"] as! [String]).map(hexBytes)
            let events = c["events"] as! [[String: Any]]
            #expect(units.count == events.count)
            for (i, (u, e)) in zip(units, events).enumerated() {
                let actual = r.accept(u)
                if let rec = e["record"] as? [String: Any] {
                    let ch = LinkFraming.Channel(rawValue: UInt8(rec["channel"] as! Int))!
                    #expect(actual == .record(channel: ch, recordSeq: rec["record_seq"] as! Int,
                                              bytes: hexBytes(rec["hex"] as! String)), "unit #\(i)")
                } else if e["pending"] != nil {
                    #expect(actual == .pending, "unit #\(i)")
                } else if let code = e["error"] as? String {
                    #expect(actual == .error(try #require(LinkFramingError(rawValue: code))), "unit #\(i)")
                } else {
                    Issue.record("unknown event at unit #\(i)")
                }
            }
        default:
            Issue.record("unknown case type")
        }
    }
}

/// Deterministic xorshift PRNG: synthetic test bytes only.
struct XorShift: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}

@Suite struct LinkFramingPropertyTests {
    @Test func randomRecordsRoundTrip() throws {
        var rng = XorShift(state: 20_261_203)
        var r = LinkReassembler()
        var seq: [LinkFraming.Channel: Int] = [.control: 0, .bulk: 0, .media: 0]
        for _ in 0..<300 {
            let channel = LinkFraming.Channel.allCases.randomElement(using: &rng)!
            let maxLen = Int.random(in: 0..<10, using: &rng) == 0 ? ProtocolLimits.maxRecordBytes : 2048
            let record = (0..<Int.random(in: 1...maxLen, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) }
            let unitSize = LinkFraming.minUnitBytes + Int.random(in: 0..<600, using: &rng)
            let units = try LinkFraming.encode(channel: channel, recordSeq: seq[channel]!, record: record, maxUnitSize: unitSize)
            #expect(units.allSatisfy { $0.count <= unitSize })
            let events = units.map { r.accept($0) }
            #expect(events.dropLast().allSatisfy { $0 == .pending })
            #expect(events.last == .record(channel: channel, recordSeq: seq[channel]!, bytes: record))
            seq[channel] = (seq[channel]! + 1) & 0xFFFF
        }
        #expect(r.reservedByteCount == 0)
    }

    @Test func sequenceWrapsFrom65535ToZero() throws {
        var r = LinkReassembler()
        for i in 0..<65_538 {
            let s = i & 0xFFFF
            let unit = try LinkFraming.encode(channel: .control, recordSeq: s, record: [UInt8(i & 0xFF)], maxUnitSize: 11)
            let ev = r.accept(unit[0])
            guard case .record(_, let got, _) = ev, got == s else {
                Issue.record("record \(i) -> \(ev)")
                return
            }
        }
    }

    @Test func arbitraryInputStaysWithinBudget() {
        var rng = XorShift(state: 7)
        for _ in 0..<3_000 {
            var r = LinkReassembler(maxReassemblyBytes: 4096)
            for _ in 0..<Int.random(in: 1...20, using: &rng) {
                var unit = (0..<Int.random(in: 0..<46, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) }
                if Bool.random(using: &rng), unit.count >= 6 {
                    unit[0] = 0x10 | UInt8.random(in: 0...3, using: &rng)
                    unit[1] = UInt8.random(in: 1...3, using: &rng)
                }
                _ = r.accept(unit)
                #expect(r.reservedByteCount <= 4096)
                #expect(r.incompleteCount <= ProtocolLimits.maxConcurrentIncompleteRecords)
            }
        }
    }

    @Test func encoderRejectsCallerErrors() {
        #expect(throws: LinkFraming.EncodeError.recordLengthOutOfRange) {
            try LinkFraming.encode(channel: .control, recordSeq: 0, record: [], maxUnitSize: 20)
        }
        #expect(throws: LinkFraming.EncodeError.unitSizeTooSmall) {
            try LinkFraming.encode(channel: .control, recordSeq: 0, record: [1], maxUnitSize: 10)
        }
        #expect(throws: LinkFraming.EncodeError.recordSeqOutOfRange) {
            try LinkFraming.encode(channel: .control, recordSeq: 65_536, record: [1], maxUnitSize: 20)
        }
    }
}

@Suite struct ConstantsTests {
    @Test func matchConstantsJSON() throws {
        let c = try loadJSON("packages/protocol/constants.json")
        let p = c["protocol"] as! [String: Any]
        #expect(p["major"] as? Int == ProtocolVersion.major)
        #expect(p["minor"] as? Int == ProtocolVersion.minor)

        let lf = c["link_framing"] as! [String: Any]
        #expect(lf["version"] as? Int == Int(LinkFraming.version))
        #expect(lf["first_header_bytes"] as? Int == LinkFraming.firstHeaderBytes)
        #expect(lf["continuation_header_bytes"] as? Int == LinkFraming.continuationHeaderBytes)
        #expect(lf["min_unit_bytes"] as? Int == LinkFraming.minUnitBytes)
        #expect(lf["flag_first"] as? Int == Int(LinkFraming.flagFirst))
        #expect(lf["flag_last"] as? Int == Int(LinkFraming.flagLast))
        #expect(lf["reserved_flag_mask"] as? Int == Int(LinkFraming.reservedFlagMask))
        #expect(lf["max_fragment_index"] as? Int == LinkFraming.maxFragmentIndex)
        let channels = lf["channels"] as! [String: Int]
        #expect(channels == Dictionary(uniqueKeysWithValues: LinkFraming.Channel.allCases.map { ("\($0)", Int($0.rawValue)) }))
        #expect((c["link_framing_errors"] as! [String]) == LinkFramingError.allCases.map(\.rawValue))

        let l = c["limits"] as! [String: Int]
        #expect(l["max_logical_payload_bytes"] == ProtocolLimits.maxLogicalPayloadBytes)
        #expect(l["max_record_bytes"] == ProtocolLimits.maxRecordBytes)
        #expect(l["max_reassembly_bytes_per_peer"] == ProtocolLimits.maxReassemblyBytesPerPeer)
        #expect(l["max_concurrent_incomplete_records"] == ProtocolLimits.maxConcurrentIncompleteRecords)
        #expect(l["message_id_bytes"] == ProtocolLimits.messageIdBytes)
        #expect(l["session_id_bytes"] == ProtocolLimits.sessionIdBytes)
        #expect(l["operation_id_bytes"] == ProtocolLimits.operationIdBytes)
        #expect(l["max_app_version_chars"] == ProtocolLimits.maxAppVersionChars)
        #expect(l["max_diagnostic_id_chars"] == ProtocolLimits.maxDiagnosticIdChars)
        #expect(l["max_user_message_key_chars"] == ProtocolLimits.maxUserMessageKeyChars)
        #expect(l["max_capability_reports"] == ProtocolLimits.maxCapabilityReports)
        #expect(l["min_peer_max_record_bytes"] == ProtocolLimits.minPeerMaxRecordBytes)
        #expect(l["max_ping_nonce_bytes"] == ProtocolLimits.maxPingNonceBytes)
        #expect(l["max_capability_prerequisites"] == ProtocolLimits.maxCapabilityPrerequisites)
        #expect(l["max_prerequisite_key_chars"] == ProtocolLimits.maxPrerequisiteKeyChars)
        #expect(l["max_sims"] == ProtocolLimits.maxSims)
        #expect(l["min_sim_ref_bytes"] == ProtocolLimits.minSimRefBytes)
        #expect(l["max_sim_ref_bytes"] == ProtocolLimits.maxSimRefBytes)
        #expect(l["max_sim_label_chars"] == ProtocolLimits.maxSimLabelChars)
        #expect(l.count == 19, "every limit in constants.json is asserted above")
        #expect((c["envelope_rejections"] as! [String]) == EnvelopeRejection.allCases.map(\.rawValue))

        let ble = c["ble"] as! [String: String]
        #expect(ble["service_uuid"] == BleIdentifiers.serviceUUID)
        #expect(ble["characteristic_companion_to_gateway_uuid"] == BleIdentifiers.characteristicCompanionToGatewayUUID)
        #expect(ble["characteristic_gateway_to_companion_uuid"] == BleIdentifiers.characteristicGatewayToCompanionUUID)
        #expect(ble["characteristic_discovery_info_uuid"] == BleIdentifiers.characteristicDiscoveryInfoUUID)

        let link = c["link"] as! [String: Any]
        #expect((link["states"] as! [String]) == LinkState.allCases.map(\.rawValue))
        #expect((link["phases"] as! [String]) == LinkPhase.allCases.map(\.rawValue))
        let t = link["timeouts_ms"] as! [String: Any]
        #expect(Set(t.keys) == ["$comment", "discovery", "connect", "gatt_setup", "authenticate", "negotiate", "degraded_grace"],
                "every limit in timeouts_ms is asserted below")
        #expect(t["discovery"] as? Int == LinkPolicy.discoveryTimeoutMs)
        #expect(t["connect"] as? Int == LinkPolicy.connectTimeoutMs)
        #expect(t["gatt_setup"] as? Int == LinkPolicy.gattSetupTimeoutMs)
        #expect(t["authenticate"] as? Int == LinkPolicy.authenticateTimeoutMs)
        #expect(t["negotiate"] as? Int == LinkPolicy.negotiateTimeoutMs)
        #expect(t["degraded_grace"] as? Int == LinkPolicy.degradedGraceMs)
        #expect(link["heartbeat"] == nil, "ADR-0009: no heartbeat block, idle silence is never judged")
        let h = link["liveness"] as! [String: Any]
        #expect(Set(h.keys) == ["$comment", "probe_reply_ms", "check_interval_ms"])
        #expect(h["probe_reply_ms"] as? Int == LinkPolicy.probeReplyMs)
        #expect(h["check_interval_ms"] as? Int == LinkPolicy.checkIntervalMs)
        #expect((link["session_renewal"] as! [String: Any])["max_session_age_ms"] as? Int == LinkPolicy.sessionMaxAgeMs)
        let r = link["reconnect"] as! [String: Int]
        #expect(r["max_attempts"] == LinkPolicy.reconnectMaxAttempts)
        #expect(r["base_backoff_ms"] == LinkPolicy.reconnectBaseBackoffMs)
        #expect(r["max_backoff_ms"] == LinkPolicy.reconnectMaxBackoffMs)
        #expect(r["jitter_ratio_percent"] == LinkPolicy.reconnectJitterRatioPercent)
        let b = link["rejection_backoff"] as! [String: Any]
        #expect(Set(b.keys) == ["$comment", "base_ms", "max_ms", "exclude_after_in_a_row"])
        #expect(b["base_ms"] as? Int == LinkPolicy.rejectionBackoffBaseMs)
        #expect(b["max_ms"] as? Int == LinkPolicy.rejectionBackoffMaxMs)
        #expect(b["exclude_after_in_a_row"] as? Int == LinkPolicy.rejectionExcludeAfterInARow)
        let u = link["unanswered_hint"] as! [String: Any]
        #expect(Set(u.keys) == ["$comment", "after_in_a_row", "min_span_ms"])
        #expect(u["after_in_a_row"] as? Int == LinkPolicy.unansweredHintAfterInARow)
        #expect(u["min_span_ms"] as? Int == LinkPolicy.unansweredHintMinSpanMs)
        #expect(LinkPolicy.unansweredHintAfterInARow == 6 && LinkPolicy.unansweredHintMinSpanMs == 120_000)
    }
}
