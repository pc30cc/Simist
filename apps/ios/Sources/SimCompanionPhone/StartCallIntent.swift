// A call started from the iPhone's Phone app (a Recents entry or a contact card) for a CallKit app arrives as an
// `NSUserActivity` whose interaction carries an `INStartCallIntent` with the number in its first contact's person
// handle (ADR-0010 A2, A3; D22 switch 2). This parser decides what the app does with it; the App reads the activity
// (Intents framework) and shows the confirmation.
//
// - Only while switches 1 and 2 are on (`IntegrationSettings.callsFromPhoneApp`); otherwise the app only opens.
// - A number becomes a dial request: the app opens, names the Android SIM that will be used, and only after the person
//   confirms sends `call_dial` and shows its own call screen (never CXStartCallAction without a media route).
// - An emergency number is never dialled through the Android phone: it goes to this iPhone's own Phone app (`tel:`,
//   which iOS confirms), as the D17 keypad does (`EmergencyNumbers` on the shell branch; the predicate is injected).
//   This holds whatever the switches say, so a tap on an emergency number is never left without a way to call.
// - A service code (`*`/`#`), letters or an e-mail handle are never dialled or sent as USSD from here.

import Foundation

/// What the app does with a call started from the Phone app.
public enum StartCallRequest: Equatable, Sendable {
    /// Ask the person to confirm, naming the Android SIM, then `call_dial` [number] (catalogue charset).
    case dial(String)
    /// Hand the number to this iPhone's own Phone app (the `tel:` URL string), never the Android phone.
    case emergency(url: String)
    case ignored(StartCallIgnored)
}

/// Why a call from the Phone app is not handled (log reasons: never a number).
public enum StartCallIgnored: String, Equatable, Sendable {
    case notACallIntent = "not_a_call_intent"
    case switchesOff = "switches_off"
    case noNumber = "no_number"
    case notDialable = "not_dialable"
}

public enum StartCallIntent {
    /// The user activity type of a call from Recents, a contact card or Siri: the intent's class name. Listed in the
    /// app's `NSUserActivityTypes` (project.yml).
    public static let activityType = "INStartCallIntent"

    /// [handle]: the first contact's `personHandle.value`. [enabled]: switches 1 and 2 are on. [isEmergency]: the
    /// keypad's emergency rule, given the number as `PhoneFormat.dialString` leaves it.
    public static func parse(activityType: String, handle: String?, enabled: Bool,
                             isEmergency: (String) -> Bool) -> StartCallRequest {
        guard activityType == Self.activityType else { return .ignored(.notACallIntent) }
        switch NumberShape.of(handle ?? "") {
        case .dialable(let number):
            if isEmergency(number) { return .emergency(url: "tel:" + number) }
            return enabled ? .dial(number) : .ignored(.switchesOff)
        case .empty:
            return .ignored(.noNumber)
        case .serviceCode, .invalidServiceCode, .invalid:
            return .ignored(.notDialable)
        }
    }
}
