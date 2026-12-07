import Foundation
import SimCompanionPhone
import UserNotifications

/// Local notifications for received SMS and missed calls (WS-I), and for calls (D22): a call ringing without CallKit and
/// the honest-limit notices (`CallNoticeKind`). Posted only for data of the stored pairing's authenticated session. No
/// remote push. The title and text go to the system only: they are never logged (the log line carries the kind and a
/// count). NF-2: an SMS notice has its conversation's thread, its route in the user info (ids only, `SmsNoticeRoute`) and,
/// for a sender that can get a reply, the Reply category; a reply that was not sent gets a "Not sent" notice. The
/// notification delegate and the category are registered at launch by `AppDelegate` (`NoticeSetup`), not here. NF-3:
/// the app icon badge, and the removal of the notices of texts read and missed calls seen (`ReadNotices`).
@MainActor
final class LocalNotifier {
    private let center = UNUserNotificationCenter.current()
    private var asked = false
    var onLog: ((String) -> Void)?
    /// NF-3: the person allows this app's notifications (also each launch once allowed): the badge is set again.
    var onAuthorized: (() -> Void)?

    /// Asked when the user opens the phone or messages screen (never at launch).
    func requestAuthorization() {
        guard !asked else { return }
        asked = true
        center.requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] granted, _ in
            Task { @MainActor in
                self?.onLog?("NOTIFY authorization granted=\(granted)")
                if granted { self?.onAuthorized?() }
            }
        }
    }

    /// Unpair, or a new pairing committed (`PhoneCenter.clear()`; PRIVACY_DATA_MAP RC2): this app's delivered and pending
    /// notifications go from Notification Center: SMS (sender and text preview), the summary of recovered messages,
    /// missed calls (caller) and NF-2's "Not sent" notices (the draft). Everything the app posted goes, also the debug
    /// builds' synthetic test notices (`SyntheticEventNotifier`, no user data): it posts no kind that must stay. Copies iOS
    /// keeps elsewhere are not reached (Recents, backups).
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
    /// NF-2, for a received SMS: [route] (nil: no token, no route) gives the conversation's thread and the user info;
    /// [canReply] (`NumberShape.canReply`) adds the Reply category, only with the tokens to find exactly the sender again
    /// (`SmsNoticeRoute.canReply`).
    func post(_ notice: PhoneNotice, title: String, route: SmsNoticeRoute? = nil, canReply: Bool = false) {
        let content = UNMutableNotificationContent()
        content.title = title
        switch notice {
        case .message(_, _, let body):
            // As Tether: the text without its formatting markers.
            content.body = MessageText.preview(MessageText.plain(body), maxCharacters: 160)
            content.threadIdentifier = NotificationRoutes.threadIdentifier(route?.conversation)
            content.sound = .default
            if let route {
                content.userInfo = route.userInfo
                if canReply, route.canReply { content.categoryIdentifier = NotificationRoutes.smsCategory }
            }
        case .messageSummary(let count, _):
            // The session's one summary (ConversationStore): recovered messages beyond the session's notices, and
            // doubtful events beyond the cap dated before the floor; a count only, posted again under its identifier.
            content.body = String(localized: "messages.notification.more \(count)")
            content.threadIdentifier = NotificationRoutes.sharedThread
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

    /// NF-2: a Reply from a notice that was not sent (`.notSent`) or may not have been (`.unconfirmed`). Its body is the
    /// draft, the person's own text (as an SMS notice shows the received text, C14), so that a tap opens the composer
    /// with it even after iOS ended the app; its user info is the route's (ids only); the conversation's thread. Never a
    /// resend: the person sends again from the composer. [name]: the conversation's contact name or formatted number,
    /// nil when it is not known. Returns once Notification Center has the notice (or refused it): the reply's
    /// background task ends only after that, so iOS cannot stop the app with the notice still on its way.
    func postReply(_ notice: ReplyOutcome.Notice, route: SmsNoticeRoute, name: String?, draft: String) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            addReply(notice, route: route, name: name, draft: draft) { _ in c.resume() }
        }
    }

    /// The same notice as `postReply`, handed to Notification Center in this call (`center.add` before it returns: the
    /// expiry handler has no time for a task, review round 3 N2); [added] runs on the main actor once Notification
    /// Center has it (or refused it), at once when there is no notice to post. Its user info carries its class
    /// (`sc_reply`), so a tap puts a "Not sent" draft in the composer and shows a "Not confirmed" one as text only.
    func addReply(_ notice: ReplyOutcome.Notice, route: SmsNoticeRoute, name: String?, draft: String,
                  added: @escaping @MainActor @Sendable (Bool) -> Void) {
        guard notice != .none else { return added(true) }
        let replyRoute = route.reply(notice == .unconfirmed ? .unconfirmed : .notSent)
        let (title, subtitle) = Self.replyWords(replyRoute, name: name)
        let id = NotificationRoutes.notSentIdentifier(messageID: route.messageID, nonce: UInt32.random(in: 0...UInt32.max))
        add(replyRequest(identifier: id, title: title, subtitle: subtitle, route: replyRoute, draft: draft),
            kind: notice == .unconfirmed ? "sms_reply_unconfirmed" : "sms_reply_not_sent", added: added)
    }

    /// NF-2 review rounds 3 and 4: a tapped notice's draft that is only in memory goes back to Notification Center under
    /// its target's one [identifier] (`sms-reply-…`; posting it again replaces it), with the tapped notice's own [title]
    /// and [subtitle] so its class stays what the person saw; without them the words of [route]'s class (a reply route).
    func repostReply(identifier: String, title: String, subtitle: String, route: SmsNoticeRoute, name: String?,
                     draft: String) {
        let words = title.isEmpty ? Self.replyWords(route, name: name) : (title, subtitle)
        add(replyRequest(identifier: identifier, title: words.0, subtitle: words.1, route: route, draft: draft),
            kind: "sms_reply_posted_again", added: { _ in })
    }

    /// A draft notice is no longer needed (its sheet holds the text again, sent it or closed): it goes by [identifier].
    func removeReply(identifier: String) {
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    // MARK: NF-3: the app icon badge, and the notices of what was read

    /// NF-3: the app icon's number (`BadgeCounts.badge`: unread received texts plus unseen missed calls; 0 clears it).
    /// iOS shows it only if the person allowed badges, asked with the alerts (`requestAuthorization`, never at launch).
    /// [failed] runs on the main actor when iOS reports an error (`ReadState.badgeNotShown`). The log line carries the
    /// count only.
    func setBadge(_ count: Int, failed: @escaping @MainActor @Sendable () -> Void = {}) {
        center.setBadgeCount(count) { [weak self] error in
            let ok = error == nil
            Task { @MainActor in
                self?.onLog?("NOTIFY badge count=\(count) ok=\(ok)")
                if !ok { failed() }
            }
        }
    }

    /// NF-3: the notices of the received texts [ids] go: they were read (here, or on the Android phone).
    func removeTexts(_ ids: [UInt64]) {
        guard !ids.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: ReadNotices.texts(ids))
        onLog?("NOTIFY removed kind=sms_read count=\(ids.count)")
    }

    /// NF-3: exactly the notices [ids] go (`ReadNotices.missedCalls`: the missed calls seen), also one not delivered yet.
    /// [kind]: the log's word.
    func removeNotices(_ ids: [String], kind: String) {
        guard !ids.isEmpty else { return }
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
        onLog?("NOTIFY removed kind=\(kind) count=\(ids.count)")
    }

    /// NF-3: the delivered notices [select] picks (`ReadNotices`, from their identifiers and threads only) go, once
    /// Notification Center's list arrives; [select] runs on the main actor then. [kind]: the log's word.
    func removeDelivered(kind: String, _ select: @escaping @MainActor @Sendable ([DeliveredNotice]) -> [String]) {
        center.getDeliveredNotifications { [weak self] delivered in
            let notices = delivered.map {
                DeliveredNotice(identifier: $0.request.identifier, thread: $0.request.content.threadIdentifier)
            }
            Task { @MainActor in
                let ids = select(notices)
                guard !ids.isEmpty else { return }
                self?.center.removeDeliveredNotifications(withIdentifiers: ids)
                self?.onLog?("NOTIFY removed kind=\(kind) count=\(ids.count)")
            }
        }
    }

    /// The title and subtitle of a reply notice of [route]'s class (no class: "Not confirmed", the safe side).
    private static func replyWords(_ route: SmsNoticeRoute, name: String?) -> (String, String) {
        let unconfirmed = route.replyClass != .notSent
        let title: String
        switch (unconfirmed, name) {
        case (false, let name?): title = String(localized: "messages.reply.not_sent.title \(name)")
        case (false, nil): title = String(localized: "messages.reply.not_sent.title_unknown")
        case (true, let name?): title = String(localized: "messages.reply.unconfirmed.title \(name)")
        case (true, nil): title = String(localized: "messages.reply.unconfirmed.title_unknown")
        }
        let subtitle = unconfirmed ? String(localized: "messages.reply.unconfirmed.subtitle")
            : String(localized: "messages.reply.not_sent.subtitle")
        return (title, subtitle)
    }

    /// [route]: the reply notice's route (its class in the user info). No category: a draft notice offers no Reply.
    private func replyRequest(identifier: String, title: String, subtitle: String, route: SmsNoticeRoute,
                              draft: String) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = title
        content.subtitle = subtitle
        content.body = draft
        content.threadIdentifier = NotificationRoutes.threadIdentifier(route.conversation)
        content.sound = .default
        content.userInfo = route.userInfo
        return UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
    }

    private func add(_ request: UNNotificationRequest, kind: String, added: @escaping @MainActor @Sendable (Bool) -> Void) {
        center.add(request) { [weak self] error in
            let ok = error == nil
            Task { @MainActor in
                self?.onLog?("NOTIFY posted kind=\(kind) ok=\(ok)")
                added(ok)
            }
        }
    }
}

/// A tap on a call notification (`PhoneCenter` opens its call screen).
enum CallNoticeTap {
    static let name = Notification.Name("SimCompanion.callNoticeTapped")
    static let callRefKey = "call_ref"

    static func hex(_ ref: Data) -> String { ref.map { String(format: "%02x", $0) }.joined() }
}

/// NF-2: a tap on an SMS, "Not sent" or "Not confirmed" notice, as `CallNoticeTap` (`PhoneCenter` opens its
/// conversation; the app shows the session tab). In-process only: the route (ids) and, for "Not sent" / "Not
/// confirmed", the draft and the notice's title and subtitle (to post it again if its sheet never comes up).
enum SmsNoticeTap {
    static let name = Notification.Name("SimCompanion.smsNoticeTapped")
    static let routeKey = "route"
    static let draftKey = "draft"
    static let identifierKey = "identifier"
    static let titleKey = "title"
    static let subtitleKey = "subtitle"
}
