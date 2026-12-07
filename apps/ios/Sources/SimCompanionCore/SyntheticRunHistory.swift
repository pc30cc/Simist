#if DEBUG
// BAT-1 battery-run tooling (docs/lab/BAT-1-design.md section 4): the iPhone's debug history of typed records, fed from
// `LinkSessionModel.note()` through a strict whitelist, and read back after a run through a numbered dump in the live log
// relay. Debug builds only: this whole file is `#if DEBUG`, so a Release build of the package has none of it
// (scripts/mac/check-release-clean.sh looks for its strings in the Release binary). Linux-testable; the app's recorder
// (App/SimCompanion/Link/SyntheticRunRecorder.swift) adds the Darwin clocks, the context reads and the file protection.
// The gateway's side is Kotlin (`:synthrun`); both whitelists are pinned by tests/fixtures/battery-history/lines.tsv.
import Foundation
import SimCompanionProtocol

// MARK: - Records

/// A record value: a number, a boolean or an enum word. Never free text, never an identifier.
public enum RunValue: Equatable, Sendable {
    case int(Int64)
    case bool(Bool)
    case word(String)
}

public struct RunField: Equatable, Sendable {
    public let key: String
    public let value: RunValue
    public init(_ key: String, _ value: RunValue) {
        self.key = key
        self.value = value
    }
}

/// One typed record: its kind and its fields in their fixed order (BAT-1 design 4.1).
public struct RunRecord: Equatable, Sendable {
    public let kind: String
    public let fields: [RunField]

    public init(_ kind: String, _ fields: [RunField] = []) {
        self.kind = kind
        self.fields = fields
    }

    public func int(_ key: String) -> Int64? {
        guard case .int(let v)? = fields.first(where: { $0.key == key })?.value else { return nil }
        return v
    }

    /// `{"k":KIND,<fields>}`: the shared fixture's form (no "v", "i" or clocks); nil when a value is not allowed.
    public var json: String? { RunJson.encode([RunField("k", .word(kind))] + fields) }
}

/// A record's JSON: one object, keys in the given order, typed values only.
public enum RunJson {
    /// An enum word: `^[A-Za-z0-9_.-]{1,40}$`, the only strings a record may hold.
    public static func isWord(_ s: String) -> Bool {
        let u = Array(s.utf8)
        guard (1...40).contains(u.count) else { return false }
        return u.allSatisfy { c in
            (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F || c == 0x2E || c == 0x2D
        }
    }

    static func isKey(_ s: String) -> Bool {
        let u = Array(s.utf8)
        return (1...16).contains(u.count) && u.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x5F }
    }

    /// Nil when a key or a word is not of the allowed form: free text is refused, never escaped.
    public static func encode(_ fields: [RunField]) -> String? {
        var out = "{"
        for (n, f) in fields.enumerated() {
            guard isKey(f.key) else { return nil }
            if n > 0 { out += "," }
            out += "\"\(f.key)\":"
            switch f.value {
            case .int(let v): out += String(v)
            case .bool(let v): out += v ? "true" : "false"
            case .word(let w):
                guard isWord(w) else { return nil }
                out += "\"\(w)\""
            }
        }
        return out + "}"
    }
}

/// The iPhone's context read when a receipt or a process start is tapped (BAT-1 design 4.3, C9 and C10).
public struct SyntheticRunContext: Equatable, Sendable {
    /// `isProtectedDataAvailable`.
    public var pd: Bool
    /// `ProcessInfo.isLowPowerModeEnabled`.
    public var lpm: Bool
    /// `ProcessInfo.thermalState`: nominal, fair, serious, critical (unknown otherwise).
    public var thermal: String
    /// `UIDevice.batteryState`: unknown, unplugged, charging, full.
    public var bat: String
    /// `UIDevice.batteryLevel` in %, -1 when unknown.
    public var pct: Int64
    /// `backgroundTimeRemaining` in whole seconds, -1 in front or when unbounded.
    public var bgLeftS: Int64
    /// `P_TRACED` from `sysctl(KERN_PROC_PID)` (Apple QA1361): a debugger is attached.
    public var dbg: Bool

    public init(pd: Bool, lpm: Bool, thermal: String, bat: String, pct: Int64, bgLeftS: Int64, dbg: Bool) {
        self.pd = pd
        self.lpm = lpm
        self.thermal = thermal
        self.bat = bat
        self.pct = pct
        self.bgLeftS = bgLeftS
        self.dbg = dbg
    }
}

// MARK: - The whitelist

/// The iPhone history's whitelist (BAT-1 design 4.3): a line `note()` logged becomes a typed record when it matches one
/// anchored row, and is dropped otherwise (the pairing check code, CMD, PHONE, NOTIFY and CALLKIT lines, envelope dumps,
/// error text, BLE detail, PONG lines and the dump's own `LK1 HIST …` lines). The link rows are the gateway's
/// (`GatewayLineTap.linkCommon`, Kotlin). Pure: [context] is read only for the rows that need it.
public enum SyntheticRunLineTap {
    public static let states: [String] = LinkState.allCases.map(\.rawValue)
    /// The link events in the Kotlin driver's spelling; the Swift driver prints them lowerCamel (`linkLost`).
    public static let events: [String] = [
        "StartDiscovery", "Stop", "Revoked", "PeerFound", "Connected", "Authenticated", "Negotiated", "QualityDropped",
        "QualityRecovered", "LinkLost", "ReconnectSucceeded", "ReconnectExhausted", "Timeout", "Failed",
    ]
    public static let phases: [String] = LinkPhase.allCases.map(\.rawValue)
    public static let blePhases: [String] = [
        "IDLE", "WAITING_FOR_BLUETOOTH", "BLUETOOTH_OFF", "NOT_ALLOWED", "UNSUPPORTED", "SCANNING", "FOUND", "CONNECTING",
        "DISCOVERING_GATT", "SUBSCRIBING", "READY", "DISCONNECTED", "FAILED",
    ]

    private static let s = states.joined(separator: "|")
    private static let n = "[0-9]{1,9}"
    private static let ms = "[0-9]{1,15}"

    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }

    private static let processStart = rx("^LK1 process start: app=(front|background) protected_data=(yes|no)$")
    private static let app = rx("^LK1 app (front|background) state=([A-Z_]{1,20})( \\(became active\\))?$")
    private static let state = rx("^LK1 state (\(s))$")
    private static let transition = rx(
        "^LK1 (\(s)) -> (\(s)) on ([A-Za-z]{1,40})(?:\\((?:phase=([A-Z]{1,20})|SimCompanionProtocol\\.LinkPhase\\.([a-z]{1,20}))\\))?$")
    private static let ready = rx(
        "^LK1 READY v[0-9]{1,4}\\.[0-9]{1,4} send_limit=[0-9]{1,9} B (authenticated|UNAUTHENTICATED) session=(\(n))( after (\(ms)) ms)?$")
    private static let handshake = rx("^LK1 Noise (PAIRING|RECONNECT) (as|confirmed as) (initiator|responder)(?::.*)?$")
    private static let timerLate = rx("^LK1 (\(s)|refresh) timer ran (\(ms)) ms late(?:: .*)?$")
    private static let limitLate = rx("^LK1 (CONNECTING|AUTHENTICATING|NEGOTIATING) limit fired (\(ms)) ms late$")
    private static let reconnectLimitLate = rx("^LK1 reconnect attempt (\(n)): (GATT setup limit|back-off timer) fired (\(ms)) ms late$")
    private static let reconnectTimerLate = rx("^LK1 reconnect attempt (\(n)): timer ran (\(ms)) ms late(?:: .*)?$")
    private static let probeLate = rx("^LK1 probe deadline ran (\(ms)) ms late(?:: .*)?$")
    private static let qualityDropped = rx("^LK1 no Pong within [0-9]{1,9} ms: link quality dropped$")
    private static let reconnectAttempt = rx("^LK1 reconnect attempt (\(n))/[0-9]{1,9} in (\(ms)) ms$")
    private static let ble = rx("^LK1 BLE (\(blePhases.joined(separator: "|")))(?: \\(.*\\))?$")
    private static let linkUp = rx("^LK1 link up: service discovery and subscribing within [0-9]{1,9} ms$")
    // EV-B04-BG-5 F17: the start request, the manager at process start and iOS's restore, so that the history shows
    // whether the first process after a restart asked for its session and what it found (counts only, no identifier).
    private static let startRequested = rx("^LK1 start requested(: already running, nothing to do)?$")
    private static let bleManager = rx(
        "^LK1 BLE manager at process start: (?:created in ([0-9]{1,15}) ms|(already there)|(not created) \\(Bluetooth not allowed yet\\)); background time left (?:unlimited|([0-9]{1,15}) s)$")
    private static let restored = rx(
        "^LK1 BLE state restored by iOS: (\(n)) peripheral\\(s\\), (\(n)) connected, scan=(yes|no), (\(n)) pending connect\\(s\\) kept$")
    private static let recv = rx(
        "^LK1 SYNTH recv seq=(\(n)) state=(\(s)) authenticated=(true|false) app=(front|background|locked-protected-data) gw_session_ms=(\(ms))$")
    private static let posted = rx("^LK1 SYNTH notification posted seq=(\(n)) ok=(true|false)$")
    private static let notPosted = rx("^LK1 SYNTH notification not posted seq=(\(n)): authorization=([a-z-]{1,20})$")
    private static let settings = rx(
        "^LK1 SYNTH notification settings seq=(\(n)) authorization=([a-z-]{1,20}) alert=([a-z-]{1,20}) lock_screen=([a-z-]{1,20}) center=([a-z-]{1,20}) summary=([a-z-]{1,20}) sound=([a-z-]{1,20})$")

    /// The vocabularies of the notification words (`SyntheticEventNotifier`'s names).
    public static let authorizations = ["not-determined", "denied", "authorized", "provisional", "ephemeral", "unknown"]
    public static let settingWords = ["not-supported", "disabled", "enabled", "unknown"]

    /// The record for [line], or nil when the whitelist drops it.
    public static func parse(_ line: String, context: () -> SyntheticRunContext) -> RunRecord? {
        guard line.hasPrefix("LK1 ") else { return nil }
        if let g = match(processStart, line) {
            return RunRecord("proc", [RunField("place", .word(g[1])), RunField("pd", .bool(g[2] == "yes")),
                                      RunField("dbg", .bool(context().dbg))])
        }
        if let g = match(app, line) {
            guard states.contains(g[2]) else { return nil }
            return RunRecord("app", [RunField("place", .word(g[1])), RunField("state", .word(g[2])),
                                     RunField("became_active", .bool(!g[3].isEmpty))])
        }
        if let g = match(recv, line) {
            guard let seq = Int64(g[1]), let gw = Int64(g[5]) else { return nil }
            let c = context()
            return RunRecord("recv", [
                RunField("seq", .int(seq)), RunField("gw_session_ms", .int(gw)), RunField("state", .word(g[2])),
                RunField("auth", .bool(g[3] == "true")), RunField("place", .word(g[4])), RunField("pd", .bool(c.pd)),
                RunField("lpm", .bool(c.lpm)), RunField("thermal", .word(c.thermal)), RunField("bat", .word(c.bat)),
                RunField("pct", .int(c.pct)), RunField("bg_left_s", .int(c.bgLeftS)), RunField("dbg", .bool(c.dbg)),
            ])
        }
        if let g = match(posted, line), let seq = Int64(g[1]) {
            return RunRecord("post", [RunField("seq", .int(seq)), RunField("ok", .bool(g[2] == "true"))])
        }
        if let g = match(notPosted, line), let seq = Int64(g[1]) {
            guard authorizations.contains(g[2]) else { return nil }
            return RunRecord("post", [RunField("seq", .int(seq)), RunField("ok", .bool(false)), RunField("auth", .word(g[2]))])
        }
        if let g = match(settings, line), let seq = Int64(g[1]) {
            guard authorizations.contains(g[2]), g[3...7].allSatisfy({ settingWords.contains($0) }) else { return nil }
            let keys = ["authorization", "alert", "lock_screen", "center", "summary", "sound"]
            return RunRecord("nset", [RunField("seq", .int(seq))] + keys.enumerated().map { RunField($1, .word(g[$0 + 2])) })
        }
        if let g = match(ready, line), let n = Int64(g[2]) {
            var f = [RunField("ev", .word("ready")), RunField("auth", .word(g[1] == "authenticated" ? "authenticated" : "unauthenticated")),
                     RunField("n", .int(n))]
            if let after = Int64(g[4]) { f.append(RunField("after_uptime_ms", .int(after))) }
            return RunRecord("link", f)
        }
        if let g = match(startRequested, line) { return link("start_requested", RunField("running", .bool(!g[1].isEmpty))) }
        if let g = match(bleManager, line) {
            let made = !g[1].isEmpty ? "created" : (!g[2].isEmpty ? "already" : "not_created")
            var f = [RunField("ev", .word("ble_manager")), RunField("made", .word(made))]
            if let ms = Int64(g[1]) { f.append(RunField("create_ms", .int(ms))) }
            f.append(RunField("bg_left_s", .int(Int64(g[4]) ?? -1)))
            return RunRecord("link", f)
        }
        if let g = match(restored, line), let all = Int64(g[1]), let up = Int64(g[2]), let kept = Int64(g[4]) {
            return link("restored", RunField("peripherals", .int(all)), RunField("connected", .int(up)),
                        RunField("scan", .bool(g[3] == "yes")), RunField("pending_kept", .int(kept)))
        }
        if let g = match(ble, line) { return link("ble", RunField("phase", .word(g[1]))) }
        if match(linkUp, line) != nil { return link("link_up") }
        if line == "LK1 stopped" { return link("session_stop") }
        if line.hasPrefix("LK1 start: session with the Noise handshake") { return link("session_start") }
        return linkCommon(line)
    }

    /// The link rows the gateway's tap has too (Kotlin `GatewayLineTap.linkCommon`).
    static func linkCommon(_ line: String) -> RunRecord? {
        if let g = match(state, line) { return link("state", RunField("state", .word(g[1]))) }
        if let g = match(transition, line) { return transitionRecord(g) }
        if let g = match(handshake, line) {
            return link("handshake", RunField("mode", .word(g[1])), RunField("role", .word(g[3])),
                        RunField("confirmed", .bool(g[2] == "confirmed as")))
        }
        if line.hasPrefix("LK1 handshake failed: ") { return link("handshake_failed") }
        if let g = match(timerLate, line), let late = Int64(g[2]) {
            return link("timer_late", RunField("what", .word(g[1])), RunField("late_ms", .int(late)))
        }
        if let g = match(limitLate, line), let late = Int64(g[2]) {
            return link("limit_late", RunField("what", .word(g[1])), RunField("late_ms", .int(late)))
        }
        if let g = match(reconnectLimitLate, line), let n = Int64(g[1]), let late = Int64(g[3]) {
            return link("limit_late", RunField("what", .word(g[2] == "GATT setup limit" ? "gatt_setup" : "backoff")),
                        RunField("n", .int(n)), RunField("late_ms", .int(late)))
        }
        if let g = match(reconnectTimerLate, line), let n = Int64(g[1]), let late = Int64(g[2]) {
            return link("timer_late", RunField("what", .word("reconnect")), RunField("n", .int(n)), RunField("late_ms", .int(late)))
        }
        if let g = match(probeLate, line), let late = Int64(g[1]) { return link("probe_late", RunField("late_ms", .int(late))) }
        if match(qualityDropped, line) != nil { return link("quality_dropped") }
        if line == "LK1 record received: link quality recovered" { return link("quality_recovered") }
        if let g = match(reconnectAttempt, line), let n = Int64(g[1]), let d = Int64(g[2]) {
            return link("reconnect_attempt", RunField("n", .int(n)), RunField("ms", .int(d)))
        }
        return nil
    }

    private static func transitionRecord(_ g: [String]) -> RunRecord? {
        guard let first = g[3].first else { return nil }
        let on = first.uppercased() + g[3].dropFirst()
        guard events.contains(on) else { return nil }
        let phase: String? = !g[4].isEmpty ? g[4] : (!g[5].isEmpty ? g[5].uppercased() : nil)
        guard (on == "Failed") == (phase != nil) else { return nil }
        if let phase, !phases.contains(phase) { return nil }
        var f = [RunField("ev", .word("transition")), RunField("from", .word(g[1])), RunField("to", .word(g[2])),
                 RunField("on", .word(on))]
        if let phase { f.append(RunField("phase", .word(phase))) }
        return RunRecord("link", f)
    }

    private static func link(_ ev: String, _ fields: RunField...) -> RunRecord {
        RunRecord("link", [RunField("ev", .word(ev))] + fields)
    }

    /// The whole line's groups (index 0 the line; an unmatched optional group is ""), or nil when it does not match.
    private static func match(_ re: NSRegularExpression, _ line: String) -> [String]? {
        let ns = line as NSString
        guard let m = re.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            let r = m.range(at: i)
            return r.location == NSNotFound ? "" : ns.substring(with: r)
        }
    }
}

// MARK: - Clocks, digest, intake, notification id

/// The iPhone's clocks for a record: `m` CLOCK_MONOTONIC (counts sleep on Darwin), `u` uptime (does not), `w` wall.
public protocol SyntheticRunClock {
    func monotonicMs() -> Int64
    func uptimeMs() -> Int64
    func wallMs() -> Int64
}

/// FNV-1a 64 (the dump's digest, printed in decimal so that the privacy scan's hex rule does not read it as an id).
public struct Fnv1a64: Sendable {
    public private(set) var value: UInt64 = 14_695_981_039_346_656_037
    public init() {}
    public mutating func add<S: Sequence>(_ bytes: S) where S.Element == UInt8 {
        for b in bytes {
            value ^= UInt64(b)
            value = value &* 1_099_511_628_211
        }
    }
    public static func digest<S: Sequence>(_ bytes: S) -> UInt64 where S.Element == UInt8 {
        var h = Fnv1a64()
        h.add(bytes)
        return h.value
    }
}

/// A synthetic event's receipt (BAT-1 design 4.3, invariant I1): the `LK1 SYNTH recv` line is noted first (the
/// recorder appends its `recv` record at once), and only then is the notification asked for. So a gateway `acked`
/// implies a `recv` record unless the history has a gap there or the write failed.
public enum SyntheticIntake {
    public static func receive(line: String, note: (String) -> Void, post: () -> Void) {
        note(line)
        post()
    }

    /// The receipt's line, byte for byte the format logged before the history existed (the relay's readers and
    /// `lk1-background-report.py` key on it). [app]: front, background or locked-protected-data.
    public static func recvLine(seq: UInt32, state: String, authenticated: Bool, app: String, gwSessionMs: UInt64) -> String {
        "LK1 SYNTH recv seq=\(seq) state=\(state) authenticated=\(authenticated) app=\(app) gw_session_ms=\(gwSessionMs)"
    }

    /// The notification settings read just before a test notification is asked for (`nset` record); words from
    /// `SyntheticRunLineTap.authorizations` and `settingWords`.
    public static func settingsLine(seq: UInt32, authorization: String, alert: String, lockScreen: String, center: String,
                                    summary: String, sound: String) -> String {
        "LK1 SYNTH notification settings seq=\(seq) authorization=\(authorization) alert=\(alert) lock_screen=\(lockScreen)"
            + " center=\(center) summary=\(summary) sound=\(sound)"
    }
}

/// The synthetic notification's id: `sc-synthetic-<seq>-<gw_session_ms>-<uptime ns>`. `gw_session_ms` lets the
/// delivered list match an event without a clock; the uptime suffix keeps a duplicate receipt's notification apart. The
/// old form (`sc-synthetic-<seq>-<uptime ns>`, before this change) is counted, never matched.
public enum SyntheticNotificationId {
    public static let prefix = "sc-synthetic-"

    public enum Parsed: Equatable, Sendable {
        case current(seq: UInt32, gwSessionMs: UInt64)
        case oldForm
        case other
    }

    public static func make(seq: UInt32, gwSessionMs: UInt64, uptimeNs: UInt64) -> String {
        "\(prefix)\(seq)-\(gwSessionMs)-\(uptimeNs)"
    }

    public static func parse(_ id: String) -> Parsed {
        guard id.hasPrefix(prefix) else { return .other }
        let parts = id.dropFirst(prefix.count).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 } }) else { return .other }
        switch parts.count {
        case 3:
            guard let seq = UInt32(parts[0]), let gw = UInt64(parts[1]), UInt64(parts[2]) != nil else { return .other }
            return .current(seq: seq, gwSessionMs: gw)
        case 2:
            return .oldForm
        default:
            return .other
        }
    }
}

/// One delivered synthetic notification at read-back (`getDeliveredNotifications`): iOS's own delivery date.
public struct SyntheticDelivered: Equatable, Sendable {
    public let seq: UInt32
    public let gwSessionMs: UInt64
    public let dateMs: Int64
    public init(seq: UInt32, gwSessionMs: UInt64, dateMs: Int64) {
        self.seq = seq
        self.gwSessionMs = gwSessionMs
        self.dateMs = dateMs
    }
}

// MARK: - Stores

/// What is in the current file when the history first reads it.
public struct RunStoreState: Equatable, Sendable {
    public var records: Int
    public var bytes: Int
    public var softCap: Bool
    public var hardCap: Bool
    public init(records: Int, bytes: Int, softCap: Bool = false, hardCap: Bool = false) {
        self.records = records
        self.bytes = bytes
        self.softCap = softCap
        self.hardCap = hardCap
    }
}

/// Where the history's lines go: Application Support in the app ([FileSyntheticRunStore]), memory in tests.
public protocol SyntheticRunStore: AnyObject {
    /// The current file's records, bytes and caps already written; nil when it cannot be read now (before the first
    /// unlock after a restart, when its protection class keeps it closed).
    func open() -> RunStoreState?
    /// Appends one whole line (with its `\n`); false when it was not written.
    func append(_ line: Data) -> Bool
    /// The current file's bytes; nil when it cannot be read.
    func readAll() -> Data?
    /// Starts a new file; the current one becomes the previous generation (one kept).
    func rotate() -> Bool
}

public final class MemorySyntheticRunStore: SyntheticRunStore {
    /// false: the file exists but cannot be read or written (before the first unlock): `open()` is nil.
    public var available = true
    /// true: appends fail, the file reads as it is (a full disk, an I/O error).
    public var failing = false
    /// true: the file does not exist yet and cannot be created (before the first unlock, in a protected directory):
    /// `open()` gives 0 records, as `FileSyntheticRunStore` does for a missing file, and every append fails.
    public var creatable = true
    /// false: a new file cannot be started (the current one stays).
    public var rotatable = true
    public private(set) var lines: [String] = []
    public private(set) var previous: [String] = []
    public init() {}

    public func open() -> RunStoreState? {
        available ? RunStoreState(records: lines.count, bytes: lines.reduce(0) { $0 + $1.utf8.count }) : nil
    }
    public func append(_ line: Data) -> Bool {
        guard available, !failing, creatable || !lines.isEmpty else { return false }
        lines.append(String(decoding: line, as: UTF8.self))
        return true
    }
    public func readAll() -> Data? { available ? Data(lines.joined().utf8) : nil }
    public func rotate() -> Bool {
        guard rotatable else { return false }
        previous = lines
        lines = []
        return true
    }
}

/// The history's file in the app's container (Application Support): created with the protection class
/// `completeUntilFirstUserAuthentication` (readable after the first unlock, also while locked) and excluded from backups,
/// as the SMS notice mark (`SmsNoticeMarkFile`). Records are appended (seek, write, close), never atomically rewritten,
/// so the exclusion stays set; nothing gets a weaker class and the Keychain is not touched. One previous generation.
public final class FileSyntheticRunStore: SyntheticRunStore {
    public static let name = "sc-synth-history-v1.jsonl"
    public static let previousName = "sc-synth-history-v1.prev.jsonl"

    private let directory: () -> URL?

    public init(locating directory: @escaping () -> URL?) {
        self.directory = directory
    }

    public convenience init(directory: URL?) {
        self.init(locating: { directory })
    }

    public static func applicationSupport() -> FileSyntheticRunStore {
        FileSyntheticRunStore(locating: {
            try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        })
    }

    public var url: URL? { directory()?.appendingPathComponent(Self.name, isDirectory: false) }
    public var previousURL: URL? { directory()?.appendingPathComponent(Self.previousName, isDirectory: false) }

    public func open() -> RunStoreState? {
        guard let url else { return nil }
        guard FileManager.default.fileExists(atPath: url.path) else { return RunStoreState(records: 0, bytes: 0) }
        guard var data = try? Data(contentsOf: url) else { return nil }
        if let last = data.last, last != 0x0A {
            // A line cut off by a process end in its write: end it, so `i` stays the line number (the report flags it).
            guard append(Data([0x0A])) else { return nil }
            data.append(0x0A)
        }
        let lines = data.split(separator: 0x0A, omittingEmptySubsequences: false).dropLast().map { String(decoding: $0, as: UTF8.self) }
        return RunStoreState(
            records: lines.count, bytes: data.count,
            softCap: lines.contains { $0.contains("\"k\":\"cap\"") && $0.contains("\"level\":\"soft\"") },
            hardCap: lines.contains { $0.contains("\"k\":\"cap\"") && $0.contains("\"level\":\"hard\"") })
    }

    public func append(_ line: Data) -> Bool {
        guard let url else { return false }
        if !FileManager.default.fileExists(atPath: url.path) {
            guard create(url) else { return false }
        }
        guard let h = try? FileHandle(forWritingTo: url) else { return false }
        defer { try? h.close() }
        do {
            _ = try h.seekToEnd()
            try h.write(contentsOf: line)
            return true
        } catch {
            return false
        }
    }

    public func readAll() -> Data? {
        guard let url else { return nil }
        guard FileManager.default.fileExists(atPath: url.path) else { return Data() }
        return try? Data(contentsOf: url)
    }

    public func rotate() -> Bool {
        guard let url, let previousURL else { return false }
        guard FileManager.default.fileExists(atPath: url.path) else { return true }
        try? FileManager.default.removeItem(at: previousURL)
        return (try? FileManager.default.moveItem(at: url, to: previousURL)) != nil
    }

    private func create(_ url: URL) -> Bool {
        var attributes: [FileAttributeKey: Any] = [:]
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
        #endif
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: attributes) else { return false }
        #if canImport(Darwin)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = url
        do {
            try target.setResourceValues(values)
        } catch {
            // Never keep a file that may not be excluded from backups.
            try? FileManager.default.removeItem(at: url)
            return false
        }
        #endif
        return true
    }
}

// MARK: - The history

/// The iPhone's debug history (BAT-1 design 4.3): one JSON object per line, `{"v":1,"i":N,"k":KIND,"m":…,"u":…,"w":…,
/// <fields>}`, appended when it happens. Before the first unlock after a restart the file cannot be opened: records then
/// wait in memory (at most [queueLimit]) and are written when the store can be written again (the recorder calls
/// [storeMayBeWritable] at `protectedDataDidBecomeAvailable`), followed by `gap{lost}` when some were dropped. Caps as on
/// the gateway: link, power, app and pd records stop at 18 000 with one `cap{level:"soft"}`, the rest go on to 20 000
/// records or 2 MiB and the file's last record, `cap{level:"hard"}`.
public final class SyntheticRunHistory {
    public struct Caps: Equatable, Sendable {
        public var softRecords = 18_000
        public var hardRecords = 20_000
        public var hardBytes = 2 * 1024 * 1024
        public var softBytes: Int { hardBytes / 10 * 9 }
        public init(softRecords: Int = 18_000, hardRecords: Int = 20_000, hardBytes: Int = 2 * 1024 * 1024) {
            self.softRecords = softRecords
            self.hardRecords = hardRecords
            self.hardBytes = hardBytes
        }
    }

    public static let version: Int64 = 1
    public static let maxRecordBytes = 400
    public static let softKinds: Set<String> = ["link", "power", "app", "pd"]
    public static let queueLimit = 64

    private struct Pending {
        let record: RunRecord
        let m: Int64
        let u: Int64
        let w: Int64
    }

    private let store: SyntheticRunStore
    private let clock: SyntheticRunClock
    private let caps: Caps
    private var opened: RunStoreState?
    /// A write succeeded in this process: a later failure is a write failure, never "before the first unlock".
    private var confirmed = false
    private var queue: [Pending] = []
    private var lost: Int64 = 0

    public private(set) var writeFailures = 0
    /// Called with the failure count after each write failure (the recorder logs `LK1 HIST write failed count=N`).
    public var onWriteFailure: ((Int) -> Void)?

    public init(store: SyntheticRunStore, clock: SyntheticRunClock, caps: Caps = Caps()) {
        self.store = store
        self.clock = clock
        self.caps = caps
    }

    /// Records in the current file (as far as this process knows).
    public var records: Int { opened?.records ?? 0 }
    /// Records waiting for the first unlock.
    public var waiting: Int { queue.count }
    /// Records dropped while waiting (the next `gap{lost}`).
    public var dropped: Int64 { lost }

    /// Taps [line]: appends its record when the whitelist keeps it. The record's clocks are those of now.
    @discardableResult
    public func tap(_ line: String, context: () -> SyntheticRunContext) -> Bool {
        guard let r = SyntheticRunLineTap.parse(line, context: context) else { return false }
        append(r)
        return true
    }

    /// Appends [record] with the clocks of now: at once when the store can be written, else after the queued ones.
    public func append(_ record: RunRecord) {
        let p = Pending(record: record, m: clock.monotonicMs(), u: clock.uptimeMs(), w: clock.wallMs())
        if !queue.isEmpty { flush() }
        if !queue.isEmpty {
            enqueue(p)
            return
        }
        switch write(p) {
        case .written, .refused: break
        case .unavailable: enqueue(p)
        }
    }

    /// The store may be writable now (`protectedDataDidBecomeAvailable`): writes the waiting records, then the gap.
    public func storeMayBeWritable() { flush() }

    /// Starts a new file with [begin] as its first record; the previous file's record count. When the store cannot start
    /// a new file it counts as a write failure and the current file stays, with its count and caps, without [begin].
    @discardableResult
    public func newHistory(begin: RunRecord) -> Int {
        let previous = ensureOpen() ? records : 0
        guard store.rotate() else { failed(); return previous } // no reset: its next record keeps its index
        opened = RunStoreState(records: 0, bytes: 0)
        append(begin)
        return previous
    }

    /// The numbered dump for the live relay (BAT-1 design 4.3): `LK1 HIST begin n=N bytes=B queued=Q lost=L`, one
    /// `LK1 HIST k/N <record>` per record from 0, one `LK1 HIST delivered …` per new-form delivered notification, and
    /// `LK1 HIST end n=N digest=D delivered=X old_form=Y`. D is FNV-1a 64 over each record's bytes followed by `\n`.
    public func dumpLines(delivered: [SyntheticDelivered], oldForm: Int) -> [String] {
        guard let data = store.readAll() else {
            return ["LK1 HIST unreadable queued=\(queue.count) lost=\(lost)"]
        }
        let lines = data.split(separator: 0x0A, omittingEmptySubsequences: false)
        let records = data.last == 0x0A ? Array(lines.dropLast()) : Array(lines)
        var h = Fnv1a64()
        var out = ["LK1 HIST begin n=\(records.count) bytes=\(data.count) queued=\(queue.count) lost=\(lost)"]
        for (k, r) in records.enumerated() {
            h.add(r)
            h.add(CollectionOfOne(UInt8(0x0A)))
            out.append("LK1 HIST \(k)/\(records.count) \(String(decoding: r, as: UTF8.self))")
        }
        for d in delivered {
            out.append("LK1 HIST delivered seq=\(d.seq) gw_session_ms=\(d.gwSessionMs) date_ms=\(d.dateMs)")
        }
        out.append("LK1 HIST end n=\(records.count) digest=\(h.value) delivered=\(delivered.count) old_form=\(oldForm)")
        return out
    }

    // MARK: Private

    private enum Outcome { case written, refused, unavailable }

    private func ensureOpen() -> Bool {
        if opened != nil { return true }
        guard let o = store.open() else { return false }
        opened = o
        return true
    }

    private func enqueue(_ p: Pending) {
        if queue.count < Self.queueLimit { queue.append(p) } else { lost += 1 }
    }

    private func flush() {
        while let p = queue.first {
            if case .unavailable = write(p) { return }
            queue.removeFirst()
        }
        if lost > 0 {
            let g = Pending(record: RunRecord("gap", [RunField("lost", .int(lost))]), m: clock.monotonicMs(),
                            u: clock.uptimeMs(), w: clock.wallMs())
            if case .unavailable = write(g) { return }
            lost = 0
        }
    }

    private func write(_ p: Pending) -> Outcome {
        guard ensureOpen(), var o = opened else { return .unavailable }
        if o.hardCap { return .refused }
        guard let line = encode(o.records, p.record, p) else { return .refused }
        if o.records + 1 >= caps.hardRecords || o.bytes + line.count + Self.maxRecordBytes > caps.hardBytes {
            o.hardCap = true
            opened = o
            if let cap = encode(o.records, RunRecord("cap", [RunField("level", .word("hard"))]), p) { _ = put(cap) }
            return .refused
        }
        if Self.softKinds.contains(p.record.kind) && (o.records >= caps.softRecords || o.bytes + line.count > caps.softBytes) {
            if !o.softCap {
                o.softCap = true
                opened = o
                if let cap = encode(o.records, RunRecord("cap", [RunField("level", .word("soft"))]), p) { _ = put(cap) }
            }
            return .refused
        }
        return put(line)
    }

    private func put(_ line: Data) -> Outcome {
        if store.append(line) {
            confirmed = true
            opened?.records += 1
            opened?.bytes += line.count
            return .written
        }
        if !confirmed { return .unavailable }
        failed()
        return .refused
    }

    private func failed() {
        writeFailures += 1
        onWriteFailure?(writeFailures)
    }

    private func encode(_ i: Int, _ r: RunRecord, _ p: Pending) -> Data? {
        let head = [RunField("v", .int(Self.version)), RunField("i", .int(Int64(i))), RunField("k", .word(r.kind)),
                    RunField("m", .int(p.m)), RunField("u", .int(p.u)), RunField("w", .int(p.w))]
        guard let json = RunJson.encode(head + r.fields) else { return nil }
        let data = Data((json + "\n").utf8)
        return data.count <= Self.maxRecordBytes ? data : nil
    }
}
#endif
