import Foundation
import Intents
import SimCompanionPhone
import UIKit

/// A call started from the iPhone's Phone app (a Recents entry or a contact card) for this app's calls: an
/// `NSUserActivity` with an `INStartCallIntent` (D22 switch 2; ADR-0010 A2, A3; listed in `NSUserActivityTypes`,
/// project.yml). `StartCallIntent` (SimCompanionPhone, host-tested) decides: only while switches 1 and 2 are on the app
/// asks which Android SIM to use and then sends `call_dial` and shows its own call screen (no CXStartCallAction without
/// a media route); an emergency number goes to this iPhone's own Phone app (`tel:`, which iOS confirms), never to the
/// Android phone. Debug builds only, like the phone center. Log lines carry the outcome's kind, never the number.
@MainActor
enum CallIntentRoute {
    static let activityType = StartCallIntent.activityType

    static func continueActivity(_ activity: NSUserActivity) {
        #if DEBUG
        let phone = CompanionLinkService.shared.session.phone
        let intent = activity.interaction?.intent as? INStartCallIntent
        let handle = intent?.contacts?.first?.personHandle?.value
        let request = StartCallIntent.parse(activityType: activity.activityType, handle: handle,
                                            enabled: phone.callsFromPhoneApp, isEmergency: isEmergency)
        switch request {
        case .dial(let number):
            phone.callFromPhoneApp(number)
        case .emergency(let url):
            phone.onLog?("PHONE call from the Phone app: emergency number handed to the iPhone's Phone app")
            if let u = URL(string: url) { UIApplication.shared.open(u) }
        case .ignored(let why):
            phone.onLog?("PHONE call from the Phone app ignored reason=\(why.rawValue)")
        }
        #endif
    }

    /// The D17 keypad rule (`EmergencyNumbers` on `claude/ws-u-ui-ios`, `SimCompanionShell`), copied until that branch
    /// lands; then this is replaced by `EmergencyNumbers.isEmergency`. [n] is a dial string (`PhoneFormat.dialString`):
    /// Persian and Arabic-Indic digits are ASCII by then (`StartCallIntentTests`), so ASCII digits are all it needs.
    /// The gateway refuses an emergency number as well (`emergencyNumberRefused`); this sends it to the iPhone's own
    /// emergency call instead.
    nonisolated static func isEmergency(_ n: String) -> Bool {
        guard !n.isEmpty, n.allSatisfy({ $0.isASCII && $0.isNumber }) else { return false }
        return emergencyNumbers.contains(n)
    }

    nonisolated private static let emergencyNumbers: Set<String> = [
        "112", "911", "999", "000", "08", "110", "118", "119",
        "122", "123", "126", "180", "120", "113", "115", "125", "155", "156", "158", "177", "15", "16", "1122",
        "100", "101", "102", "103", "104", "106", "107", "108", "111", "117", "144", "17", "18", "997", "998", "190",
        "192", "193", "191", "199", "1669", "994", "10111", "10177",
    ]
}
