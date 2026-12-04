import os
import SimCompanionCore

/// Writes the diagnostics rows to the device log with a stable `DIAG1` prefix, so DIAG-001 can be
/// recorded from the Mac, which can neither launch the app nor capture its screen on this iPhone
/// (RISKS R19). The rows are the ones the Diagnostics screen shows, from the same evaluator and
/// the same freshly read facts. Values are OS/Bluetooth states and capability keys only: no
/// personal data.
enum DiagnosticsLog {
    private static let log = Logger(subsystem: "com.example.simcompanion.companion", category: "diagnostics")

    static func write(_ facts: IOSPlatformFacts, trigger: String) {
        let assessments = IOSCapabilityEvaluator.evaluate(facts)
        log.notice("DIAG1 facts ios=\(facts.osMajor, privacy: .public).\(facts.osMinor, privacy: .public) bt_auth=\(facts.bluetoothAuthorization.rawValue, privacy: .public) bt_power=\(facts.bluetoothPowerState.rawValue, privacy: .public) simulator=\(facts.isSimulator, privacy: .public) trigger=\(trigger, privacy: .public)")
        for a in assessments {
            log.notice("DIAG1 row \(a.id.wireName, privacy: .public) \(a.state.rawValue, privacy: .public) findings=\(a.findings.joined(separator: ","), privacy: .public)")
        }
        log.notice("DIAG1 rows=\(assessments.count, privacy: .public)")
    }
}
