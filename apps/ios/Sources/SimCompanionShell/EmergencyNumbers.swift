// Emergency numbers on the shell's keypad (spec "Emergency calls"; COPY-RULES.md section 8). A number on this
// conservative list is never sent to the Android phone: the keypad says "For emergencies use this iPhone's own Phone
// app" and offers a `tel:` button that iOS confirms; the message stays even if iOS refuses.
//
// The list is a guard in front of the remote dial, not the emergency identification itself: it errs towards too many
// numbers (a short code on it cannot be dialled through the Android phone), and the gateway still checks every number
// with the platform's own emergency-number API and refuses it (`EMERGENCY_NUMBER_REFUSED`, MESSAGES.md). It covers the
// common international numbers and those of the regions of the seven languages the shell was drafted in (D28). Owner
// decision D34 left four app languages; the numbers of China, Indonesia and Pakistan stay: someone there may use the
// app in English, and the list errs towards too many numbers. Tests only call `route`; no number is ever dialled by a
// test (spec QA-032).

import SimCompanionPhone

/// Where a typed number goes.
public enum DialRoute: String, Sendable, CaseIterable {
    /// The ordinary remote dial through the Android phone (`PhoneCenter.dial`).
    case gateway
    /// This iPhone's own Phone app (`tel:`), never the Android phone.
    case system
}

public enum EmergencyNumbers {
    /// Digits only, as `PhoneFormat.dialString` leaves them.
    public static let numbers: Set<String> = [
        // The numbers 3GPP handsets always treat as emergency numbers (112, 911; without a SIM also the others).
        "112", "911", "999", "000", "08", "110", "118", "119",
        // Regions of the D28 languages (kept after D34): Egypt, China, Indonesia, Iran, Turkey, Pakistan.
        "122", "123", "126", "180", "120", "113", "115", "125", "155", "156", "158", "177", "15", "16", "1122",
        // Other common national numbers (South Asia, Europe, Oceania, the Gulf, the Americas, Southeast Asia, Africa).
        "100", "101", "102", "103", "104", "106", "107", "108", "111", "117", "144", "17", "18", "997", "998", "190",
        "192", "193", "191", "199", "1669", "994", "10111", "10177",
    ]

    /// Whether a typed or pasted number is on the list (separators, direction marks and Persian or Arabic-Indic digits
    /// are folded first; a number with `+`, `*` or `#` is not an emergency number here).
    public static func isEmergency(_ typed: String) -> Bool {
        let d = PhoneFormat.dialString(typed)
        guard !d.isEmpty, d.allSatisfy({ $0.isASCII && $0.isNumber }) else { return false }
        return numbers.contains(d)
    }

    public static func route(_ typed: String) -> DialRoute {
        isEmergency(typed) ? .system : .gateway
    }

    /// The `tel:` URL string for this iPhone's own Phone app (iOS asks to confirm before it dials).
    public static func systemDialURL(_ typed: String) -> String {
        "tel:" + PhoneFormat.dialString(typed)
    }
}
