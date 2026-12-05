import Foundation
import Observation
import os
import SimCompanionProtocol
import UIKit

/// Companion side of the LT1 BLE link test (packages/protocol/LINK.md section 8).
///
/// DIAGNOSTICS ONLY, debug builds only. Connects to the gateway over an UNAUTHENTICATED GATT link
/// (no ADR-0005 handshake), runs `LinkProbePlan.standard` with synthetic bytes, and reports per-step
/// round-trip time and throughput. Results are logged with a stable `LT1` prefix (public, no
/// personal data) so the Mac can collect them from the device log.
///
/// Soak mode (`start(cycles:)` with more than one cycle) repeats the run on a FRESH connection each
/// time: after each result the link is closed, and the next cycle scans again after `cycleGap`. Each
/// cycle therefore exercises the gateway's disconnect handling, re-advertising and a new session,
/// and logs how long scanning took (B04, RISKS R20). The screen stays on while a soak runs.
@MainActor
@Observable
final class LinkTestModel {
    struct StepRow: Identifiable {
        let id: Int
        let channel: String
        let sizes: String
        let outcome: String
        let millis: Double
        let kibPerSecond: Double
        let passed: Bool
    }

    private(set) var phase = BLECentralTransport.Phase.idle.rawValue
    private(set) var detail: String?
    private(set) var unitBytes = 0
    private(set) var discoveryInfo: String?
    private(set) var steps: [StepRow] = []
    private(set) var summary: String?
    private(set) var log: [String] = []
    private(set) var running = false
    private(set) var cycle = 0
    private(set) var cycleLimit = 1
    private(set) var cyclesPassed = 0
    private(set) var cyclesFailed = 0

    static let soakCycles = 40
    static let cycleGap: Duration = .seconds(20)
    /// A cycle that has not finished in this time is ended and counted as failed (scan included).
    static let cycleTimeoutSeconds: Double = 180

    @ObservationIgnored private var transport: BLECentralTransport?
    @ObservationIgnored private var link: RecordLink?
    @ObservationIgnored private var probe: LinkProbe?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var probeStartedAt: UInt64 = 0
    @ObservationIgnored private var scanStartedAt: UInt64?
    @ObservationIgnored private var cycleDone = false
    @ObservationIgnored private var nextCycle: Task<Void, Never>?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private let logger = Logger(subsystem: "com.example.simcompanion.companion", category: "linktest")

    /// One run (`cycles == 1`, the link stays open afterwards) or a soak of `cycles` runs.
    func start(cycles: Int = 1) {
        stop()
        cycleLimit = max(1, cycles)
        cycle = 0
        cyclesPassed = 0
        cyclesFailed = 0
        running = true
        UIApplication.shared.isIdleTimerDisabled = true   // keep the app in the foreground during the test
        if cycleLimit > 1 {
            note("LT1 SOAK begins: \(cycleLimit) cycles, \(Self.cycleGap.components.seconds) s between cycles")
        }
        beginCycle()
    }

    func stop() {
        nextCycle?.cancel()
        nextCycle = nil
        watchdog?.cancel()
        watchdog = nil
        teardown()
        if running { note("LT1 stopped") }
        running = false
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func beginCycle() {
        cycle += 1
        cycleDone = false
        steps = []
        summary = nil
        unitBytes = 0
        discoveryInfo = nil
        scanStartedAt = nil
        if cycleLimit > 1 { note("LT1 cycle \(cycle)/\(cycleLimit)") }
        note("LT1 start: unauthenticated GATT link test, synthetic data")
        let t = BLECentralTransport(central: CompanionLinkService.shared.central)
        // Callbacks from a transport that was already replaced (closed) are ignored.
        t.onPhase = { [weak self, weak t] phase, detail in
            guard let self, let t, self.transport === t else { return }
            self.transportPhase(phase, detail)
        }
        t.onDiscoveryInfo = { [weak self, weak t] bytes in
            guard let self, let t, self.transport === t else { return }
            let text = String(decoding: bytes.prefix(256), as: UTF8.self)
            self.discoveryInfo = text
            self.note("LT1 discovery-info \(text)")
        }
        transport = t
        armWatchdog()
        t.start()
    }

    /// Detach the current connection now; close it on the next main-queue turn, outside the
    /// CoreBluetooth callback that may have led here.
    private func teardown() {
        timer?.cancel()
        timer = nil
        probe = nil
        link = nil
        guard let old = transport else { return }
        transport = nil
        DispatchQueue.main.async { old.close() }
    }

    private func armWatchdog() {
        watchdog?.cancel()
        let current = cycle
        watchdog = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.cycleTimeoutSeconds))
            guard !Task.isCancelled, let self, self.cycle == current, !self.cycleDone else { return }
            self.endCycle(passed: false, reason: "cycle timeout in phase \(self.phase)")
        }
    }

    private func endCycle(passed: Bool, reason: String?) {
        guard !cycleDone else { return }
        cycleDone = true
        watchdog?.cancel()
        if passed { cyclesPassed += 1 } else { cyclesFailed += 1 }
        if let reason { note("LT1 cycle \(cycle) failed: \(reason)") }
        if cycle < cycleLimit {
            // Close now: the gateway sees the disconnect and advertises again during the gap.
            teardown()
            note("LT1 next cycle in \(Self.cycleGap.components.seconds) s")
            nextCycle = Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.cycleGap)
                guard !Task.isCancelled, let self, self.running else { return }
                self.beginCycle()
            }
            return
        }
        if cycleLimit > 1 {
            note("LT1 SOAK RESULT cycles=\(cycleLimit) passed=\(cyclesPassed) failed=\(cyclesFailed)")
            teardown()
        }
        // A single run leaves the link open: the gateway's counters stay visible until Stop.
        running = false
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func transportPhase(_ p: BLECentralTransport.Phase, _ detail: String?) {
        phase = p.rawValue
        self.detail = detail
        var line = "LT1 phase \(p.rawValue)\(detail.map { " (\($0))" } ?? "")"
        let now = DispatchTime.now().uptimeNanoseconds
        if p == .scanning { scanStartedAt = now }
        if p == .connecting, let started = scanStartedAt {
            line += String(format: " after %.0f ms scanning", Double(now - started) / 1e6)
        }
        note(line)
        switch p {
        case .ready:
            unitBytes = transport?.maxUnitBytes ?? 0
            beginProbe()
        case .disconnected, .failed:
            if let probe, probe.isRunning {
                probe.transportFailed(detail ?? p.rawValue)   // ends the cycle through finished(_:)
            } else if !cycleDone {
                endCycle(passed: false, reason: "link \(p.rawValue) before the probe finished")
            }
        case .unauthorized, .unsupported:
            endCycle(passed: false, reason: p.rawValue)
            stop()   // cannot continue without Bluetooth
        default:
            break
        }
    }

    private func beginProbe() {
        guard let t = transport, probe == nil else { return }
        let link = RecordLink(transport: t)
        let probe = LinkProbe(link: link, clock: { DispatchTime.now().uptimeNanoseconds })
        probe.onStepStarted = { [weak self] index in self?.armTimer(step: index) }
        probe.onStepFinished = { [weak self] result in self?.stepFinished(result) }
        probe.onFinished = { [weak self] results in self?.finished(results) }
        self.link = link
        self.probe = probe
        probeStartedAt = DispatchTime.now().uptimeNanoseconds
        note("LT1 probe begins: \(probe.steps.count) steps, unit \(t.maxUnitBytes) bytes")
        probe.start()
    }

    /// Generous per-step limit: 10 s plus 1 s per KB sent (a round trip at >= ~2 KB/s passes).
    private func armTimer(step: Int) {
        timer?.cancel()
        let bytes = probe?.steps[step].sizes.reduce(0, +) ?? 0
        let seconds = 10.0 + Double(bytes) / 1_000.0
        timer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.probe?.timeout(step: step)
        }
    }

    private func stepFinished(_ r: LinkProbeResult) {
        timer?.cancel()
        let ms = Double(r.elapsedNanos) / 1e6
        let kib = ms > 0 ? Double(2 * r.bytes) / 1024.0 / (ms / 1000.0) : 0
        let sizes = r.sizes.count == 1 ? "\(r.sizes[0])" : "\(r.sizes.count)×\(r.sizes[0])"
        let outcome = String(describing: r.outcome)
        steps.append(StepRow(id: r.index, channel: "\(r.channel)", sizes: sizes, outcome: outcome,
                             millis: ms, kibPerSecond: kib, passed: r.passed))
        note(String(format: "LT1 step %d %@ %@ B %@ %.1f ms %.2f KiB/s", r.index, "\(r.channel)", sizes, outcome, ms, kib))
    }

    private func finished(_ results: [LinkProbeResult]) {
        timer?.cancel()
        let passed = results.filter(\.passed).count
        let total = probe?.steps.count ?? results.count
        let bytes = results.filter(\.passed).map(\.bytes).reduce(0, +)
        let seconds = Double(DispatchTime.now().uptimeNanoseconds - probeStartedAt) / 1e9
        let verdict = passed == total ? "PASS" : "FAIL"
        summary = "\(verdict): \(passed)/\(total) steps, \(bytes) bytes each way, unit \(unitBytes) bytes, \(String(format: "%.1f", seconds)) s"
        note("LT1 RESULT \(verdict) steps=\(passed)/\(total) bytes_each_way=\(bytes) unit=\(unitBytes) seconds=\(String(format: "%.2f", seconds)) cycle=\(cycle)/\(cycleLimit)")
        endCycle(passed: passed == total, reason: nil)
    }

    private func note(_ line: String) {
        logger.notice("\(line, privacy: .public)")
        log.append(line)
        if log.count > 80 { log.removeFirst(log.count - 80) }
    }
}
