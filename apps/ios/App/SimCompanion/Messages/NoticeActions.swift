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
    /// unlock first (`authenticationRequired`), from `NotificationRoutes.replyRequiresUnlock`.
    static let replyOptions: UNNotificationActionOptions =
        NotificationRoutes.replyRequiresUnlock ? [.authenticationRequired] : []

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
            await NoticeActions.reply(route, requestID: request.identifier, actionID: action, text: text)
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
    /// A Reply: under a background task, ended on every path (when the reply returns, or by iOS's expiry handler first);
    /// the reply's own bounds (`ReplyPlan`) are far shorter than the time iOS gives. Nothing else keeps the app awake.
    static func reply(_ route: SmsNoticeRoute, requestID: String, actionID: String, text: String) async {
        #if DEBUG
        let task = BackgroundTask(name: "sc-sms-reply")
        defer { task.end() }
        await CompanionLinkService.shared.session.phone.reply(route, requestID: requestID, actionID: actionID, text: text)
        #endif
    }

    /// A tap: the phone center opens the conversation (it observes `SmsNoticeTap`, as `CallNoticeTap`).
    static func open(_ route: SmsNoticeRoute, draft: String) {
        NotificationCenter.default.post(name: SmsNoticeTap.name, object: nil,
                                        userInfo: [SmsNoticeTap.routeKey: route, SmsNoticeTap.draftKey: draft])
    }
}

/// One `UIApplication` background task, ended exactly once: by `end()` or by iOS's expiry handler, whichever is first.
@MainActor
final class BackgroundTask {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
