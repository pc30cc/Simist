// The keypad sheet (D17-UI-PLAN.md section 8, "Keypad sheet"): what the typed number is, what the green call button
// does and why it may not. The SwiftUI sheet (U9, KeypadSheet.swift) only draws this.
//
// - The number is shown left to right in ASCII digits, grouped for reading (`PhoneFormat.format`); Persian and
//   Arabic-Indic digits pasted in are folded first (`PhoneFormat.dialString`). The keypad grid is never mirrored.
// - A number on the conservative emergency list is never sent to the Android phone (COPY-RULES.md section 8): the call
//   button opens this iPhone's own Phone app (`tel:`, iOS asks to confirm) in every mode and link state, and the sheet
//   says "For emergencies use this iPhone's own Phone app" for as long as the number is typed.
// - A service code (`*`, `#`) is never dialled as a number and the shell sends no USSD code: the gateway offers none
//   yet (`ussd_consent` is never given), so the sheet shows the USSD feature's reason. Were USSD ever served, the
//   shell still has no USSD screen and says so ("not in the preview yet") instead of sending.
// - Otherwise the call button follows placing calls (`CALL_DIAL` served and linked, or the sample phone, whose call
//   does nothing and says so); its reason is shown when it is not offered.

import SimCompanionPhone

/// Where the typed number goes when the call button is tapped.
public enum KeypadRoute: Equatable, Sendable {
    /// Nothing typed.
    case empty
    /// An emergency number: this iPhone's own Phone app with this `tel:` URL, never the Android phone.
    case emergency(url: String)
    /// A service code: not sent from the shell; the reason shown.
    case serviceCode(reason: ShellKey)
    /// Not a number that can be dialled (a `+` that is not first, more than 20 digits).
    case invalid
    /// A number for the Android phone (the dial string, `NumberShape.dialable`).
    case call(String)
}

public struct KeypadState: Equatable, Sendable {
    /// The typed text grouped for reading (ASCII digits, no isolate: the view keeps the field left to right).
    public let display: String
    /// The contact's name for the typed number, if any.
    public let name: String?
    public let route: KeypadRoute
    /// The green call button: offered, or not with its reason (nil reason: nothing to say, e.g. nothing typed).
    public let callButton: ActionState
    /// Placing calls (the pill above the keys: "In testing" while G2-CONTROL is open, "Sample" on the sample phone, or
    /// why it is not available).
    public let placeCalls: FeatureAvailability
    /// The text shown while an emergency number is typed; nil otherwise.
    public let emergencyMessage: ShellKey?
    /// Delete appears once something is typed, as on the iPhone's keypad.
    public let showsDelete: Bool
}

/// One key of the keypad: what it types, and the letters printed under it (the same in every language, as on a phone).
public struct KeypadKey: Hashable, Sendable {
    public let digit: String
    public let letters: String

    init(_ digit: String, _ letters: String) {
        self.digit = digit
        self.letters = letters
    }
}

public enum KeypadPresenter {
    /// The longest text the keypad keeps (a USSD code's limit; a number has at most 21 characters).
    public static let maxLength = 32
    /// The characters the keys type.
    public static let keyCharacters: Set<Character> = ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "*", "#", "+"]
    /// The key that types `plus` when touched and held.
    public static let zeroKey = "0"
    public static let plus = "+"

    /// The keys in their fixed order (never mirrored), each with the letters printed under it.
    public static let keys: [[KeypadKey]] = [
        [KeypadKey("1", ""), KeypadKey("2", "ABC"), KeypadKey("3", "DEF")],
        [KeypadKey("4", "GHI"), KeypadKey("5", "JKL"), KeypadKey("6", "MNO")],
        [KeypadKey("7", "PQRS"), KeypadKey("8", "TUV"), KeypadKey("9", "WXYZ")],
        [KeypadKey("*", ""), KeypadKey("0", "+"), KeypadKey("#", "")],
    ]

    /// A key's diameter in points: [scaled] (the key token scaled with the text size), capped so that a row of three
    /// keys and its two [gap]s fit [width] (the sheet's content width; 0 while not measured yet), and never under the
    /// 44-pt touch minimum. At the accessibility text sizes the scaled keys alone are wider than the screen (U9 review
    /// R7).
    public static func keySize(scaled: Double, width: Double, gap: Double) -> Double {
        guard width > 0 else { return scaled }
        return max(ShellTokens.Size.touchMinIOS, min(scaled, (width - 2 * gap) / 3))
    }

    /// [typed] after a key (a digit, `*`, `#`, or `+` from holding 0); anything else, or past `maxLength`, is ignored.
    public static func append(_ typed: String, _ key: String) -> String {
        guard key.count == 1, let c = key.first, keyCharacters.contains(c), typed.count < maxLength else { return typed }
        return typed + key
    }

    /// [typed] without its last character.
    public static func deleteLast(_ typed: String) -> String {
        String(typed.dropLast())
    }

    /// Pasted text as the keypad keeps it: separators and direction marks dropped, Persian and Arabic-Indic digits as
    /// ASCII (`PhoneFormat.dialString`), at most `maxLength` characters. Anything else stays, so the number reads as
    /// not dialable instead of being silently changed.
    public static func pasted(_ text: String) -> String {
        String(PhoneFormat.dialString(text).prefix(maxLength))
    }

    public static func state(_ typed: String, context: ListContext) -> KeypadState {
        let placeCalls = context.availability(.placeCalls)
        let display = PhoneFormat.format(typed, region: context.region)
        let showsDelete = !typed.isEmpty
        switch NumberShape.of(typed) {
        case .empty:
            return KeypadState(display: display, name: nil, route: .empty, callButton: .unavailable(nil),
                               placeCalls: placeCalls, emergencyMessage: nil, showsDelete: showsDelete)
        case .serviceCode, .invalidServiceCode:
            let reason = ussdReason(context)
            return KeypadState(display: display, name: nil, route: .serviceCode(reason: reason),
                               callButton: .unavailable(reason), placeCalls: placeCalls, emergencyMessage: nil,
                               showsDelete: showsDelete)
        case .invalid:
            return KeypadState(display: display, name: nil, route: .invalid, callButton: .unavailable(nil),
                               placeCalls: placeCalls, emergencyMessage: nil, showsDelete: showsDelete)
        case .dialable(let number):
            let name = context.name(number)
            if EmergencyNumbers.route(number) == .system {
                return KeypadState(display: display, name: name,
                                   route: .emergency(url: EmergencyNumbers.systemDialURL(number)),
                                   callButton: .available, placeCalls: placeCalls,
                                   emergencyMessage: .emergencyUseOwnPhoneApp, showsDelete: showsDelete)
            }
            return KeypadState(display: display, name: name, route: .call(number),
                               callButton: context.action(.placeCalls), placeCalls: placeCalls, emergencyMessage: nil,
                               showsDelete: showsDelete)
        }
    }

    /// Why a service code is not sent: the USSD feature's reason, or, were USSD served, that the shell has no USSD
    /// screen yet.
    static func ussdReason(_ context: ListContext) -> ShellKey {
        let a = context.availability(.ussdCodes)
        if a.showsData { return .previewNotBuilt }
        return ShellFeature.ussdCodes.reason(a) ?? a.pill ?? .reasonUssdNotOffered
    }
}
