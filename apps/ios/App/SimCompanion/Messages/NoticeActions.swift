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
    /// NATIVE-FEEL §9 Q1 (open owner question): may a locked iPhone send a reply? Until the owner answers, iOS asks for an
    /// unlock first (`authenticationRequired`), from `NotificationRoutes.replyRequiresUnlock` (the mapping is in
    /// SimCompanionPhone and tested there).
    static let replyOptions: UNNotificationActionOptions = NotificationRoutes.replyNotificationOptions

    static func register() {
        let center = UNUserNotificationCenter.current()
        center.delegate = NoticeDelegate.shared
        // One Reply action; no "Mark as read" (the iPhone has no read state yet: NF-3).
        let reply = UNTextInputNotificationAction(identifier: NotificationRoutes.replyAction,
                                                  title: String(localized: "messages.notification.reply"),
                                                  options: replyOptions,
                                                  textInputButtonTitle: String(localized: "messages.send"),
                                                  textInputPlaceholder: String(localized: "messages.compose.placeholder"))
        let sms = UNNotificationCategory(identifier: NotificationRoutes.smsCategory, actions: [reply],
                                         intentIdentifiers: [], options: [])
        center.setNotificationCategories([sms])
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
            // A "Not sent" notice's body is the draft (`LocalNotifier.postReply`).
            let draft = route.kind == .notSent ? request.content.body : ""
            await NoticeActions.open(route, draft: draft)
        }
    }
}

/// NF-2's thin glue between the delegate and the session's `PhoneCenter` (debug builds; `CompanionLinkService`).
@MainActor
enum NoticeActions {
    /// A Reply: under a background task, ended on every path once the reply has returned, which is after its notice (if
    /// any) is in Notification Center. The reply's own bounds (`ReplyPlan`) are shorter than the time iOS gives; if iOS
    /// ends that time first, its expiry handler ends every reply at once (`PhoneCenter.expireReplies`: nothing is sent
    /// after it, and the "Not sent" / "Not confirmed" notice is handed over) before the task ends. Nothing else keeps
    /// the app awake.
    static func reply(_ route: SmsNoticeRoute, requestID: String, actionID: String, delivered: Date,
                      text: String) async {
        #if DEBUG
        let phone = CompanionLinkService.shared.session.phone
        let task = BackgroundTask(name: "sc-sms-reply") { phone.expireReplies() }
        defer { task.end() }
        await phone.reply(route, requestID: requestID, actionID: actionID, delivered: delivered, text: text)
        #endif
    }

    /// A tap: the phone center opens the conversation (it observes `SmsNoticeTap`, as `CallNoticeTap`).
    static func open(_ route: SmsNoticeRoute, draft: String) {
        NotificationCenter.default.post(name: SmsNoticeTap.name, object: nil,
                                        userInfo: [SmsNoticeTap.routeKey: route, SmsNoticeTap.draftKey: draft])
    }
}

/// One `UIApplication` background task, ended exactly once by `end()`. When iOS is about to end the time, its expiry
/// handler runs [onExpiry] first (the replies end and their notices are handed to Notification Center); the reply then
/// ends the task once its notice is posted, and at the latest `expiryGraceMs` later, so iOS never has to stop the app.
@MainActor
final class BackgroundTask {
    /// After the expiry, how long the notices may take before the task ends anyway (iOS calls the handler shortly
    /// before the time runs out; how shortly is not documented [I]).
    static let expiryGraceMs = 1_000
    private var id = UIBackgroundTaskIdentifier.invalid

    init(name: String, onExpiry: @escaping @MainActor @Sendable () -> Void) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated {
                onExpiry()
                self?.endAfterGrace()
            }
        }
    }

    private func endAfterGrace() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Self.expiryGraceMs))
            self?.end()
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
