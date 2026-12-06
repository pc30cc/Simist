import Foundation
import SimCompanionPhone
import UserNotifications

/// Local notifications for received SMS and missed calls (WS-I). Posted only for `PhoneNotice`s, which the
/// `ConversationStore` builds only from data of the stored pairing's authenticated session. No remote push.
/// The title and text go to the system only: they are never logged (the log line carries the kind and a count).
@MainActor
final class LocalNotifier {
    private let center = UNUserNotificationCenter.current()
    private let presenter = ForegroundPresenter()
    private var asked = false
    var onLog: ((String) -> Void)?

    init() {
        center.delegate = presenter
    }

    /// Asked when the user opens the phone or messages screen (never at launch).
    func requestAuthorization() {
        guard !asked else { return }
        asked = true
        center.requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] granted, _ in
            Task { @MainActor in self?.onLog?("NOTIFY authorization granted=\(granted)") }
        }
    }

    /// Unpair, or a new pairing committed (`PhoneCenter.clear()`; PRIVACY_DATA_MAP RC2): this app's delivered and pending
    /// notifications go from Notification Center: SMS (sender and text preview), the summary of recovered messages and
    /// missed calls (caller). Everything the app posted goes, also the debug builds' synthetic test notices
    /// (`SyntheticEventNotifier`, no user data): it posts no kind that must stay. Copies iOS keeps elsewhere are not
    /// reached (Recents, backups).
    func removeAll() {
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
        onLog?("NOTIFY removed all")
    }

    /// [title]: the contact's name or the formatted number (resolved by the caller from the Android phone's contacts).
    func post(_ notice: PhoneNotice, title: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        switch notice {
        case .message(_, _, let body):
            // As Tether: the text without its formatting markers.
            content.body = MessageText.preview(MessageText.plain(body), maxCharacters: 160)
            content.threadIdentifier = "messages"
            content.sound = .default
        case .messageSummary(let count, _):
            // The session's one summary (ConversationStore): recovered messages beyond the session's notices, and
            // doubtful events beyond the cap dated before the floor; a count only, posted again under its identifier.
            content.body = String(localized: "messages.notification.more \(count)")
            content.threadIdentifier = "messages"
            content.sound = .default
        case .missedCall:
            content.body = String(localized: "calls.notification.missed")
            content.threadIdentifier = "missed-calls"
        }
        let request = UNNotificationRequest(identifier: notice.identifier, content: content, trigger: nil)
        let kind: String
        switch notice {
        case .message: kind = "sms"
        case .messageSummary: kind = "sms_summary"
        case .missedCall: kind = "missed_call"
        }
        center.add(request) { [weak self] error in
            let ok = error == nil
            Task { @MainActor in self?.onLog?("NOTIFY posted kind=\(kind) ok=\(ok)") }
        }
    }
}

/// Shows the notifications while the app is in front too.
private final class ForegroundPresenter: NSObject, UNUserNotificationCenterDelegate, Sendable {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
