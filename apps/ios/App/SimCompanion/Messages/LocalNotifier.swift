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

    func post(_ notice: PhoneNotice) {
        let content = UNMutableNotificationContent()
        switch notice {
        case .message(_, let address, let body):
            content.title = address.isEmpty ? String(localized: "messages.notification.unknown_sender")
                                             : PhoneFormat.display(address)
            content.body = MessageText.preview(body, maxCharacters: 160)
            content.threadIdentifier = "messages"
            content.sound = .default
        case .missedCall(_, let number):
            content.title = String(localized: "calls.notification.missed")
            content.body = number.isEmpty ? String(localized: "calls.unknown_number") : PhoneFormat.display(number)
            content.threadIdentifier = "missed-calls"
        }
        let request = UNNotificationRequest(identifier: notice.identifier, content: content, trigger: nil)
        let kind: String
        switch notice {
        case .message: kind = "sms"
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
