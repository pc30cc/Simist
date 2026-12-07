import Foundation
import SimCompanionCore
import UserNotifications

/// Debug builds only (ADR-0009 decisions 6 and 8, MESSAGES.md §10a): a local notification "Test event N" for each
/// synthetic test event the gateway sends, so the background and lock-screen runs can see whether an event reached the
/// app and whether the user would have seen it. It never looks like an SMS or a call (its own thread, a plain "test"
/// text) and carries no user data. Authorization is asked only when the user taps the button on the development screen,
/// never at launch and never accepted automatically. Logs `LK1 SYNTH notification …` lines (no identifiers).
///
/// BAT-1 (docs/lab/BAT-1-design.md 4.3): before each post it logs the notification settings as enum words (`nset` record
/// in the test history); the id is `sc-synthetic-<seq>-<gw_session_ms>-<uptime ns>` (`SyntheticNotificationId`), so the
/// dump can list which events iOS still shows as delivered, with iOS's own delivery date, without matching on a clock.
@MainActor
final class SyntheticEventNotifier {
    private let center = UNUserNotificationCenter.current()
    var onLog: ((String) -> Void)?

    // The rest is compiled into debug builds only (the Kit's BAT-1 types are `#if DEBUG`); a release build keeps the
    // empty class that LinkSessionModel holds and never posts a test notification.
    #if DEBUG
    /// From the development screen's button only.
    func requestAuthorization() {
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, _ in
            Task { @MainActor in self?.onLog?("LK1 SYNTH notification authorization granted=\(granted)") }
        }
    }

    func post(seq: UInt32, gwSessionMs: UInt64) {
        center.getNotificationSettings { [weak self] settings in
            let status = settings.authorizationStatus
            let allowed = status == .authorized || status == .provisional
            let statusName = Self.name(status)
            let line = SyntheticIntake.settingsLine(
                seq: seq, authorization: statusName, alert: Self.name(settings.alertSetting),
                lockScreen: Self.name(settings.lockScreenSetting), center: Self.name(settings.notificationCenterSetting),
                summary: Self.name(settings.scheduledDeliverySetting), sound: Self.name(settings.soundSetting))
            Task { @MainActor in
                self?.onLog?(line)
                self?.post(seq: seq, gwSessionMs: gwSessionMs, allowed: allowed, status: statusName)
            }
        }
    }

    /// For the test history's dump: the synthetic notifications iOS still lists as delivered (new-form ids, with iOS's
    /// delivery date) and how many old-form ids it lists (counted, never matched).
    func delivered(_ done: @escaping @MainActor @Sendable ([SyntheticDelivered], Int) -> Void) {
        center.getDeliveredNotifications { notifications in
            var found: [SyntheticDelivered] = []
            var oldForm = 0
            for n in notifications {
                switch SyntheticNotificationId.parse(n.request.identifier) {
                case .current(let seq, let gwSessionMs):
                    let dateMs = Int64((n.date.timeIntervalSince1970 * 1_000).rounded(.down))
                    found.append(SyntheticDelivered(seq: seq, gwSessionMs: gwSessionMs, dateMs: dateMs))
                case .oldForm: oldForm += 1
                case .other: break
                }
            }
            let sorted = found.sorted { ($0.dateMs, $0.seq) < ($1.dateMs, $1.seq) }
            Task { @MainActor in done(sorted, oldForm) }
        }
    }

    private func post(seq: UInt32, gwSessionMs: UInt64, allowed: Bool, status: String) {
        guard allowed else {
            onLog?("LK1 SYNTH notification not posted seq=\(seq): authorization=\(status)")
            return
        }
        let content = UNMutableNotificationContent()
        content.title = String(format: "Test event %u", seq)
        content.body = "Debug link test (not a message or a call)"
        content.threadIdentifier = "synthetic-test"
        let id = SyntheticNotificationId.make(seq: seq, gwSessionMs: gwSessionMs,
                                              uptimeNs: DispatchTime.now().uptimeNanoseconds)
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) { [weak self] error in
            let ok = error == nil
            Task { @MainActor in self?.onLog?("LK1 SYNTH notification posted seq=\(seq) ok=\(ok)") }
        }
    }

    /// The words of `SyntheticRunLineTap.settingWords`.
    private nonisolated static func name(_ s: UNNotificationSetting) -> String {
        switch s {
        case .notSupported: return "not-supported"
        case .disabled: return "disabled"
        case .enabled: return "enabled"
        @unknown default: return "unknown"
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
    #endif
}
