// Host tests of the U9 review fixes to the shell's Calls, Contacts and Messages decisions: a screen reader never reads a
// one-time code's digits (R2: `SpokenText`, `ThreadRow.spokenPreview`, the spoken word in every language), the "In
// testing" pills above the lists (R4: `ListContext.inTesting`), a call that fails after it was handed over gets its note
// (R3: `PlacedCallWatch`), the keypad's keys fit the sheet at every text size (R7: `KeypadPresenter.keySize`) and an empty
// composer keeps the layout's direction (R8: `ThreadPresenter.typingRightToLeft`). Synthetic data only; numbers in +1
// NPA 555-0100…0199. Nothing is dialled or sent.

import Foundation
import SimCompanionCommands
import SimCompanionPhone
import SimCompanionProtocol
@testable import SimCompanionShell
import Testing

private let n1 = "+12025550101", n2 = "+12025550102"
private let everything = Set(SCv1_CatalogueFeature.allCases.filter { $0 != .unspecified })
private let word = "one-time code"
private let anyDigit = CharacterSet(charactersIn: "0123456789٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹")

private func listContext(_ features: FeatureContext) -> ListContext {
    ListContext(sample: features == .sample, features: features, sims: [], region: nil, name: { _ in nil })
}

private func inboxStore(_ messages: [(UInt64, String, String)]) -> ConversationStore {
    let s = ConversationStore(noticeMarks: MemorySmsNoticeMarkStore(), nowMs: { 2_000_000_000_000 })
    var page = SCv1_SmsPage()
    page.messages = messages.map { id, address, body in
        var m = SCv1_SmsMessage()
        m.id = id
        m.address = address
        m.body = body
        m.box = .inbox
        m.timestampMs = 1_000 * id
        return m
    }
    page.nextCursor = Data([1])
    var e = SCv1_Envelope()
    e.smsPage = page
    s.observe(e, authenticated: true)
    return s
}

// MARK: - R2: screen readers never read a one-time code

@Suite struct SpokenTextTests {
    @Test func aBubbleWithACodeIsReadWithTheWordInsteadOfTheDigits() throws {
        let parsed = MessageText.parse("Your verification code is 482913. Do not share it.")
        #expect(parsed.code == "482913")
        let spoken = try #require(SpokenText.message(parsed, codeWord: word))
        #expect(!spoken.contains("482913") && !spoken.contains("4829"))
        #expect(spoken == "Your verification code is one-time code. Do not share it.")
    }

    @Test func everyCopyOfTheCodeIsReplacedWhateverItsDigitsOrSpacing() throws {
        // The code twice, once grouped; Persian digits in a Persian text.
        let twice = MessageText.parse("Code 482913. Again: 482 913 (expires soon)")
        let spoken = try #require(SpokenText.message(twice, codeWord: word))
        #expect(spoken.rangeOfCharacter(from: anyDigit) == nil, "\(spoken)")
        let persian = MessageText.parse("کد تایید شما: ۴۸۲۹۱۳")
        let spokenFa = try #require(SpokenText.message(persian, codeWord: "کد یک‌بار مصرف"))
        #expect(spokenFa.rangeOfCharacter(from: anyDigit) == nil, "\(spokenFa)")
    }

    @Test func otherNumbersAndTextsWithoutACodeAreReadAsShown() {
        #expect(SpokenText.message(MessageText.parse("Lunch at noon? Call +1 202 555 0101"), codeWord: word) == nil)
        // A phone number that happens to hold the code's digits keeps them: it is a number, not the code.
        let parsed = MessageText.parse("Your code is 0101. Questions: +1 202 555 0101")
        let spoken = SpokenText.message(parsed, codeWord: word)
        #expect(spoken?.contains("555 0101") == true && spoken?.contains("is one-time code.") == true, "\(spoken ?? "nil")")
        #expect(SpokenText.redacting("no code here", codes: [], codeWord: word) == nil)
    }

    @Test func aConversationRowsPreviewIsReadWithoutTheCode() throws {
        let s = inboxStore([(1, n1, "See you at noon"), (2, "SAMPLEBANK", "Your security code is 482913. It expires in 10 minutes.")])
        let rows = ThreadListPresenter().list(s, context: listContext(.live(linked: true, served: everything))).rows
        let bank = try #require(rows.first { $0.address == "SAMPLEBANK" })
        #expect(bank.preview.contains("482913")) // shown as sent
        let spoken = try #require(bank.spokenPreview(codeWord: word))
        #expect(!spoken.contains("482913") && spoken.contains(word))
        let plain = try #require(rows.first { $0.address == n1 })
        #expect(plain.spokenPreview(codeWord: word) == nil)
    }

    /// Review SEC-R3-1: the preview is cut at 80 characters, but the code is found in the whole text, so a cut inside
    /// the code left its first digits in the spoken label.
    @Test func aCodeCutByThePreviewIsNotReadInPart() throws {
        let body = "Example Service: to finish signing in to the app, use verification code 48291375 within ten minutes."
        let s = inboxStore([(1, "SAMPLESVC", body)])
        let rows = ThreadListPresenter().list(s, context: listContext(.live(linked: true, served: everything))).rows
        let row = try #require(rows.first { $0.address == "SAMPLESVC" })
        #expect(row.preview.hasSuffix("…") && !row.preview.contains("48291375"), "\(row.preview)")
        #expect(row.preview.contains("482913"), "the cut falls inside the code: \(row.preview)")
        let spoken = try #require(row.spokenPreview(codeWord: word))
        #expect(spoken.rangeOfCharacter(from: anyDigit) == nil, "\(spoken)")
        #expect(spoken.hasSuffix(word + "…"), "\(spoken)")

        // Directly: a 3+3 code cut after its fifth digit, Persian digits, a number before the code, a whole code before
        // the cut, and digits at the cut that begin no code.
        #expect(SpokenText.redactingPreview("Use 123 45…", codes: ["123456"], codeWord: word) == "Use \(word)…")
        #expect(SpokenText.redactingPreview("کد ۴۸۲۹۱…", codes: ["482913"], codeWord: word) == "کد \(word)…")
        #expect(SpokenText.redactingPreview("Ref 99 4829…", codes: ["482913"], codeWord: word) == "Ref 99 \(word)…")
        #expect(SpokenText.redactingPreview("Code 482913, ref 4…", codes: ["482913"], codeWord: word)
                == "Code \(word), ref \(word)…")
        #expect(SpokenText.redactingPreview("Code 482913 then call 555 01…", codes: ["482913"], codeWord: word)
                == "Code \(word) then call 555 01…")
        #expect(SpokenText.redactingPreview("Call 555 01…", codes: ["482913"], codeWord: word) == nil)
        #expect(SpokenText.redactingPreview("Use 1234…", codes: [], codeWord: word) == nil)
        #expect(SpokenText.redactingPreview("Use 482913 now", codes: ["482913"], codeWord: word) == "Use \(word) now")
    }

    @Test func theSpokenWordHasNoDigitsInAnyLanguage() throws {
        for lang in shellLanguages {
            let text = try shellText(lang)(.spokenCode)
            #expect(!text.isEmpty && text != ShellKey.spokenCode.rawValue, "\(lang)")
            #expect(text.rangeOfCharacter(from: anyDigit) == nil, "\(lang): \(text)")
        }
    }
}

// MARK: - R4: "In testing" stays above the lists

@Suite struct InTestingPillTests {
    @Test func listsShowingLiveDataKeepTheirInTestingPills() {
        let linked = listContext(.live(linked: true, served: everything))
        #expect(linked.inTesting(ShellFeature.recentsList) == [.callHistory, .placeCalls])
        #expect(linked.inTesting(ShellFeature.contactsList) == [.contacts])
        #expect(linked.inTesting(ShellFeature.messagesList) == [.readMessages, .sendTexts])
        // Only what is served: history without placing calls.
        let historyOnly = listContext(.live(linked: true, served: [.callLogSync]))
        #expect(historyOnly.inTesting(ShellFeature.recentsList) == [.callHistory])
    }

    @Test func noPillWhereTheListShowsAReasonOrSampleData() {
        for features in [FeatureContext.live(linked: false, served: everything), .live(linked: true, served: nil),
                         .live(linked: true, served: []), .sample] {
            let ctx = listContext(features)
            #expect(ctx.inTesting(ShellFeature.recentsList + ShellFeature.contactsList + ShellFeature.messagesList).isEmpty)
        }
    }

    @Test func theRecentsFootnoteSaysCallsAreInTesting() throws {
        let en = try shellText("en")
        #expect(en(.recentsNote).contains("in testing"))
        #expect(en(.recentsNote).contains("For now you talk on the Android phone"))
        for lang in shellLanguages where lang != "en" {
            #expect(try shellText(lang)(.recentsNote) != en(.recentsNote), "\(lang)")
        }
    }
}

// MARK: - R3: a call that fails after it was handed over

@Suite struct PlacedCallWatchTests {
    private let dialling = LiveCallProgress(lastIssue: nil, dialing: true, callBound: false)

    @Test func aFailureOnceCallKitStartsTheCallIsToldOnce() {
        var watch = PlacedCallWatch()
        watch.started(handedOver: true, now: dialling)
        #expect(watch.waiting)
        #expect(watch.changed(dialling) == nil)
        let failed = LiveCallProgress(lastIssue: .simUnavailable, dialing: false, callBound: false)
        #expect(watch.changed(failed) == .simUnavailable)
        #expect(watch.changed(failed) == nil) // once
        #expect(!watch.waiting)
    }

    @Test func aRefusalAtOnceWasToldAlreadyAndIsNotWatched() {
        var watch = PlacedCallWatch()
        watch.started(handedOver: true, now: LiveCallProgress(lastIssue: .notConnected, dialing: false, callBound: false))
        #expect(!watch.waiting)
        #expect(watch.changed(LiveCallProgress(lastIssue: .notConnected, dialing: false, callBound: false)) == nil)
    }

    @Test func aCallThatGoesThroughOrIsCancelledEndsTheWatchQuietly() {
        var watch = PlacedCallWatch()
        watch.started(handedOver: true, now: dialling)
        #expect(watch.changed(LiveCallProgress(lastIssue: nil, dialing: false, callBound: true)) == nil)
        #expect(!watch.waiting)
        // A later issue (a key pressed during the call) is not the call's.
        #expect(watch.changed(LiveCallProgress(lastIssue: .invalidDigit, dialing: false, callBound: true)) == nil)

        var cancelled = PlacedCallWatch()
        cancelled.started(handedOver: true, now: dialling)
        #expect(cancelled.changed(LiveCallProgress(lastIssue: nil, dialing: false, callBound: false)) == nil)
        #expect(!cancelled.waiting)
    }

    // R2-IOS-1: the Android phone refuses or fails the call once `call_dial` is out. `lastIssue` stays nil (only the
    // operation's phase says why), the plan ends the dial and the call screen closes: the note gives that reason.
    @Test func aRefusalAfterTheRequestWentOutIsToldFromTheDialOperation() {
        let earlier = Data([0x01])
        let mine = Data([0x02])
        var watch = PlacedCallWatch()
        let before = LiveCallProgress(lastIssue: nil, dialing: false, callBound: false,
                                      dial: DialOperationState(id: earlier, issue: .busy))
        let sent = LiveCallProgress(lastIssue: nil, dialing: true, callBound: false,
                                    dial: DialOperationState(id: mine, issue: nil))
        watch.started(handedOver: true, now: sent, earlierDial: before.dial?.id)
        #expect(watch.waiting)
        #expect(watch.changed(sent) == nil)
        // Refused while the call screen still says "calling": nothing yet, the dial has not ended.
        let refusedStillDialling = LiveCallProgress(lastIssue: nil, dialing: true, callBound: false,
                                                    dial: DialOperationState(id: mine, issue: .emergencyNumberRefused))
        #expect(watch.changed(refusedStillDialling) == nil)
        let ended = LiveCallProgress(lastIssue: nil, dialing: false, callBound: false,
                                     dial: DialOperationState(id: mine, issue: .emergencyNumberRefused))
        #expect(watch.changed(ended) == .emergencyNumberRefused)
        #expect(watch.changed(ended) == nil) // once
        #expect(!watch.waiting)

        // No answer before this iPhone's deadline (the dial's watchdog) is told as well.
        var late = PlacedCallWatch()
        late.started(handedOver: true, now: sent, earlierDial: earlier)
        #expect(late.changed(LiveCallProgress(lastIssue: nil, dialing: false, callBound: false,
                                              dial: DialOperationState(id: mine, issue: .noAnswer))) == .noAnswer)
    }

    // A cancel on the call screen ends the dial while its operation is still under way: no note. Nor does an earlier
    // call's refusal belong to a call that never got an operation of its own (CallKit's start never ran).
    @Test func aCancelOrAnEarlierCallsRefusalEndsTheWatchQuietly() {
        let earlier = Data([0x01])
        let mine = Data([0x02])
        var cancelled = PlacedCallWatch()
        cancelled.started(handedOver: true, now: LiveCallProgress(lastIssue: nil, dialing: true, callBound: false,
                                                                 dial: DialOperationState(id: mine, issue: nil)),
                          earlierDial: earlier)
        #expect(cancelled.changed(LiveCallProgress(lastIssue: nil, dialing: false, callBound: false,
                                                   dial: DialOperationState(id: mine, issue: nil))) == nil)
        #expect(!cancelled.waiting)

        var noOperation = PlacedCallWatch()
        let old = DialOperationState(id: earlier, issue: .busy)
        noOperation.started(handedOver: true, now: LiveCallProgress(lastIssue: nil, dialing: true, callBound: false, dial: old),
                            earlierDial: earlier)
        #expect(noOperation.changed(LiveCallProgress(lastIssue: nil, dialing: false, callBound: false, dial: old)) == nil)
        #expect(!noOperation.waiting)

        // A call that went through: a later refusal of its operation is not told.
        var bound = PlacedCallWatch()
        bound.started(handedOver: true, now: LiveCallProgress(lastIssue: nil, dialing: true, callBound: false,
                                                             dial: DialOperationState(id: mine, issue: nil)),
                      earlierDial: earlier)
        #expect(bound.changed(LiveCallProgress(lastIssue: nil, dialing: false, callBound: true,
                                               dial: DialOperationState(id: mine, issue: nil))) == nil)
        #expect(bound.changed(LiveCallProgress(lastIssue: nil, dialing: false, callBound: false,
                                               dial: DialOperationState(id: mine, issue: .failed))) == nil)
    }

    @Test func theSamplePhoneAndEmergencyNumbersAreNeverWatched() {
        var watch = PlacedCallWatch()
        watch.started(handedOver: false, now: dialling) // the sample phone's "nothing was made", an emergency number
        #expect(!watch.waiting)
        watch.started(handedOver: true, now: nil) // no live phone
        #expect(!watch.waiting)
    }
}

// MARK: - R7: the keypad fits at every text size

@Suite struct KeypadSizeTests {
    @Test func keysAreCappedSoThreeAndTheirGapsFitTheWidth() {
        let width = 353.0 // a 393-pt iPhone less two 20-pt margins
        #expect(KeypadPresenter.keySize(scaled: 76, width: width, gap: 24) == 76)
        for (scaled, gap) in [(107.0, 12.0), (116.0, 12.0), (134.0, 12.0), (134.0, 24.0)] {
            let size = KeypadPresenter.keySize(scaled: scaled, width: width, gap: gap)
            #expect(3 * size + 2 * gap <= width + 0.000_1, "scaled \(scaled), gap \(gap): \(size)")
            #expect(size >= ShellTokens.Size.touchMinIOS)
        }
        #expect(KeypadPresenter.keySize(scaled: 134, width: 0, gap: 12) == 134) // not measured yet
        #expect(KeypadPresenter.keySize(scaled: 76, width: 100, gap: 24) == ShellTokens.Size.touchMinIOS)
    }
}

// MARK: - R8: an empty composer keeps the layout's direction

@Suite struct TypingDirectionTests {
    @Test func theFirstLetterDecidesAndNoLetterLeavesItToTheLayout() {
        #expect(ThreadPresenter.typingRightToLeft("") == nil)
        #expect(ThreadPresenter.typingRightToLeft("  123 ۴۵ ٦٧ +!") == nil)
        #expect(ThreadPresenter.typingRightToLeft("سلام") == true)
        #expect(ThreadPresenter.typingRightToLeft("12 مرحبا hello") == true)
        #expect(ThreadPresenter.typingRightToLeft("Hi سلام") == false)
        #expect(ThreadPresenter.typingRightToLeft("你好") == false)
    }
}
