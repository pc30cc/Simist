// Host tests of the keypad's emergency routing: every number on the list goes to this iPhone's own Phone app, never
// to the Android phone. Only the pure `route` function is called; nothing is ever dialled (spec QA-032). Other
// numbers are fictional (+1 NPA 555-0100…0199).

import SimCompanionShell
import Testing

@Suite struct EmergencyNumbersTests {
    @Test func everyEntryRoutesToThisIPhonesOwnPhoneApp() {
        for n in EmergencyNumbers.numbers {
            #expect(EmergencyNumbers.route(n) == .system, "\(n)")
            #expect(EmergencyNumbers.route(n) != .gateway, "\(n)")
            #expect(n.allSatisfy { $0.isASCII && $0.isNumber }, "\(n)")
        }
    }

    @Test func moreThanOnly112And911() {
        // spec "Emergency calls": not a hardcoded list of only 112/911. The regions of the D28 languages included, kept
        // after D34 removed three of those languages from the app: an emergency number does not depend on the language.
        #expect(EmergencyNumbers.numbers.count >= 30)
        for n in ["112", "911", "999", "000", "08", "110", "118", "119", // 3GPP defaults
                  "122", "123", "180", // Egypt
                  "120", // China (110, 119 above)
                  "113", "115", // Indonesia
                  "125", // Iran (110, 115 above)
                  "155", // Turkey (112 above)
                  "15", "1122"] { // Pakistan
            #expect(EmergencyNumbers.numbers.contains(n), "\(n)")
        }
    }

    @Test func typedFormsAreFoldedBeforeTheCheck() {
        for typed in ["1 1 2", " 911 ", "۱۱۲", "١١٢", "\u{2066}999\u{2069}", "(000)", "1-1-0", "۱۲۵"] {
            #expect(EmergencyNumbers.route(typed) == .system, "\(typed)")
        }
    }

    @Test func otherNumbersAndCodesGoTheOrdinaryWay() {
        for typed in ["+1 202 555 0100", "2025550101", "+15555550142", "*112#", "#112#", "+112", "1120", "11", "1", ""] {
            #expect(EmergencyNumbers.route(typed) == .gateway, "\(typed)")
            #expect(!EmergencyNumbers.isEmergency(typed), "\(typed)")
        }
    }

    @Test func theSystemDialUrlUsesTheFoldedDigits() {
        #expect(EmergencyNumbers.systemDialURL("۱۱۲") == "tel:112")
        #expect(EmergencyNumbers.systemDialURL("9 1 1") == "tel:911")
        #expect(ShellKey.emergencyUseOwnPhoneApp.rawValue == "emergency.use_own_phone_app")
    }
}
