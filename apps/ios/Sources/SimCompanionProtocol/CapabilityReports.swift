import Foundation

/// Builds the reports a peer sends in `Capabilities` (NEGOTIATION.md step 4) and reads the ones it
/// receives, so that the message always passes the receiver's EV1 checks (ENVELOPE.md, capabilities
/// rows) whatever the local evaluator produced. Mirrors `CapabilityReports.kt`.
///
/// A report states what this device's evaluator found (master spec §03): it never claims that a
/// feature works. PREREQUISITES_PRESENT means local checks passed, nothing more. States that have no
/// wire value (the platform's "not applicable on this device", which is the peer's job) are left
/// out by the caller.
public enum CapabilityReports {
    /// One local assessment: wire id number, state name (`PREREQUISITES_PRESENT`, …), finding keys.
    public struct Entry: Equatable, Sendable {
        public let id: Int
        public let state: String
        public let prerequisites: [String]
        public init(id: Int, state: String, prerequisites: [String] = []) {
            self.id = id
            self.state = state
            self.prerequisites = prerequisites
        }
    }

    /// Replaces keys dropped for the EV1 limits; itself a valid key.
    public static let omittedKey = "more_prerequisites_omitted"

    /// Wire names without the `CAPABILITY_ID_` prefix, by number (envelope.proto `CapabilityId`).
    static let idNames: [Int: String] = [
        1: "LOCAL_TRANSPORT", 2: "SECURE_PAIRING", 3: "SMS_RECEIVE", 4: "SMS_HISTORY_READ", 5: "SMS_SEND",
        6: "CALL_STATE_OBSERVE", 7: "CALL_ANSWER", 8: "CALL_REJECT", 9: "CALL_END", 10: "CALL_OUTGOING",
        11: "DTMF", 12: "DUAL_SIM_SELECT", 13: "CELLULAR_AUDIO_DOWNLINK", 14: "CELLULAR_AUDIO_UPLINK",
        15: "LOCAL_MEDIA_TRANSPORT", 16: "IOS_LOCKED_DELIVERY", 17: "IOS_SUSPENDED_DELIVERY",
        18: "IOS_FORCE_QUIT_RECOVERY", 19: "ANDROID_REBOOT_RECOVERY", 20: "AIRPODS_ROUTE", 21: "LOCAL_WIFI",
        22: "BLE_AUDIO_TRANSPORT", 23: "WIFI_AWARE", 24: "CONTACTS_READ", 25: "CALL_LOG_READ", 26: "USSD",
        27: "L2CAP_CHANNEL",
    ]

    /// Wire states without the `CAPABILITY_STATE_` prefix (envelope.proto `CapabilityState`).
    static let states: [(name: String, value: SCv1_CapabilityState)] = [
        ("NOT_IMPLEMENTED", .notImplemented), ("UNAVAILABLE", .unavailable), ("NEEDS_PERMISSION", .needsPermission),
        ("NEEDS_ROLE", .needsRole), ("NEEDS_USER_ACTION", .needsUserAction),
        ("PREREQUISITES_PRESENT", .prerequisitesPresent), ("UNKNOWN", .unknown),
    ]

    /// Valid reports for `entries`, in order: unknown or repeated ids are skipped, an unknown state
    /// name becomes UNKNOWN, invalid keys are dropped, and when keys had to be dropped the last kept
    /// slot says so with `omittedKey`. At most `ProtocolLimits.maxCapabilityReports` reports.
    public static func build(_ entries: [Entry]) -> [SCv1_CapabilityReport] {
        var seen = Set<Int>()
        var out: [SCv1_CapabilityReport] = []
        for e in entries {
            if out.count == ProtocolLimits.maxCapabilityReports { break }
            guard idNames[e.id] != nil, let id = SCv1_CapabilityId(rawValue: e.id), seen.insert(e.id).inserted else { continue }
            var r = SCv1_CapabilityReport()
            r.id = id
            r.state = states.first(where: { $0.name == e.state })?.value ?? .unknown
            r.missingPrerequisites = keys(e.prerequisites)
            out.append(r)
        }
        return out
    }

    /// A received report as an `Entry`; a state this build does not know reads as UNKNOWN.
    public static func read(_ report: SCv1_CapabilityReport) -> Entry {
        let state = states.first(where: { $0.value == report.state })?.name ?? "UNKNOWN"
        return Entry(id: report.id.rawValue, state: state, prerequisites: report.missingPrerequisites)
    }

    /// The wire name without its prefix (`SMS_RECEIVE`), or `id_<n>` for an id this build does not know.
    public static func idName(_ id: Int) -> String { idNames[id] ?? "id_\(id)" }

    /// "n reports: STATE=k, …", states in first-seen order: a log line with no personal data.
    public static func summary(_ reports: [SCv1_CapabilityReport]) -> String {
        var order: [String] = []
        var counts: [String: Int] = [:]
        for r in reports {
            let s = read(r).state
            if counts[s] == nil { order.append(s) }
            counts[s, default: 0] += 1
        }
        return "\(reports.count) reports" + order.map { ", \($0)=\(counts[$0]!)" }.joined()
    }

    private static func isKey(_ s: String) -> Bool {
        let n = s.unicodeScalars.count
        guard n >= 1, n <= ProtocolLimits.maxPrerequisiteKeyChars else { return false }
        // [A-Za-z0-9_:.-]
        return s.unicodeScalars.allSatisfy { c in
            (0x61...0x7A).contains(c.value) || (0x41...0x5A).contains(c.value) || (0x30...0x39).contains(c.value)
                || "_:.-".unicodeScalars.contains(c)
        }
    }

    private static func keys(_ raw: [String]) -> [String] {
        var distinct: [String] = []
        for k in raw where !distinct.contains(k) { distinct.append(k) }
        let valid = distinct.filter(isKey)
        let max = ProtocolLimits.maxCapabilityPrerequisites
        if valid.count == distinct.count && valid.count <= max { return valid }
        return Array(valid.prefix(max - 1)) + [omittedKey]
    }
}
