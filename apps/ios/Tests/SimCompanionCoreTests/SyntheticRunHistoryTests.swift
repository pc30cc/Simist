#if DEBUG
// BAT-1 (docs/lab/BAT-1-design.md section 9.3): the iPhone's debug history in the Kit, on Linux. The file protection and
// the backup exclusion are Darwin-only (not tested here); the app's recorder, the `note()` hook, the notifier lines and
// the buttons are built only by Xcode.
import Foundation
import SimCompanionProtocol
import Testing
@testable import SimCompanionCore

private let repoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func fixture(_ name: String) throws -> String {
    try String(contentsOf: repoRoot.appendingPathComponent("tests/fixtures/battery-history/\(name)"), encoding: .utf8)
}

private struct FixtureRow {
    let keep: Bool
    let line: String
    let expected: String
}

/// The shared fixture's iPhone rows, and the fixed context its `proc` and `recv` rows were written with.
private func iosRows() throws -> (rows: [FixtureRow], context: SyntheticRunContext) {
    var rows: [FixtureRow] = []
    var context: SyntheticRunContext?
    for raw in try fixture("lines.tsv").split(separator: "\n", omittingEmptySubsequences: false) {
        let line = String(raw)
        if line.hasPrefix("# context: ") {
            var kv: [String: String] = [:]
            for pair in line.dropFirst("# context: ".count).split(separator: " ") {
                let p = pair.split(separator: "=", maxSplits: 1).map(String.init)
                kv[p[0]] = p[1]
            }
            context = SyntheticRunContext(
                pd: kv["pd"] == "true", lpm: kv["lpm"] == "true", thermal: kv["thermal"]!, bat: kv["bat"]!,
                pct: Int64(kv["pct"]!)!, bgLeftS: Int64(kv["bg_left_s"]!)!, dbg: kv["dbg"] == "true")
            continue
        }
        if line.isEmpty || line.hasPrefix("#") { continue }
        let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        precondition(f.count == 4, "fixture row with \(f.count) fields")
        guard f[0] == "ios" else { continue }
        rows.append(FixtureRow(keep: f[1] == "keep", line: f[2], expected: f[3]))
    }
    return (rows, context!)
}

private let testContext = SyntheticRunContext(pd: false, lpm: false, thermal: "nominal", bat: "unplugged", pct: 80,
                                              bgLeftS: -1, dbg: false)

private final class FakeClock: SyntheticRunClock {
    var m: Int64 = 5_000_000
    var u: Int64 = 4_000_000
    var w: Int64 = 1_796_546_400_000
    func monotonicMs() -> Int64 { m }
    func uptimeMs() -> Int64 { u }
    func wallMs() -> Int64 { w }
    func advance(_ ms: Int64, sleptMs: Int64 = 0) {
        m += ms
        u += ms - sleptMs
        w += ms
    }
}

private func recvLine(_ seq: UInt32) -> String {
    SyntheticIntake.recvLine(seq: seq, state: "READY", authenticated: true, app: "locked-protected-data", gwSessionMs: 1_912_003)
}

/// The JSON object of a stored line, for field checks.
private func object(_ line: String) throws -> [String: Any] {
    try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
}

@Suite struct SyntheticRunHistoryTests {
    // MARK: The whitelist

    @Test func everyFixtureRowGivesItsRecordOrIsDropped() throws {
        let (rows, context) = try iosRows()
        #expect(rows.count >= 60)
        #expect(context == testContext)
        for row in rows {
            let record = SyntheticRunLineTap.parse(row.line) { context }
            if row.keep {
                #expect(record?.json == row.expected, "kept row: \(row.line)")
            } else {
                #expect(record == nil, "dropped row: \(row.line)")
                #expect(row.expected == "-")
            }
        }
    }

    @Test func noCommandPhoneOrCheckCodeLineEntersTheHistory() throws {
        let lines = [
            "LK1 pairing confirmation code 123456",
            "LK1 pairing confirmation code 654321 (compare it with the gateway)",
            "LK1 CMD sms_send op=7 state=SENT",
            "LK1 CMD call_dial op=8 state=QUEUED",
            "LK1 PHONE sync page 3 rows=50",
            "LK1 NOTIFY sms id=12 posted",
            "LK1 CALLKIT report incoming ok",
            "LK1 envelope received: ping(SimCompanionProtocol.SCv1_Ping)",
            "LK1 PONG n=3 rtt=41.2 ms median=40.0 ms session=1",
            "LK1 state READY 123456",
            "LK1 BLE FAILED: 123456",
        ]
        let store = MemorySyntheticRunStore()
        let history = SyntheticRunHistory(store: store, clock: FakeClock())
        for l in lines {
            #expect(SyntheticRunLineTap.parse(l) { testContext } == nil, "\(l)")
            #expect(!history.tap(l) { testContext })
        }
        #expect(store.lines.isEmpty)
        // No fixture record anywhere carries the check code.
        for row in try iosRows().rows where row.keep {
            #expect(!row.expected.contains("123456"))
        }
    }

    @Test func noFreeTextEverReachesARecord() {
        let tails = [
            "LK1 BLE FAILED (connect failed: %@)", "LK1 handshake failed: %@", "LK1 CONNECTING timer ran 31000 ms late: %@",
            "LK1 probe deadline ran 7000 ms late: %@", "LK1 Noise RECONNECT confirmed as initiator: %@",
            "LK1 start: session with the Noise handshake (%@)", "LK1 reconnect attempt 1: timer ran 4000 ms late: %@",
        ]
        var rng = SystemRandomNumberGenerator()
        let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 :-_.()")
        for n in 0..<1_000 {
            let token = "Zq" + String((0..<12).map { _ in alphabet.randomElement(using: &rng)! }) + "Xj"
            let line = tails[n % tails.count].replacingOccurrences(of: "%@", with: token)
            let record = SyntheticRunLineTap.parse(line) { testContext }
            #expect(record != nil, "\(line)")
            #expect(record?.json?.contains("Zq") == false, "\(line)")
            #expect(record?.json?.contains("Xj") == false, "\(line)")
        }
    }

    @Test func histDumpLinesAreNeverTapped() {
        let store = MemorySyntheticRunStore()
        let history = SyntheticRunHistory(store: store, clock: FakeClock())
        #expect(history.tap("LK1 state READY") { testContext })
        #expect(history.tap(recvLine(2001)) { testContext })
        let dump = history.dumpLines(delivered: [SyntheticDelivered(seq: 2001, gwSessionMs: 1_912_003, dateMs: 1_796_546_400_790)],
                                     oldForm: 1)
        #expect(dump.count == 5)
        for l in dump + ["LK1 HIST new prev=2", "LK1 HIST write failed count=1", "LK1 HIST unreadable queued=0 lost=0"] {
            #expect(!history.tap(l) { testContext }, "\(l)")
        }
        #expect(store.lines.count == 2)
    }

    @Test func bothLateTimerFormsAreKept() throws {
        let ran = SyntheticRunLineTap.parse("LK1 CONNECTING timer ran 31000 ms late: this side was paused") { testContext }
        #expect(ran?.json == #"{"k":"link","ev":"timer_late","what":"CONNECTING","late_ms":31000}"#)
        let fired = SyntheticRunLineTap.parse("LK1 NEGOTIATING limit fired 2400 ms late") { testContext }
        #expect(fired?.json == #"{"k":"link","ev":"limit_late","what":"NEGOTIATING","late_ms":2400}"#)
        let backoff = SyntheticRunLineTap.parse("LK1 reconnect attempt 4: back-off timer fired 1200 ms late") { testContext }
        #expect(backoff?.json == #"{"k":"link","ev":"limit_late","what":"backoff","n":4,"late_ms":1200}"#)
        let gatt = SyntheticRunLineTap.parse("LK1 reconnect attempt 1: GATT setup limit fired 650 ms late") { testContext }
        #expect(gatt?.json == #"{"k":"link","ev":"limit_late","what":"gatt_setup","n":1,"late_ms":650}"#)
        let refresh = SyntheticRunLineTap.parse("LK1 refresh timer ran 900 ms late: this side was paused") { testContext }
        #expect(refresh?.json == #"{"k":"link","ev":"timer_late","what":"refresh","late_ms":900}"#)
    }

    /// The iPhone driver prints transitions as `\(event)` (LinkDriver.swift): every event has its word, and a failure its
    /// phase. Pins the Swift spelling the tap turns into the Kotlin one.
    @Test func everyLinkEventPrintsAWordTheTapKnows() {
        let events: [LinkEvent] = [
            .startDiscovery, .stop, .revoked, .peerFound, .connected, .authenticated, .negotiated, .qualityDropped,
            .qualityRecovered, .linkLost, .reconnectSucceeded, .reconnectExhausted, .timeout,
        ] + LinkPhase.allCases.map { .failed($0) }
        for ev in events {
            let line = "LK1 READY -> RECONNECTING on \(ev)"
            let record = SyntheticRunLineTap.parse(line) { testContext }
            #expect(record != nil, "\(line)")
            if case .failed(let phase) = ev {
                #expect(record?.json?.hasSuffix(#""on":"Failed","phase":"\#(phase.rawValue)"}"#) == true, "\(line)")
            }
        }
        #expect(SyntheticRunLineTap.events.count == 14)
    }

    // MARK: The history

    @Test func aReceiptIsAppendedAtOnceWhenTheStoreIsWritable() throws {
        let store = MemorySyntheticRunStore()
        let clock = FakeClock()
        let history = SyntheticRunHistory(store: store, clock: clock)
        #expect(history.tap(recvLine(2001)) { testContext })
        #expect(store.lines.count == 1)
        #expect(history.waiting == 0)
        #expect(history.records == 1)
        let line = try #require(store.lines.first)
        #expect(line.hasSuffix("\n"))
        #expect(line.hasPrefix(#"{"v":1,"i":0,"k":"recv","m":5000000,"u":4000000,"w":1796546400000,"seq":2001,"#))
        clock.advance(40)
        #expect(history.tap("LK1 SYNTH notification posted seq=2001 ok=true") { testContext })
        #expect(store.lines.count == 2)
        #expect(store.lines[1] == #"{"v":1,"i":1,"k":"post","m":5000040,"u":4000040,"w":1796546400040,"seq":2001,"ok":true}"# + "\n")
    }

    @Test func beforeTheFirstUnlockRecordsWaitAndAGapCountsWhatWasLost() throws {
        let store = MemorySyntheticRunStore()
        store.available = false
        let clock = FakeClock()
        let history = SyntheticRunHistory(store: store, clock: clock)
        for n in 0..<70 {
            history.append(RunRecord("pd", [RunField("available", .bool(false)), RunField("n", .int(Int64(n)))]))
            clock.advance(1_000, sleptMs: 400)
        }
        #expect(store.lines.isEmpty)
        #expect(history.waiting == SyntheticRunHistory.queueLimit)
        #expect(history.dropped == 6)
        history.storeMayBeWritable() // still locked: nothing changes
        #expect(store.lines.isEmpty)
        store.available = true
        history.storeMayBeWritable()
        #expect(history.waiting == 0)
        #expect(history.dropped == 0)
        #expect(store.lines.count == 65)
        // The waiting records keep their order and the clocks of the moment they were tapped.
        let first = try object(store.lines[0])
        #expect(first["i"] as? Int == 0)
        #expect(first["m"] as? Int == 5_000_000)
        let last = try object(store.lines[63])
        #expect(last["n"] as? Int == 63)
        #expect(last["u"] as? Int == 4_000_000 + 63 * 600)
        #expect(store.lines[64].contains(#""i":64,"k":"gap","#))
        #expect(store.lines[64].hasSuffix(#""lost":6}"# + "\n"))
    }

    @Test func aWriteFailureAfterAWriteIsCountedAndNotQueued() {
        let store = MemorySyntheticRunStore()
        let history = SyntheticRunHistory(store: store, clock: FakeClock())
        var reported: [Int] = []
        history.onWriteFailure = { reported.append($0) }
        #expect(history.tap("LK1 state READY") { testContext })
        store.failing = true
        #expect(history.tap(recvLine(2001)) { testContext })
        #expect(history.waiting == 0)
        #expect(history.writeFailures == 1)
        #expect(reported == [1])
        store.failing = false
        #expect(history.tap(recvLine(2002)) { testContext })
        // The failed record took no index.
        #expect(store.lines.count == 2)
        #expect(store.lines[1].contains(#""i":1,"k":"recv""#))
    }

    @Test func capsStopLinkRecordsFirst() throws {
        let store = MemorySyntheticRunStore()
        let history = SyntheticRunHistory(store: store, clock: FakeClock(),
                                          caps: SyntheticRunHistory.Caps(softRecords: 5, hardRecords: 10))
        for _ in 0..<8 { history.tap("LK1 state READY") { testContext } }
        #expect(store.lines.count == 6)
        #expect(store.lines[5].contains(#""k":"cap""#) && store.lines[5].contains(#""level":"soft""#))
        for seq in 1...8 { history.tap(recvLine(UInt32(seq))) { testContext } }
        history.tap("LK1 state DEGRADED") { testContext }
        #expect(store.lines.count == 10)
        #expect(store.lines.filter { $0.contains(#""level":"soft""#) }.count == 1)
        #expect(store.lines[9].contains(#""i":9,"k":"cap""#) && store.lines[9].contains(#""level":"hard""#))
        #expect(store.lines[6...8].allSatisfy { $0.contains(#""k":"recv""#) })
        history.tap(recvLine(99)) { testContext }
        #expect(store.lines.count == 10)
        #expect(SyntheticRunHistory.Caps() == SyntheticRunHistory.Caps(softRecords: 18_000, hardRecords: 20_000,
                                                                          hardBytes: 2 * 1024 * 1024))
    }

    @Test func aDumpNumbersEveryRecordOnceFromZero() throws {
        let store = MemorySyntheticRunStore()
        let clock = FakeClock()
        let history = SyntheticRunHistory(store: store, clock: clock)
        for seq in 1...12 {
            history.tap(recvLine(UInt32(seq))) { testContext }
            clock.advance(60_000)
        }
        let delivered = [SyntheticDelivered(seq: 3, gwSessionMs: 1_912_003, dateMs: 1_796_546_700_790)]
        let dump = history.dumpLines(delivered: delivered, oldForm: 2)
        let bytes = store.lines.reduce(0) { $0 + $1.utf8.count }
        #expect(dump.first == "LK1 HIST begin n=12 bytes=\(bytes) queued=0 lost=0")
        for k in 0..<12 {
            #expect(dump[k + 1] == "LK1 HIST \(k)/12 " + store.lines[k].dropLast())
        }
        #expect(dump[13] == "LK1 HIST delivered seq=3 gw_session_ms=1912003 date_ms=1796546700790")
        let digest = Fnv1a64.digest(Data(store.lines.joined().utf8))
        #expect(dump.last == "LK1 HIST end n=12 digest=\(digest) delivered=1 old_form=2")
        #expect(dump.count == 15)
        store.available = false
        #expect(history.dumpLines(delivered: [], oldForm: 0) == ["LK1 HIST unreadable queued=0 lost=0"])
    }

    @Test func theDigestMatchesTheGoldenVector() throws {
        var records: [String] = []
        var values: [String: UInt64] = [:]
        for raw in try fixture("digest-golden.txt").split(separator: "\n") where !raw.hasPrefix("#") {
            let f = raw.split(separator: "\t", maxSplits: 1).map(String.init)
            if f[0] == "record" { records.append(f[1]) } else { values[f[0]] = UInt64(f[1]) }
        }
        #expect(records.count == 4)
        #expect(Fnv1a64.digest(Data()) == values["empty"])
        #expect(Fnv1a64.digest(Data((records[0] + "\n").utf8)) == values["first"])
        #expect(Fnv1a64.digest(Data(records.map { $0 + "\n" }.joined().utf8)) == values["digest"])
        #expect(values["digest"] != values["no_newline"])
        #expect(Fnv1a64.digest(Data("a".utf8)) == 12_638_187_200_555_641_996)
        // The dump's own digest over the same records as stored lines.
        let store = MemorySyntheticRunStore()
        for r in records { #expect(store.append(Data((r + "\n").utf8))) }
        let end = SyntheticRunHistory(store: store, clock: FakeClock()).dumpLines(delivered: [], oldForm: 0).last
        #expect(end == "LK1 HIST end n=4 digest=\(values["digest"]!) delivered=0 old_form=0")
    }

    @Test func aNewHistoryRotatesAndBeginsWithItsRecord() {
        let store = MemorySyntheticRunStore()
        let history = SyntheticRunHistory(store: store, clock: FakeClock())
        history.tap("LK1 state READY") { testContext }
        history.tap(recvLine(1)) { testContext }
        let begin = RunRecord("begin", [RunField("why", .word("button")), RunField("state", .word("READY"))])
        #expect(history.newHistory(begin: begin) == 2)
        #expect(store.previous.count == 2)
        #expect(store.lines.count == 1)
        #expect(store.lines[0].hasPrefix(#"{"v":1,"i":0,"k":"begin","#))
        #expect(history.records == 1)
    }

    @Test func aNewHistoryThatCannotRotateKeepsTheCurrentFileAndItsIndex() {
        let store = MemorySyntheticRunStore()
        let history = SyntheticRunHistory(store: store, clock: FakeClock())
        var reported: [Int] = []
        history.onWriteFailure = { reported.append($0) }
        history.tap("LK1 state READY") { testContext }
        history.tap(recvLine(1)) { testContext }
        store.rotatable = false
        let begin = RunRecord("begin", [RunField("why", .word("button")), RunField("state", .word("READY"))])
        #expect(history.newHistory(begin: begin) == 2)
        #expect(reported == [1])
        #expect(history.records == 2)
        #expect(store.previous.isEmpty)
        history.tap(recvLine(2)) { testContext }
        #expect(store.lines.count == 3)
        #expect(store.lines[2].contains(#""i":2,"k":"recv""#))
        #expect(!store.lines.contains { $0.contains(#""k":"begin""#) })
    }

    /// Before the first unlock with no file yet: `open()` gives 0 records (a missing file, as FileSyntheticRunStore says)
    /// but the file cannot be created, so the append fails. Nothing was written in this process yet, so that is not a
    /// write failure: the record waits in memory and is written later, with `gap{lost}` for what did not fit.
    @Test func beforeTheFirstUnlockWithoutAFileRecordsWaitAndAreFlushedWithTheirGap() throws {
        let store = MemorySyntheticRunStore()
        store.creatable = false
        let clock = FakeClock()
        let history = SyntheticRunHistory(store: store, clock: clock)
        var reported: [Int] = []
        history.onWriteFailure = { reported.append($0) }
        #expect(history.tap(recvLine(2001)) { testContext })
        #expect(store.lines.isEmpty)
        #expect(history.waiting == 1)
        #expect(history.writeFailures == 0)
        for n in 0..<66 {
            clock.advance(1_000)
            history.append(RunRecord("pd", [RunField("available", .bool(false)), RunField("n", .int(Int64(n)))]))
        }
        #expect(history.waiting == SyntheticRunHistory.queueLimit)
        #expect(history.dropped == 3)
        history.storeMayBeWritable() // still no file: nothing changes
        #expect(store.lines.isEmpty)
        #expect(history.waiting == SyntheticRunHistory.queueLimit)
        store.creatable = true
        history.storeMayBeWritable()
        #expect(history.waiting == 0)
        #expect(history.dropped == 0)
        #expect(history.writeFailures == 0)
        #expect(reported.isEmpty)
        #expect(store.lines.count == 65)
        #expect(store.lines[0].hasPrefix(#"{"v":1,"i":0,"k":"recv","m":5000000,"#))
        let last = try object(store.lines[63])
        #expect(last["n"] as? Int == 62)
        #expect(store.lines[64].contains(#""i":64,"k":"gap","#))
        #expect(store.lines[64].hasSuffix(#""lost":3}"# + "\n"))
    }

    /// The records the history writes itself (gap, caps) have the keys, in order, of the shared fixture records.tsv.
    @Test func theRecordsItWritesHaveTheSharedFixturesKeys() throws {
        func form(_ json: String) throws -> [String] {
            let re = try NSRegularExpression(pattern: "\"([a-z_]+)\":")
            let ns = json as NSString
            return re.matches(in: json, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
                .filter { !["v", "i", "m", "u", "w"].contains($0) }
        }
        var rows: Set<[String]> = []
        for raw in try fixture("records.tsv").split(separator: "\n") where !raw.hasPrefix("#") {
            let c = raw.split(separator: "\t").map(String.init)
            if c[0] == "ios" && c[1] == "written" { rows.insert(try form(c[2])) }
        }
        let store = MemorySyntheticRunStore()
        store.available = false
        let history = SyntheticRunHistory(store: store, clock: FakeClock(), caps: SyntheticRunHistory.Caps(softRecords: 2, hardRecords: 6))
        for _ in 0..<66 { history.tap("LK1 state READY") { testContext } }
        store.available = true
        history.storeMayBeWritable()
        for _ in 0..<5 { history.tap(recvLine(1)) { testContext } }
        let kinds = ["gap", "cap"]
        for line in store.lines where kinds.contains(where: { line.contains("\"k\":\"\($0)\"") }) {
            #expect(rows.contains(try form(line)), "\(line)")
        }
        #expect(store.lines.contains { $0.contains(#""k":"gap""#) })
        #expect(store.lines.contains { $0.contains(#""level":"soft""#) } && store.lines.contains { $0.contains(#""level":"hard""#) })
    }

    // MARK: Intake and notification id

    @Test func aReceiptIsNotedBeforeItsNotificationIsAsked() {
        var order: [String] = []
        let store = MemorySyntheticRunStore()
        let history = SyntheticRunHistory(store: store, clock: FakeClock())
        SyntheticIntake.receive(line: recvLine(2001), note: { l in
            order.append("note")
            history.tap(l) { testContext }
        }, post: {
            // The record is in the store before the notification is asked for (I1).
            order.append(store.lines.count == 1 ? "post-after-record" : "post-before-record")
        })
        #expect(order == ["note", "post-after-record"])
    }

    @Test func notificationIdCarriesSeqAndSessionMs() {
        let id = SyntheticNotificationId.make(seq: 2001, gwSessionMs: 1_912_003, uptimeNs: 812_000_123_456)
        #expect(id == "sc-synthetic-2001-1912003-812000123456")
        #expect(SyntheticNotificationId.parse(id) == .current(seq: 2001, gwSessionMs: 1_912_003))
        #expect(SyntheticNotificationId.parse("sc-synthetic-2001-812000123456") == .oldForm)
        #expect(SyntheticNotificationId.parse("sc-synthetic-2001--812000123456") == .other)
        #expect(SyntheticNotificationId.parse("sc-synthetic-x-1-2") == .other)
        #expect(SyntheticNotificationId.parse("sc-sms-1-2-3") == .other)
        #expect(SyntheticNotificationId.parse("sc-synthetic-1-2-3-4") == .other)
    }

    @Test func theRecvLineIsByteEqualToTodaysFormat() {
        // The line LinkSessionModel.syntheticEvent logged before BAT-1, written out.
        #expect(SyntheticIntake.recvLine(seq: 2001, state: "READY", authenticated: true, app: "locked-protected-data",
                                         gwSessionMs: 1_912_003)
                == "LK1 SYNTH recv seq=2001 state=READY authenticated=true app=locked-protected-data gw_session_ms=1912003")
        #expect(SyntheticIntake.recvLine(seq: 3, state: "DEGRADED", authenticated: false, app: "front", gwSessionMs: 5)
                == "LK1 SYNTH recv seq=3 state=DEGRADED authenticated=false app=front gw_session_ms=5")
        let settings = SyntheticIntake.settingsLine(seq: 2001, authorization: "authorized", alert: "enabled", lockScreen: "enabled",
                                                    center: "enabled", summary: "disabled", sound: "not-supported")
        #expect(SyntheticRunLineTap.parse(settings) { testContext }?.json
                == #"{"k":"nset","seq":2001,"authorization":"authorized","alert":"enabled","lock_screen":"enabled","center":"enabled","summary":"disabled","sound":"not-supported"}"#)
    }

    @Test func freeTextIsRefusedByTheEncoder() {
        #expect(RunJson.encode([RunField("k", .word("link")), RunField("why", .word("a free text"))]) == nil)
        #expect(RunJson.encode([RunField("k", .word("link")), RunField("why", .word("quote\""))]) == nil)
        #expect(RunJson.encode([RunField("Bad", .int(1))]) == nil)
        #expect(RunJson.encode([RunField("k", .word("link")), RunField("n", .int(-1)), RunField("ok", .bool(true))])
                == #"{"k":"link","n":-1,"ok":true}"#)
    }

    // MARK: The file store

    @Test func theFileStoreAppendsReadsAndRotatesInATemporaryDirectory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sc-bat1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FileSyntheticRunStore(directory: dir)
        #expect(store.open() == RunStoreState(records: 0, bytes: 0))
        #expect(store.readAll() == Data())
        let clock = FakeClock()
        let history = SyntheticRunHistory(store: store, clock: clock)
        history.tap("LK1 state READY") { testContext }
        history.tap(recvLine(2001)) { testContext }
        let text = String(decoding: try #require(store.readAll()), as: UTF8.self)
        #expect(text.split(separator: "\n").count == 2)
        #expect(text.hasSuffix("\n"))
        // A new process continues the file's index.
        let again = SyntheticRunHistory(store: FileSyntheticRunStore(directory: dir), clock: clock)
        again.tap(recvLine(2002)) { testContext }
        #expect(String(decoding: try #require(store.readAll()), as: UTF8.self).contains(#""i":2,"k":"recv""#))
        // A line cut off by a process end is ended at the next open and counted.
        let h = try FileHandle(forWritingTo: try #require(store.url))
        _ = try h.seekToEnd()
        try h.write(contentsOf: Data(#"{"v":1,"i":3,"k":"po"#.utf8))
        try h.close()
        #expect(store.open()?.records == 4)
        #expect(store.readAll()?.last == 0x0A)
        // Rotation keeps one previous generation.
        #expect(store.rotate())
        #expect(FileManager.default.fileExists(atPath: try #require(store.previousURL).path))
        #expect(store.open() == RunStoreState(records: 0, bytes: 0))
        let next = SyntheticRunHistory(store: store, clock: clock)
        next.append(RunRecord("begin", [RunField("why", .word("button"))]))
        #expect(store.rotate())
        let previous = try String(contentsOf: try #require(store.previousURL), encoding: .utf8)
        #expect(previous.hasPrefix(#"{"v":1,"i":0,"k":"begin""#))
        #expect(previous.split(separator: "\n").count == 1)
        // Caps already written are seen at open.
        #expect(store.append(Data(#"{"v":1,"i":0,"k":"cap","m":1,"u":1,"w":1,"level":"soft"}"#.utf8 + [0x0A])))
        #expect(store.open() == RunStoreState(records: 1, bytes: 57, softCap: true, hardCap: false))
    }
}
#endif
