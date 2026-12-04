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

    @ObservationIgnored private var transport: BLECentralTransport?
    @ObservationIgnored private var link: RecordLink?
    @ObservationIgnored private var probe: LinkProbe?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var probeStartedAt: UInt64 = 0
    @ObservationIgnored private let logger = Logger(subsystem: "com.example.simcompanion.companion", category: "linktest")

    func start() {
        stop()
        steps = []
        summary = nil
        running = true
        UIApplication.shared.isIdleTimerDisabled = true   // keep the app in the foreground during the test
        note("LT1 start: unauthenticated GATT link test, synthetic data")
        let t = BLECentralTransport()
        t.onPhase = { [weak self] phase, detail in self?.transportPhase(phase, detail) }
        t.onDiscoveryInfo = { [weak self] bytes in
            let text = String(decoding: bytes.prefix(256), as: UTF8.self)
            self?.discoveryInfo = text
            self?.note("LT1 discovery-info \(text)")
        }
        transport = t
        t.start()
    }

    func stop() {
        timer?.cancel()
        timer = nil
        probe = nil
        link = nil
        transport?.close()
        transport = nil
        if running { note("LT1 stopped") }
        running = false
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func transportPhase(_ p: BLECentralTransport.Phase, _ detail: String?) {
        phase = p.rawValue
        self.detail = detail
        note("LT1 phase \(p.rawValue)\(detail.map { " (\($0))" } ?? "")")
        switch p {
        case .ready:
            unitBytes = transport?.maxUnitBytes ?? 0
            beginProbe()
        case .disconnected, .failed:
            probe?.transportFailed(detail ?? p.rawValue)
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
        note("LT1 RESULT \(verdict) steps=\(passed)/\(total) bytes_each_way=\(bytes) unit=\(unitBytes) seconds=\(String(format: "%.2f", seconds))")
        running = false
        UIApplication.shared.isIdleTimerDisabled = false
        // Leave the link open: the gateway's counters stay visible until the user stops the test.
    }

    private func note(_ line: String) {
        logger.notice("\(line, privacy: .public)")
        log.append(line)
        if log.count > 80 { log.removeFirst(log.count - 80) }
    }
}
