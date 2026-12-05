import Foundation
import UserNotifications

/// Debug builds only (ADR-0009 decisions 6 and 8, MESSAGES.md §10a): a local notification "Test event N" for each
/// synthetic test event the gateway sends, so the background and lock-screen runs can see whether an event reached the
/// app and whether the user would have seen it. It never looks like an SMS or a call (its own thread, a plain "test"
/// text) and carries no user data. Authorization is asked only when the user taps the button on the development screen,
/// never at launch and never accepted automatically. Logs `LK1 SYNTH notification …` lines (no identifiers).
@MainActor
final class SyntheticEventNotifier {
    private let center = UNUserNotificationCenter.current()
    var onLog: ((String) -> Void)?

    /// From the development screen's button only.
    func requestAuthorization() {
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, _ in
            Task { @MainActor in self?.onLog?("LK1 SYNTH notification authorization granted=\(granted)") }
        }
    }

    func post(seq: UInt32) {
        center.getNotificationSettings { [weak self] settings in
            let status = settings.authorizationStatus
            let allowed = status == .authorized || status == .provisional
            let statusName = Self.name(status)
            Task { @MainActor in self?.post(seq: seq, allowed: allowed, status: statusName) }
        }
    }

    private func post(seq: UInt32, allowed: Bool, status: String) {
        guard allowed else {
            onLog?("LK1 SYNTH notification not posted seq=\(seq): authorization=\(status)")
            return
        }
        let content = UNMutableNotificationContent()
        content.title = String(format: "Test event %u", seq)
        content.body = "Debug link test (not a message or a call)"
        content.threadIdentifier = "synthetic-test"
        let id = "sc-synthetic-\(seq)-\(DispatchTime.now().uptimeNanoseconds)"
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) { [weak self] error in
            let ok = error == nil
            Task { @MainActor in self?.onLog?("LK1 SYNTH notification posted seq=\(seq) ok=\(ok)") }
        }
    }

    private nonisolated static func name(_ s: UNAuthorizationStatus) -> String {
        switch s {
        case .notDetermined: return "not-determined"
        case .denied: return "denied"
        case .authorized: return "authorized"
        case .provisional: return "provisional"
        case .ephemeral: return "ephemeral"
        @unknown default: return "unknown"
        }
    }
}
