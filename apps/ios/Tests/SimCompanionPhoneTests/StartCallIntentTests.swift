// Host tests of the Phone-app call parser (ADR-0010 A2, A3; D22 switch 2). Fictional +1 555 0100 xx numbers; the
// emergency predicate is a stand-in for the shell's `EmergencyNumbers` (D17).

import SimCompanionPhone
import Testing

private let type = StartCallIntent.activityType
private let emergencyStandIn: Set<String> = ["112", "911"]
private func isEmergency(_ n: String) -> Bool { emergencyStandIn.contains(n) }

@Suite struct StartCallIntentTests {
    @Test func theActivityTypeIsTheIntentsClassName() {
        #expect(StartCallIntent.activityType == "INStartCallIntent")
    }

    @Test func aNumberBecomesADialRequestWhileBothSwitchesAreOn() {
        #expect(StartCallIntent.parse(activityType: type, handle: "+1 (555) 010-0042", enabled: true,
                                      isEmergency: isEmergency) == .dial("+15550100042"))
        #expect(StartCallIntent.parse(activityType: type, handle: "555.010.0043", enabled: true,
                                      isEmergency: isEmergency) == .dial("5550100043"))
        // Persian digits from a contact card.
        #expect(StartCallIntent.parse(activityType: type, handle: "۵۵۵۰۱۰۰۰۴۴", enabled: true,
                                      isEmergency: isEmergency) == .dial("5550100044"))
    }

    @Test func withTheSwitchesOffTheAppOnlyOpens() {
        #expect(StartCallIntent.parse(activityType: type, handle: "+15550100042", enabled: false,
                                      isEmergency: isEmergency) == .ignored(.switchesOff))
    }

    @Test func anEmergencyNumberGoesToThisIPhoneWhateverTheSwitchesSay() {
        var seen: [String] = []
        let check: (String) -> Bool = { seen.append($0); return isEmergency($0) }
        for enabled in [true, false] {
            #expect(StartCallIntent.parse(activityType: type, handle: "1 1 2", enabled: enabled, isEmergency: check)
                    == .emergency(url: "tel:112"))
            #expect(StartCallIntent.parse(activityType: type, handle: "911", enabled: enabled, isEmergency: check)
                    == .emergency(url: "tel:911"))
        }
        #expect(seen == ["112", "911", "112", "911"], "the predicate gets the dial string")
    }

    @Test func anEmergencyNumberInPersianOrArabicIndicDigitsReachesTheRuleAsASCII() {
        var seen: [String] = []
        let check: (String) -> Bool = { seen.append($0); return isEmergency($0) }
        #expect(StartCallIntent.parse(activityType: type, handle: "\u{06F1}\u{06F1}\u{06F2}", enabled: true, isEmergency: check)
                == .emergency(url: "tel:112"))
        #expect(StartCallIntent.parse(activityType: type, handle: "\u{0669}\u{0661}\u{0661}", enabled: false, isEmergency: check)
                == .emergency(url: "tel:911"))
        #expect(seen == ["112", "911"])
    }

    @Test func otherActivitiesAreNotCalls() {
        for t in ["NSUserActivityTypeBrowsingWeb", "INSendMessageIntent", "INStartAudioCallIntent", ""] {
            #expect(StartCallIntent.parse(activityType: t, handle: "+15550100042", enabled: true,
                                          isEmergency: isEmergency) == .ignored(.notACallIntent))
        }
        #expect(StartCallIntent.parse(activityType: "INSendMessageIntent", handle: "112", enabled: true,
                                      isEmergency: isEmergency) == .ignored(.notACallIntent))
    }

    @Test func noNumberOrNoDialableNumberIsIgnored() {
        for h in [nil, "", "  "] as [String?] {
            #expect(StartCallIntent.parse(activityType: type, handle: h, enabled: true, isEmergency: isEmergency)
                    == .ignored(.noNumber))
        }
        for h in ["*100#", "*#06", "someone@example.invalid", "abc", "+1555+0100"] {
            #expect(StartCallIntent.parse(activityType: type, handle: h, enabled: true, isEmergency: isEmergency)
                    == .ignored(.notDialable), "\(h)")
        }
    }

    @Test func ignoredReasonsAreLogWordsWithoutANumber() {
        let words = [StartCallIgnored.notACallIntent, .switchesOff, .noNumber, .notDialable].map(\.rawValue)
        #expect(words == ["not_a_call_intent", "switches_off", "no_number", "not_dialable"])
    }
}
