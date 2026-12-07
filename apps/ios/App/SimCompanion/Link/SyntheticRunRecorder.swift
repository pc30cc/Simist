#if DEBUG
import Darwin
import Foundation
import Observation
import os
import SimCompanionCore
import UIKit

/// The iPhone's clocks for a history record (BAT-1 design 4.1, 6.1): `m` CLOCK_MONOTONIC (counts sleep on Darwin, as the
/// pairing window in CentralLinkPort), `u` DispatchTime uptime (does not count sleep), `w` wall.
private struct DarwinRunClock: SyntheticRunClock {
    func monotonicMs() -> Int64 { Int64(clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000) }
    func uptimeMs() -> Int64 { Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000) }
    func wallMs() -> Int64 { Int64((Date().timeIntervalSince1970 * 1_000).rounded(.down)) }
}

/// Debug builds only (BAT-1 design 4.3): the iPhone's test history for the battery run. It observes; it sends nothing,
/// starts or stops nothing and changes no timer, rule, key or protection class.
/// - `LinkSessionModel.note()` passes every line to [tap]; `SyntheticRunLineTap` keeps the whitelisted ones as typed
///   records (no free text, no identifiers) in `Application Support/sc-synth-history-v1.jsonl`
///   (`completeUntilFirstUserAuthentication`, excluded from backups).
/// - its own `protectedData…` observers add `pd{available}` and write what waited for the first unlock.
/// - the development screen's buttons: [newHistory] ("New test history (debug)") and [dump] ("Dump test history to log
///   (debug)": the numbered `LK1 HIST …` lines through the live log relay, at 50 lines/s).
@MainActor
@Observable
final class SyntheticRunRecorder {
    static let shared = SyntheticRunRecorder()

    /// "Test history: N records (M waiting for unlock, F write failures)", for the development screen.
    private(set) var status = ""
    private(set) var dumping = false

    @ObservationIgnored private let history: SyntheticRunHistory
    @ObservationIgnored private let logger = Logger(subsystem: "com.example.simcompanion.companion", category: "linksession")

    private init() {
        history = SyntheticRunHistory(store: FileSyntheticRunStore.applicationSupport(), clock: DarwinRunClock())
        UIDevice.current.isBatteryMonitoringEnabled = true
        history.onWriteFailure = { [weak self] n in self?.log("LK1 HIST write failed count=\(n)") }
        _ = NotificationCenter.default.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification,
                                                   object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.protectedData(available: true) }
        }
        _ = NotificationCenter.default.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification,
                                                   object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.protectedData(available: false) }
        }
        updateStatus()
    }

    /// From `LinkSessionModel.note()`: the line was just logged.
    func tap(_ line: String) {
        if history.tap(line, context: { Self.context() }) { updateStatus() }
    }

    /// "New test history (debug)": rotates the file (one previous generation kept); the new one starts with
    /// `begin{why:"button", state, auth, ready_n, place, pd, lpm, dbg}`.
    func newHistory(state: String, authenticated: Bool, readySessions: Int) {
        let c = Self.context()
        let place = UIApplication.shared.applicationState == .active ? "front" : "background"
        let begin = RunRecord("begin", [
            RunField("why", .word("button")), RunField("state", .word(state)), RunField("auth", .bool(authenticated)),
            RunField("ready_n", .int(Int64(readySessions))), RunField("place", .word(place)), RunField("pd", .bool(c.pd)),
            RunField("lpm", .bool(c.lpm)), RunField("dbg", .bool(c.dbg)),
        ])
        let previous = history.newHistory(begin: begin)
        log("LK1 HIST new prev=\(previous)")
        updateStatus()
    }

    /// "Dump test history to log (debug)": `LK1 HIST begin …`, one numbered line per record, the delivered synthetic
    /// notifications, `LK1 HIST end n=… digest=…`. Written with this Logger directly (Notice, public), never through
    /// `note()`, at 50 lines/s so the relay keeps up; one dump at a time.
    func dump(delivered: [SyntheticDelivered], oldForm: Int) {
        guard !dumping else { return }
        dumping = true
        let lines = history.dumpLines(delivered: delivered, oldForm: oldForm)
        Task { @MainActor in
            for line in lines {
                self.log(line)
                try? await Task.sleep(for: .milliseconds(20))
            }
            self.dumping = false
        }
    }

    private func protectedData(available: Bool) {
        // What waited for the first unlock is written first, then its gap, then this record.
        if available { history.storeMayBeWritable() }
        history.append(RunRecord("pd", [RunField("available", .bool(available))]))
        updateStatus()
    }

    private func updateStatus() {
        status = "Test history: \(history.records) records (\(history.waiting) waiting for unlock, \(history.writeFailures) write failures)"
    }

    private func log(_ line: String) {
        logger.notice("\(line, privacy: .public)")
    }

    /// The context of a `proc` or `recv` record, read when its line is tapped (BAT-1 design 4.3, checks C9 and C10).
    private static func context() -> SyntheticRunContext {
        let app = UIApplication.shared
        let device = UIDevice.current
        let level = device.batteryLevel
        let front = app.applicationState == .active
        let left = app.backgroundTimeRemaining // DBL_MAX while not limited
        return SyntheticRunContext(
            pd: app.isProtectedDataAvailable,
            lpm: ProcessInfo.processInfo.isLowPowerModeEnabled,
            thermal: name(ProcessInfo.processInfo.thermalState),
            bat: name(device.batteryState),
            pct: level < 0 ? -1 : Int64((level * 100).rounded()),
            bgLeftS: front || !left.isFinite || left > 86_400 ? -1 : Int64(left),
            dbg: debuggerAttached())
    }

    /// `P_TRACED` from `sysctl(KERN_PROC_PID)` for this process (Apple Technical Q&A QA1361): a debugger is attached.
    private static func debuggerAttached() -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        let r = sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0)
        return r == 0 && (info.kp_proc.p_flag & P_TRACED) != 0
    }

    private static func name(_ s: ProcessInfo.ThermalState) -> String {
        switch s {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    private static func name(_ s: UIDevice.BatteryState) -> String {
        switch s {
        case .unplugged: return "unplugged"
        case .charging: return "charging"
        case .full: return "full"
        case .unknown: return "unknown"
        @unknown default: return "unknown"
        }
    }
}
#endif
