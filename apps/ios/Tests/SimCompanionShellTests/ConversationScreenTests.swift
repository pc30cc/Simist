// Host tests of the decisions behind the shell's Calls, Contacts and Messages views (step U9): the keypad (emergency
// numbers never reach the Android phone, service codes are never sent, the call button and its reason follow placing
// calls), a conversation (time lines, tails, delivery statuses, earlier pages, reply and send states, "To"
// suggestions, the bubble menu whose "Copy code" names no digits), the notes shown after an action, and what the
// sample phone answers for the live-only data (no issue, no older-messages row, delivery from the box). Synthetic data
// only; numbers in +1 NPA 555-0100…0199. No number is dialled and nothing is sent by these tests.

import Foundation
import SimCompanionCommands
import SimCompanionPhone
import SimCompanionProtocol
@testable import SimCompanionShell
import Testing

private let n1 = "+12025550101", n2 = "+12025550102", n3 = "+12025550103"
private let everything = Set(SCv1_CatalogueFeature.allCases.filter { $0 != .unspecified })
private let nothing = Set<SCv1_CatalogueFeature>()

private func context(_ features: FeatureContext, names: [String: String] = [:], region: String? = nil) -> ListContext {
    ListContext(sample: features == .sample, features: features, sims: [], region: region, name: { names[$0] })
}

private func sms(_ id: UInt64, _ address: String, _ body: String, box: SCv1_SmsBox = .inbox, at t: UInt64) -> ThreadItem {
    var m = SCv1_SmsMessage()
    m.id = id
    m.address = address
    m.body = body
    m.box = box
    m.timestampMs = t
    return .listed(m)
}

private func person(_ id: UInt64, _ name: String, _ numbers: [String], organization: String = "") -> SCv1_Contact {
    var c = SCv1_Contact()
    c.id = id
    c.displayName = name
    c.organization = organization
    c.phones = numbers.map { n in
        var p = SCv1_ContactPhone()
        p.number = n
        p.type = .mobile
        return p
    }
    return c
}

// MARK: - Keypad

@Suite struct KeypadPresenterTests {
    private let linked = FeatureContext.live(linked: true, served: everything)
    private let contexts: [FeatureContext] = [
        .live(linked: true, served: everything), .live(linked: true, served: nothing), .live(linked: true, served: nil),
        .live(linked: false, served: everything), .live(linked: false, served: nil), .sample,
    ]

    @Test func emergencyNumbersGoToThisIPhonesPhoneAppInEveryModeAndLinkState() {
        for f in contexts {
            for typed in ["112", "911", "9-1-1", "۱۱۲", "١١٢", "\u{2066}999\u{2069}", "110"] {
                let s = KeypadPresenter.state(typed, context: context(f))
                guard case .emergency(let url) = s.route else {
                    Issue.record("\(typed) in \(f): \(s.route), expected the system Phone app")
                    continue
                }
                #expect(url == "tel:" + PhoneFormat.dialString(typed))
                #expect(s.callButton == .available, "\(typed) in \(f)")
                #expect(s.emergencyMessage == .emergencyUseOwnPhoneApp)
            }
        }
    }

    @Test func noEmergencyNumberOnTheListIsEverRoutedToTheAndroidPhone() {
        for number in EmergencyNumbers.numbers {
            for f in contexts {
                if case .call = KeypadPresenter.state(number, context: context(f)).route {
                    Issue.record("\(number) in \(f) would be dialled through the Android phone")
                }
            }
        }
    }

    @Test func serviceCodesAreNeverSentAndSayWhy() {
        func route(_ typed: String, _ f: FeatureContext) -> KeypadRoute { KeypadPresenter.state(typed, context: context(f)).route }
        let withoutUssd = Set(everything.filter { $0 != .ussd })
        #expect(route("*100#", .live(linked: true, served: withoutUssd)) == .serviceCode(reason: .reasonUssdNotOffered))
        #expect(route("*100#", .live(linked: true, served: nothing)) == .serviceCode(reason: .reasonUssdNotOffered))
        #expect(route("*100#", .live(linked: false, served: nil)) == .serviceCode(reason: .reasonNotLinked))
        #expect(route("*100#", .live(linked: true, served: nil)) == .serviceCode(reason: .pillChecking))
        #expect(route("*100#", .sample) == .serviceCode(reason: .reasonUssdNotOffered))
        // Served one day: the shell still has no USSD screen and sends nothing.
        #expect(route("*100#", .live(linked: true, served: everything)) == .serviceCode(reason: .previewNotBuilt))
        // Not a valid code either: never dialled as a number.
        #expect(route("*#06", linked) == .serviceCode(reason: .previewNotBuilt))
        let s = KeypadPresenter.state("*100#", context: context(.live(linked: true, served: nothing)))
        #expect(s.callButton == .unavailable(.reasonUssdNotOffered))
        #expect(s.emergencyMessage == nil)
    }

    @Test func theCallButtonFollowsPlacingCallsWithItsReason() {
        func button(_ f: FeatureContext) -> ActionState { KeypadPresenter.state(n1, context: context(f)).callButton }
        #expect(button(linked) == .available)
        #expect(button(.sample) == .available) // the sample phone's call does nothing and says so
        #expect(button(.live(linked: true, served: nothing)) == .unavailable(.reasonNotSharedAllow))
        #expect(button(.live(linked: true, served: nil)) == .unavailable(.pillChecking))
        #expect(button(.live(linked: false, served: everything)) == .unavailable(.reasonNotLinked))
        #expect(KeypadPresenter.state(n1, context: context(linked)).route == .call(n1))
        #expect(KeypadPresenter.state(n1, context: context(linked)).placeCalls == .inTesting)
        #expect(KeypadPresenter.state(n1, context: context(.sample)).placeCalls == .sample)
    }

    @Test func nothingTypedOrNotANumberOffersNoCallAndGivesNoReason() {
        for typed in ["", "+", "1+2", String(repeating: "5", count: 21)] {
            let s = KeypadPresenter.state(typed, context: context(linked))
            #expect(s.callButton == .unavailable(nil), "\(typed)")
            #expect(s.route == (typed.isEmpty ? .empty : .invalid), "\(typed)")
        }
    }

    @Test func theDisplayIsGroupedInAsciiDigitsWithTheContactsName() {
        let s = KeypadPresenter.state(n1, context: context(linked, names: [n1: "Maya"], region: "us"))
        #expect(s.display.allSatisfy { $0.isASCII })
        #expect(PhoneFormat.dialString(s.display) == n1)
        #expect(s.name == "Maya")
        #expect(KeypadPresenter.state(n2, context: context(linked, names: [n1: "Maya"])).name == nil)
    }

    @Test func keysTypeOnlyDialCharactersUpToTheLimit() {
        var t = ""
        for k in ["1", "a", "2", "", "12", "*", "#", "+", "٣"] { t = KeypadPresenter.append(t, k) }
        #expect(t == "12*#+")
        #expect(KeypadPresenter.deleteLast(t) == "12*#")
        #expect(KeypadPresenter.deleteLast("") == "")
        var long = ""
        for _ in 0..<40 { long = KeypadPresenter.append(long, "5") }
        #expect(long.count == KeypadPresenter.maxLength)
        #expect(KeypadPresenter.keys.flatMap { $0 }.map(\.digit) == ["1", "2", "3", "4", "5", "6", "7", "8", "9", "*", "0", "#"])
        // Holding 0 types +, which the key under it shows; a + after the first character makes the number invalid.
        #expect(KeypadPresenter.keys.flatMap { $0 }.first { $0.digit == KeypadPresenter.zeroKey }?.letters == KeypadPresenter.plus)
        #expect(KeypadPresenter.append("", KeypadPresenter.plus) == "+")
        #expect(KeypadPresenter.state(KeypadPresenter.append("1", KeypadPresenter.plus), context: context(linked)).route == .invalid)
    }

    @Test func pastedNumbersAreFoldedButNeverSilentlyChanged() {
        #expect(KeypadPresenter.pasted("\u{2066}+1 (202) 555-0101\u{2069}") == n1)
        #expect(KeypadPresenter.pasted("۰۲۰۲۵۵۵۰۱۰۱") == "02025550101")
        #expect(KeypadPresenter.pasted("٠٢٠٢٥٥٥٠١٠٢") == "02025550102")
        // Letters stay, so the number reads as not dialable instead of being joined from parts.
        let odd = KeypadPresenter.pasted("call 555 0101")
        #expect(KeypadPresenter.state(odd, context: context(linked)).route == .invalid)
        #expect(KeypadPresenter.pasted(String(repeating: "5", count: 50)).count == KeypadPresenter.maxLength)
    }

    @Test func deleteAppearsOnceSomethingIsTypedAndTheKeysCarryThePhonesLetters() {
        // As on the iPhone's keypad (D36): no Delete while nothing is typed, in every route.
        for f in contexts {
            #expect(!KeypadPresenter.state("", context: context(f)).showsDelete, "\(f)")
            for typed in ["1", "+", "*", "112", n1, "*100#", "1+2"] {
                #expect(KeypadPresenter.state(typed, context: context(f)).showsDelete, "\(typed) in \(f)")
            }
        }
        // The letters printed under the keys: the same in every language, as on a phone.
        #expect(KeypadPresenter.keys.flatMap { $0 }.map(\.letters)
            == ["", "ABC", "DEF", "GHI", "JKL", "MNO", "PQRS", "TUV", "WXYZ", "", "+", ""])
        #expect(KeypadPresenter.keys.allSatisfy { $0.count == 3 } && KeypadPresenter.keys.count == 4)
    }
}

// MARK: - A conversation

@Suite struct ThreadPresenterTests {
    private let hour: UInt64 = 3_600_000

    @Test func timeLinesTailsAndStatusesFollowTheRuns() {
        let items: [ThreadItem] = [
            sms(1, n1, "a", at: 1_000),
            sms(2, n1, "b", at: 2_000),
            sms(3, n1, "c", box: .sent, at: 3_000),
            sms(4, n1, "d", box: .sent, at: 4_000),
            sms(5, n1, "e", at: 4_000 + hour + 1),
            sms(6, n1, "f", box: .failed, at: 4_000 + hour + 2),
            sms(7, n1, "g", box: .sent, at: 4_000 + hour + 3),
        ]
        let (entries, earlier) = ThreadPresenter().entries(items) { DeliveryStatus.of($0, operation: nil) }
        #expect(!earlier)
        #expect(entries.map(\.showsTime) == [true, false, false, false, true, false, false])
        #expect(entries.map(\.tail) == [false, true, false, true, true, false, true])
        // Received messages never show a status; own ones on the last of a run, or with an issue.
        #expect(entries.map(\.status) == [nil, nil, nil, .box(.sent), nil, nil, .box(.sent)])
        let failed = ThreadPresenter().entries([sms(1, n1, "x", box: .sent, at: 1), sms(2, n1, "y", box: .sent, at: 2)]) { item in
            item.id == "m1" ? .failed(.carrierRejected) : .sent
        }.entries
        #expect(failed.map(\.status) == [.failed(.carrierRejected), .sent])
    }

    @Test func anOwnMessageWithoutItsOperationIsNeverShownAsSent() {
        let out = OutgoingMessage(operationID: Data([1, 2]), address: n1, body: "hi", createdMs: 10)
        let e = ThreadPresenter().entries([.outgoing(out)]) { DeliveryStatus.of($0, operation: nil) }.entries
        #expect(e.first?.status == .unknown(.outcomeUnknown))
        #expect(IssueKeys.key(e.first!.status!) == .deliveryUnknown)
    }

    @Test func theNewestPageIsDrawnAndEarlierOnesComeAPageAtATime() {
        let items = (1...250).map { sms(UInt64($0), n1, "m\($0)", at: UInt64($0)) }
        var p = ThreadPresenter()
        var (entries, earlier) = p.entries(items) { DeliveryStatus.of($0, operation: nil) }
        #expect(entries.count == ThreadPresenter.page && earlier)
        #expect(entries.last?.id == "m250" && entries.first?.id == "m151")
        #expect(entries.first?.showsTime == true)
        p.showEarlier()
        (entries, earlier) = p.entries(items) { DeliveryStatus.of($0, operation: nil) }
        #expect(entries.count == 200 && earlier)
        p.showEarlier()
        (entries, earlier) = p.entries(items) { DeliveryStatus.of($0, operation: nil) }
        #expect(entries.count == 250 && !earlier)
        #expect(ThreadPresenter(shown: 0).shown == 1)
    }

    @Test func onlyANumberCanBeRepliedToAndSendFollowsSendingTexts() {
        let linked = context(.live(linked: true, served: everything))
        #expect(ThreadPresenter.reply(to: n1, context: linked) == .composer(send: .available))
        #expect(ThreadPresenter.reply(to: "BANK", context: linked) == .cannotReply)
        #expect(ThreadPresenter.reply(to: n1, context: context(.live(linked: true, served: nothing)))
            == .composer(send: .unavailable(.reasonNotSharedAllow)))
        #expect(ThreadPresenter.reply(to: n1, context: context(.sample)) == .composer(send: .available))

        #expect(ThreadPresenter.send("hi", to: n1, context: linked) == .available)
        #expect(ThreadPresenter.send("  \n", to: n1, context: linked) == .unavailable(nil))
        #expect(ThreadPresenter.send("hi", to: "", context: linked) == .unavailable(nil))
        #expect(ThreadPresenter.send("hi", to: "*100#", context: linked) == .unavailable(nil))
        #expect(ThreadPresenter.send("hi", to: n1, context: context(.live(linked: false, served: everything)))
            == .unavailable(.reasonNotLinked))
        #expect(ThreadPresenter.send("hi", to: n1, context: context(.sample)) == .available)
    }

    @Test func partsCountTheSmsATextTakes() {
        #expect(ThreadPresenter.parts("") == nil)
        #expect(ThreadPresenter.parts("hi")?.count == 1)
        #expect(ThreadPresenter.parts(String(repeating: "a", count: 161))?.count == 2)
        #expect(ThreadPresenter.parts("سلام")?.encoding == .ucs2)
    }

    @Test func toSuggestionsMatchNamesAndNumbersOnceEach() {
        let contacts = [
            person(1, "Maya", [n1, "+1 202 555 0101"]),
            person(2, "Omar", [n2], organization: "Town library"),
            person(3, "Lina", ["INFO"]),
            person(4, "Maya B", [n3]),
        ]
        #expect(ThreadPresenter.suggestions("", contacts: contacts).isEmpty)
        #expect(ThreadPresenter.suggestions("may", contacts: contacts).map(\.number) == [n1, n3])
        #expect(ThreadPresenter.suggestions("library", contacts: contacts).map(\.name) == ["Omar"])
        #expect(ThreadPresenter.suggestions("5550102", contacts: contacts).map(\.number) == [n2])
        #expect(ThreadPresenter.suggestions("lina", contacts: contacts).isEmpty) // not a number that can be texted
        #expect(ThreadPresenter.suggestions("555", contacts: contacts, limit: 2).map(\.number) == [n1, n2])
        #expect(ThreadPresenter.suggestions("5", contacts: contacts).isEmpty) // one digit matches no number (SearchText)
    }

    @Test func theBubbleMenuCopiesACodeOnlyOnATapAndNamesNoDigits() throws {
        let parsed = MessageText.parse("Your code is 482913. Call +1 202 555 0103 or see https://example.org/x")
        let menu = BubbleAction.menu(parsed.entities, canCall: true)
        #expect(menu.first == .copyText && menu.dropFirst().first == .forward)
        #expect(menu.contains { if case .copyCode = $0 { return true } else { return false } })
        #expect(menu.contains { if case .call = $0 { return true } else { return false } })
        #expect(menu.contains { if case .copyLink = $0 { return true } else { return false } })
        #expect(!BubbleAction.menu(parsed.entities, canCall: false).contains { if case .call = $0 { return true } else { return false } })
        // "Copy code" names no digit in any language.
        let digits = CharacterSet(charactersIn: "0123456789٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹")
        for lang in shellLanguages {
            let text = try shellText(lang)(BubbleAction.copyCode("482913").label)
            #expect(text.rangeOfCharacter(from: digits) == nil, "\(lang): \(text)")
            #expect(!text.contains("%"), "\(lang)")
        }
    }
}

// MARK: - Notes after an action

// MARK: - A number's details

@Suite struct NumberDetailTests {
    @Test func aNumberAloneOffersCallAndMessageOnlyWhileTheyAreAvailable() {
        let linked = ContactsPresenter.numberRow(n1, context: context(.live(linked: true, served: everything)))
        #expect(linked.call == .available)
        #expect(linked.message == .available)
        #expect(linked.type == .word(.phoneTypeOther))
        #expect(linked.display.first == PhoneFormat.lri && linked.display.last == PhoneFormat.pdi)

        let notLinked = ContactsPresenter.numberRow(n1, context: context(.live(linked: false, served: everything)))
        #expect(notLinked.call == .unavailable(.reasonNotLinked))
        #expect(notLinked.message == .unavailable(.reasonNotLinked))

        let notServed = ContactsPresenter.numberRow(n1, context: context(.live(linked: true, served: nothing)))
        #expect(!notServed.call.isAvailable)
        #expect(!notServed.message.isAvailable)
    }

    @Test func aSenderThatIsNotANumberCannotBeTextedFromItsDetails() {
        let row = ContactsPresenter.numberRow("SAMPLEBANK", context: context(.sample))
        #expect(row.message == .notApplicable)
    }

    @Test func aContactsNumbersUseTheSameRowsAsANumberAlone() {
        let ctx = context(.live(linked: true, served: everything))
        let detail = ContactsPresenter().detail(person(1, "Ada Sample", [n1, n2]), context: ctx)
        #expect(detail.numbers == [ContactsPresenter.numberRow(n1, type: .word(.phoneTypeMobile), context: ctx),
                                   ContactsPresenter.numberRow(n2, type: .word(.phoneTypeMobile), context: ctx)])
    }
}

@Suite struct ActionNoticeTests {
    @Test func theSamplePhoneSaysNothingWasDone() {
        for key in [ShellKey.sampleNoCall, .sampleNothingSent, .sampleNothingDeleted] {
            let n = ActionNotice.of(.sampleNothingDone(key), lastIssue: .notConnected)
            #expect(n?.text == key && n?.tone == .info)
        }
    }

    @Test func aLiveActionShowsOnlyAnImmediateRefusalInTheShellsWords() {
        #expect(ActionNotice.of(.handedOver, lastIssue: nil) == nil)
        #expect(ActionNotice.of(.handedOver, lastIssue: .simUnavailable)?.text == .issueSimUnavailable)
        #expect(ActionNotice.of(.handedOver, lastIssue: .simUnavailable)?.tone == .danger)
        #expect(ActionNotice.of(.unavailable(nil), lastIssue: .invalidNumber)?.text == .issueInvalidNumber)
        #expect(ActionNotice.of(.unavailable(.reasonNotLinked), lastIssue: .invalidNumber)?.text == .reasonNotLinked)
        #expect(ActionNotice.of(.unavailable(nil), lastIssue: nil) == nil)
        #expect(ActionNotice.of(.ignored, lastIssue: .busy) == nil)
        #expect(ActionNotice.of(.useOwnPhoneApp(url: "tel:112", message: .emergencyUseOwnPhoneApp), lastIssue: nil)?.text
            == .emergencyUseOwnPhoneApp)
        #expect(ActionNotice.copied.text == .noticeCopied)
    }
}

// MARK: - The sample phone's answers for live-only data

@Suite struct SampleSourceDefaultsTests {
    @MainActor @Test func theSamplePhoneHasNoIssueNoOlderRowAndDeliveryFromTheBox() throws {
        let src = DemoShellSource(nowMs: 2_000_000_000_000, text: try shellText("en"))
        #expect(src.lastIssue == nil)
        #expect(src.olderFooter == nil)
        #expect(src.deliveryStatus(sms(1, n1, "a", at: 1)) == .received)
        #expect(src.deliveryStatus(sms(2, n1, "b", box: .sent, at: 2)) == .box(.sent))
        let out = OutgoingMessage(operationID: Data([9]), address: n1, body: "x", createdMs: 3)
        #expect(src.deliveryStatus(.outgoing(out)) == .unknown(.outcomeUnknown))
        // Every action the screens offer does nothing on the sample phone and says so.
        #expect(ActionNotice.of(src.call(n1, sim: nil), lastIssue: src.lastIssue)?.text == .sampleNoCall)
        #expect(ActionNotice.of(src.perform(.sendText(to: n1, body: "hi", sim: nil)), lastIssue: src.lastIssue)?.text
            == .sampleNothingSent)
        #expect(src.perform(.refresh) == .ignored && src.perform(.loadOlderMessages) == .ignored)
        // An emergency number goes to this iPhone's own Phone app on the sample phone too.
        #expect(src.call("112", sim: nil) == .useOwnPhoneApp(url: "tel:112", message: .emergencyUseOwnPhoneApp))
    }
}
