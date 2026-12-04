import Foundation
import Testing
@testable import SimCompanionProtocol

// Mirrors CapabilityReportsTest.kt.
struct CapabilityReportsTests {
    private let sid = (0..<16).map { UInt8(0x40 + $0) }

    /// The reports as the gateway's Capabilities message, through the companion's EV1 receiver.
    private func accepted(_ reports: [SCv1_CapabilityReport]) throws -> Bool {
        var e = SCv1_Envelope()
        e.protocolMajor = 1
        e.messageID = Data((0..<16).map { UInt8($0) })
        e.sessionID = Data(sid)
        e.direction = .gatewayToCompanion
        e.channel = .control
        e.sequence = 2
        var c = SCv1_Capabilities()
        c.reports = reports
        e.capabilities = c
        var r = try EnvelopeReceiver(localRole: .iosCompanion, sessionID: sid)
        if case .accepted = r.accept(arrivalChannel: 1, payload: try e.serializedBytes()) { return true }
        return false
    }

    @Test func mapsIdsStatesAndKeys() throws {
        let r = CapabilityReports.build([
            .init(id: 1, state: "PREREQUISITES_PRESENT"),
            .init(id: 3, state: "UNAVAILABLE", prerequisites: ["feature_missing:telephony_messaging"]),
            .init(id: 7, state: "NEEDS_ROLE", prerequisites: ["role_not_held:android.app.role.DIALER"]),
        ])
        #expect(r.map(\.id) == [.localTransport, .smsReceive, .callAnswer])
        #expect(r.map(\.state) == [.prerequisitesPresent, .unavailable, .needsRole])
        #expect(r[1].missingPrerequisites == ["feature_missing:telephony_messaging"])
        #expect(try accepted(r))
        #expect(CapabilityReports.read(r[1]) == .init(id: 3, state: "UNAVAILABLE", prerequisites: ["feature_missing:telephony_messaging"]))
        #expect(CapabilityReports.summary(r) == "3 reports, PREREQUISITES_PRESENT=1, UNAVAILABLE=1, NEEDS_ROLE=1")
    }

    /// The name tables match envelope.proto, so both languages log and display the same names.
    @Test func namesMatchTheSchema() throws {
        let proto = try String(contentsOf: repoRoot.appendingPathComponent("packages/protocol/proto/simcompanion/v1/envelope.proto"), encoding: .utf8)
        func values(_ prefix: String) -> [Int: String] {
            var out: [Int: String] = [:]
            for line in proto.split(separator: "\n") {
                let t = line.trimmingCharacters(in: .whitespaces)
                guard t.hasPrefix(prefix), let eq = t.firstIndex(of: "="), let semi = t.firstIndex(of: ";") else { continue }
                let name = t[t.index(t.startIndex, offsetBy: prefix.count)..<eq].trimmingCharacters(in: .whitespaces)
                if let n = Int(t[t.index(after: eq)..<semi].trimmingCharacters(in: .whitespaces)), n != 0 { out[n] = name }
            }
            return out
        }
        #expect(values("CAPABILITY_ID_") == CapabilityReports.idNames)
        let states = values("CAPABILITY_STATE_")
        #expect(states.count == CapabilityReports.states.count)
        for (name, value) in CapabilityReports.states { #expect(states[value.rawValue] == name) }
        #expect(CapabilityReports.idName(3) == "SMS_RECEIVE")
        #expect(CapabilityReports.idName(99) == "id_99")
    }

    @Test func everyWireIdAndStateRoundTrips() throws {
        let names = CapabilityReports.states.map(\.name)
        let entries = CapabilityReports.idNames.keys.sorted().enumerated().map { i, id in
            CapabilityReports.Entry(id: id, state: names[i % names.count])
        }
        let r = CapabilityReports.build(entries)
        #expect(r.map(CapabilityReports.read) == entries)
        #expect(try accepted(r))
    }

    @Test func unknownStatesDuplicateAndUnknownIdsAreHandled() throws {
        let r = CapabilityReports.build([
            .init(id: 2, state: "NOT_APPLICABLE_ON_THIS_DEVICE"),
            .init(id: 2, state: "NOT_IMPLEMENTED"),
            .init(id: 0, state: "UNKNOWN"),
            .init(id: 999, state: "UNKNOWN"),
            .init(id: 5, state: "NOT_IMPLEMENTED"),
        ])
        #expect(r.map(\.id.rawValue) == [2, 5])
        #expect(r[0].state == .unknown)
        #expect(try accepted(r))
    }

    @Test func keysOutsideTheLimitsAreDroppedAndSaySo() throws {
        let long = String(repeating: "k", count: ProtocolLimits.maxPrerequisiteKeyChars + 1)
        let many = (1...12).map { "key_\($0)" }
        let r = CapabilityReports.build([
            .init(id: 1, state: "NEEDS_USER_ACTION", prerequisites: ["bluetooth_off", "bluetooth_off"]),
            .init(id: 2, state: "UNKNOWN", prerequisites: ["has space", long, "ok.key-1"]),
            .init(id: 3, state: "UNKNOWN", prerequisites: many),
            .init(id: 4, state: "UNKNOWN", prerequisites: [""]),
        ])
        #expect(r[0].missingPrerequisites == ["bluetooth_off"])
        #expect(r[1].missingPrerequisites == ["ok.key-1", CapabilityReports.omittedKey])
        #expect(r[2].missingPrerequisites == Array(many.prefix(7)) + [CapabilityReports.omittedKey])
        #expect(r[3].missingPrerequisites == [CapabilityReports.omittedKey])
        #expect(try accepted(r))
    }

    @Test func randomEntriesAlwaysPassTheReceiver() throws {
        var rng = SystemRandomNumberGenerator()
        let alphabet = Array("abcXYZ019_:.- /é\u{0}")
        let states = ["UNKNOWN", "NEEDS_ROLE", "bogus", "", "PREREQUISITES_PRESENT"]
        for _ in 0..<500 {
            let entries = (0..<Int.random(in: 0..<90, using: &rng)).map { _ in
                CapabilityReports.Entry(
                    id: Int.random(in: -2..<30, using: &rng),
                    state: states.randomElement(using: &rng)!,
                    prerequisites: (0..<Int.random(in: 0..<12, using: &rng)).map { _ in
                        String((0..<Int.random(in: 0..<70, using: &rng)).map { _ in alphabet.randomElement(using: &rng)! })
                    })
            }
            let r = CapabilityReports.build(entries)
            #expect(r.count <= ProtocolLimits.maxCapabilityReports)
            #expect(try accepted(r))
        }
    }
}
