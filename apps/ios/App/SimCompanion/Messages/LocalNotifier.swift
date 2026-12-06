import Foundation
import SimCompanionPhone
import UserNotifications

/// Local notifications for received SMS and missed calls (WS-I), and for calls (D22): a call ringing without CallKit and
/// the honest-limit notices (`CallNoticeKind`). Posted only for data of the stored pairing's authenticated session. No
/// remote push. The title and text go to the system only: they are never logged (the log line carries the kind and a
/// count).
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

    /// A call notice (`CallKitPlanner`'s steps; ADR-0010). [title]: the caller's contact name or formatted number. At the
    /// normal interruption level: Time Sensitive needs its entitlement, an owner action. Its identifier carries the kind
    /// and a call_ref prefix, its user info the call_ref (a random id) for a tap: never a number or a name.
    func postCall(_ kind: CallNoticeKind, ref: Data, title: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        switch kind {
        case .incoming:
            content.body = String(localized: "calls.notification.incoming")
            content.sound = .default
        case .answeredOnAndroid:
            content.body = String(localized: "calls.notification.answered_on_android")
        case .connectedOnAndroid:
            content.body = String(localized: "calls.notification.connected_on_android")
        }
        content.threadIdentifier = "calls"
        content.interruptionLevel = .active
        content.userInfo = [CallNoticeTap.callRefKey: CallNoticeTap.hex(ref)]
        let request = UNNotificationRequest(identifier: kind.identifier(ref), content: content, trigger: nil)
        let name = kind.rawValue
        center.add(request) { [weak self] error in
            let ok = error == nil
            Task { @MainActor in self?.onLog?("NOTIFY posted kind=call_\(name) ok=\(ok)") }
        }
    }

    /// Call notices that [live] (the plan's notices, read when Notification Center's list arrives) does not hold go:
    /// those of an earlier process, since a notice outlives it, and of calls that are over (review of D22, finding 8).
    /// Only `call-` identifiers are looked at: SMS and missed-call notices stay.
    func removeStaleCalls(live: @escaping @MainActor @Sendable () -> Set<String>) {
        center.getDeliveredNotifications { [weak self] delivered in
            let ids = delivered.map { $0.request.identifier }
            Task { @MainActor in
                let held = live()
                let stale = CallNoticeKind.staleIdentifiers(ids, isLive: { held.contains($0) })
                guard !stale.isEmpty else { return }
                self?.center.removeDeliveredNotifications(withIdentifiers: stale)
                self?.onLog?("NOTIFY stale call notices removed=\(stale.count)")
            }
        }
    }

    /// The call stopped ringing or ended: its notice goes from Notification Center.
    func removeCall(_ kind: CallNoticeKind, ref: Data) {
        let id = kind.identifier(ref)
        center.removePendingNotificationRequests(withIdentifiers: [id])
        center.removeDeliveredNotifications(withIdentifiers: [id])
        onLog?("NOTIFY removed kind=call_\(kind.rawValue)")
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

/// A tap on a call notification (`PhoneCenter` opens its call screen).
enum CallNoticeTap {
    static let name = Notification.Name("SimCompanion.callNoticeTapped")
    static let callRefKey = "call_ref"

    static func hex(_ ref: Data) -> String { ref.map { String(format: "%02x", $0) }.joined() }
}

/// Shows the notifications while the app is in front too; a tap on a call notification opens the call screen.
private final class ForegroundPresenter: NSObject, UNUserNotificationCenterDelegate, Sendable {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let ref = response.notification.request.content.userInfo[CallNoticeTap.callRefKey] as? String else { return }
        await MainActor.run {
            NotificationCenter.default.post(name: CallNoticeTap.name, object: nil, userInfo: [CallNoticeTap.callRefKey: ref])
        }
    }
}
