import Foundation
import SimCompanionPhone
import UIKit
import UserNotifications

/// NF-2 (docs/product/NATIVE-FEEL.md): the notification delegate and the SMS category, registered once by `AppDelegate`
/// before the app finishes launching (`UNUserNotificationCenterDelegate` requires it), so a tap or a Reply that
/// relaunched the app reaches the delegate whatever starts the session later. Debug builds only, like every notice this
/// app posts: a release build starts no link service and registers nothing. The decisions are in SimCompanionPhone
/// (`NotificationRoutes`, host-tested); this file only applies them.
@MainActor
enum NoticeSetup {
    static func register() {
        let center = UNUserNotificationCenter.current()
        center.delegate = NoticeDelegate.shared
        // Owner decision D27: the stored setting. Before the first unlock nothing can be read, so it reads off (an unlock
        // is asked for, the safe side); `PhoneCenter` sets the category again once the setting can be read.
        registerCategories(lockScreenReply: IntegrationSettings(store: UserDefaults.standard).lockScreenReply)
    }

    /// The SMS category and its Reply action. NATIVE-FEEL §9 Q1, owner decision D27: while "Reply from the Lock Screen
    /// without unlocking" is off (the default), iOS asks for an unlock before a reply runs (`authenticationRequired`);
    /// the mapping is in SimCompanionPhone and tested there. Set again at each change of the setting (`PhoneCenter`):
    /// `setNotificationCategories` replaces this app's categories (this is the only one).
    static func registerCategories(lockScreenReply: Bool) {
        // One Reply action; no "Mark as read" (NF-3's read state follows opening the thread; an owner question, WS-NF3).
        let reply = UNTextInputNotificationAction(identifier: NotificationRoutes.replyAction,
                                                  title: String(localized: "messages.notification.reply"),
                                                  options: NotificationRoutes.replyNotificationOptions(
                                                      lockScreenReply: lockScreenReply),
                                                  textInputButtonTitle: String(localized: "messages.send"),
                                                  textInputPlaceholder: String(localized: "messages.compose.placeholder"))
        let sms = UNNotificationCategory(identifier: NotificationRoutes.smsCategory, actions: [reply],
                                         intentIdentifiers: [], options: [])
        UNUserNotificationCenter.current().setNotificationCategories([sms])
    }
}

/// Shows the notifications while the app is in front too; a tap on a call notice opens its call screen
/// (`CallNoticeTap`); a tap on an SMS or "Not sent" notice opens its conversation (`SmsNoticeTap`); a Reply goes to
/// `NoticeActions.reply`. Held for the process (the center's delegate is weak).
final class NoticeDelegate: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let shared = NoticeDelegate()

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let request = response.notification.request
        let info = request.content.userInfo
        if let ref = info[CallNoticeTap.callRefKey] as? String {
            await MainActor.run {
                NotificationCenter.default.post(name: CallNoticeTap.name, object: nil, userInfo: [CallNoticeTap.callRefKey: ref])
            }
            return
        }
        guard let route = SmsNoticeRoute.parse(identifier: request.identifier, userInfo: info) else { return }
        let action = response.actionIdentifier
        if action == NotificationRoutes.replyAction {
            let text = (response as? UNTextInputNotificationResponse)?.userText ?? ""
            // The delivery date tells a repeated delivery of this response from a later notice that reused the id.
            let delivered = response.notification.date
            await NoticeActions.reply(route, requestID: request.identifier, actionID: action, delivered: delivered,
                                      text: text)
        } else if action == UNNotificationDefaultActionIdentifier {
            // A "Not sent" / "Not confirmed" notice's body is the draft (`LocalNotifier.addReply`); its title and subtitle
            // go along, to post it again unchanged if its sheet never comes up.
            let reply = route.kind == .notSent
            let content = request.content
            await NoticeActions.open(route, identifier: request.identifier, draft: reply ? content.body : "",
                                     title: reply ? content.title : "", subtitle: reply ? content.subtitle : "")
        }
    }
}

/// NF-2's thin glue between the delegate and the session's `PhoneCenter` (debug builds; `CompanionLinkService`).
@MainActor
enum NoticeActions {
    /// A Reply: under a background task, ended once the reply has returned, which is after its notice (if any) is in
    /// Notification Center. The reply's own bounds (`ReplyPlan`) are shorter than the time iOS gives; if iOS ends that
    /// time first, its expiry handler ends every reply at once and hands their notices over in the same call
    /// (`PhoneCenter.expireReplies`: nothing is sent after it), and the task ends when Notification Center has them or
    /// at the end of a short grace (`BackgroundTask`). Nothing else keeps the app awake.
    static func reply(_ route: SmsNoticeRoute, requestID: String, actionID: String, delivered: Date,
                      text: String) async {
        #if DEBUG
        let phone = CompanionLinkService.shared.session.phone
        let task = BackgroundTask(name: "sc-sms-reply") { handedOver in phone.expireReplies(handedOver: handedOver) }
        defer { task.end() }
        await phone.reply(route, requestID: requestID, actionID: actionID, delivered: delivered, text: text)
        #endif
    }

    /// A tap: the phone center opens the conversation (it observes `SmsNoticeTap`, as `CallNoticeTap`).
    static func open(_ route: SmsNoticeRoute, identifier: String, draft: String, title: String, subtitle: String) {
        NotificationCenter.default.post(name: SmsNoticeTap.name, object: nil,
                                        userInfo: [SmsNoticeTap.routeKey: route, SmsNoticeTap.identifierKey: identifier,
                                                   SmsNoticeTap.draftKey: draft, SmsNoticeTap.titleKey: title,
                                                   SmsNoticeTap.subtitleKey: subtitle])
    }
}

/// One `UIApplication` background task, ended exactly once. Normally `end()` ends it when the reply returns. When iOS
/// is about to end the time, its expiry handler (main actor) runs [onExpiry] at once: the replies end and their notices
/// are handed to Notification Center in that call (`PhoneCenter.expireReplies`). The task then ends when Notification
/// Center has them ([onExpiry]'s `handedOver`), or at the end of a grace of at most `expiryGraceMax` and never past
/// the time iOS still gives minus `expiryMargin`, whichever comes first; `end()` no longer ends it then.
@MainActor
final class BackgroundTask {
    /// iOS calls the expiry handler shortly before the time runs out; how shortly is not documented [I].
    static let expiryGraceMax: TimeInterval = 1.0
    static let expiryMargin: TimeInterval = 0.5
    private var id = UIBackgroundTaskIdentifier.invalid
    private var expired = false

    init(name: String,
         onExpiry: @escaping @MainActor @Sendable (_ handedOver: @escaping @MainActor @Sendable () -> Void) -> Void) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.expire(onExpiry) }
        }
    }

    private func expire(_ onExpiry: @MainActor @Sendable (_ handedOver: @escaping @MainActor @Sendable () -> Void) -> Void) {
        guard id != .invalid, !expired else { return }
        expired = true
        let grace = min(Self.expiryGraceMax,
                        max(0, UIApplication.shared.backgroundTimeRemaining - Self.expiryMargin))
        // Held strongly until the task ends: the reply may return (and drop its reference) before the notices are in.
        onExpiry { self.finish() }
        guard id != .invalid else { return } // nothing to hand over: ended already
        DispatchQueue.main.asyncAfter(deadline: .now() + grace) { MainActor.assumeIsolated { self.finish() } }
    }

    /// The reply returned. After the expiry the hand-over or the grace ends the task instead.
    func end() {
        guard !expired else { return }
        finish()
    }

    private func finish() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
