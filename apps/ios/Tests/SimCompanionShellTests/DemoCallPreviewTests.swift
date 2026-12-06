// Host tests of the in-app sample call preview (step U11; D17-UI-PLAN.md section 8, "Sample call preview";
// COPY-RULES.md sections 5 and 6): it shows the sample phone's made-up caller (a fictional number in its left-to-right
// isolate, the SIM it comes in on, flagged as sample), its buttons do nothing and say so without touching the sample
// phone's store, it is refused while a live call exists, it names no CallKit, sound or live path, and its words say
// what it is (made-up, nothing rings, no call is made, you talk on the Android phone) in all seven languages.

import Foundation
import SimCompanionPhone
import SimCompanionProtocol
import SimCompanionShell
import Testing

private let now: UInt64 = 1_800_000_000_000
private let languages = ["en", "ar", "zh-Hans", "id", "fa", "tr", "ur"]
private let previewKeys: [ShellKey] = [.sampleCallOpen, .sampleCallOpenDetail, .sampleCallTitle, .sampleCallNote,
                                       .sampleCallAnswer, .sampleCallDecline]

private func walk(_ value: Any, depth: Int) -> [String] {
    var out = [String(reflecting: type(of: value))]
    guard depth > 0 else { return out }
    for c in Mirror(reflecting: value).children { out += walk(c.value, depth: depth - 1) }
    return out
}

@MainActor @Suite struct DemoCallPreviewTests {
    private func source() throws -> DemoShellSource { DemoShellSource(nowMs: now, text: try shellText("en")) }

    private func preview(_ src: DemoShellSource, region: String? = "US") throws -> DemoCallPreview {
        guard case .show(let p) = src.callPreview(region: region, liveCallShown: false) else {
            throw PreviewRefused()
        }
        return p
    }

    private struct PreviewRefused: Error {}

    @Test func showsTheMadeUpCallerOnlyAsSample() throws {
        let src = try source()
        let en = try shellText("en")
        let p = try preview(src)
        let call = src.dataset.sampleCall
        #expect(DemoDataset.isFictional(call.number))
        // The caller is one of the sample phone's contacts: the name as written, the number under it in its isolate.
        #expect(p.title == .name(en(.demoContactE)) && call.name == en(.demoContactE))
        let number = try #require(p.number)
        #expect(number == PhoneFormat.display(call.number, region: "US"))
        #expect(number.first == PhoneFormat.lri && number.last == PhoneFormat.pdi)
        // Two SIMs in the sample phone: the call says which one it comes in on.
        #expect(src.dataset.deviceStatus.sims.count == 2)
        #expect(p.sim == .label(en(.demoSimPersonal)))
        #expect(p.initials == ContactsPresenter.initials(call.name) && !p.initials.isEmpty)
        #expect(p.avatarTile == ContactsPresenter.avatarTile(call.name))
        #expect(p.state == .callTypeIncoming && p.note == .sampleCallNote && p.audioNote == .reasonCallAudio)
        #expect(p.isSample)
        #expect(p.controls == [.decline, .answer])
        // The same data gives the same preview.
        #expect(try preview(try source()) == p)
    }

    @Test func itsButtonsDoNothingAndSaySo() throws {
        let src = try source()
        let p = try preview(src)
        let before = (src.store.conversations, src.store.recents, src.store.contactList)
        for control in DemoCallControl.allCases {
            let outcome = p.tap(control)
            #expect(outcome == .sampleNothingDone(.sampleNoCall), "\(control)")
            #expect(ActionNotice.of(outcome, lastIssue: nil)?.text == .sampleNoCall, "\(control)")
        }
        #expect(src.store.conversations == before.0 && src.store.recents == before.1 && src.store.contactList == before.2)
        #expect(src.store.outgoing.isEmpty)
    }

    @Test func refusedWhileALiveCallExists() throws {
        let src = try source()
        #expect(src.callPreview(region: nil, liveCallShown: true) == .refused(.samplePreviewDuringCall))
        // A live call on screen, or one being dialled, refuses it; none lets it open.
        let shown = LiveCallRule.liveCallShown(screenCall: false, dialing: true)
        #expect(src.callPreview(region: nil, liveCallShown: shown) == .refused(.samplePreviewDuringCall))
        if case .show = src.callPreview(region: nil, liveCallShown: false) {} else {
            Issue.record("refused without a live call")
        }
        #expect(ActionNotice.of(.unavailable(.samplePreviewDuringCall), lastIssue: nil)?.text == .samplePreviewDuringCall)
    }

    @Test func itNamesNoCallKitSoundOrLivePath() throws {
        let p = try preview(try source())
        let names = walk(p, depth: 4)
        for forbidden in ["CommandClient", "PhoneCenter", "CallController", "LocalNotifier", "LinkSessionModel",
                          "CompanionLinkService", "CXProvider", "CXCallController", "AVAudioSession", "AVAudioPlayer",
                          "UNUserNotificationCenter"] {
            #expect(!names.contains { $0.contains(forbidden) }, "\(forbidden)")
        }
    }

    @Test func itsWordsSayWhatItIsInEveryLanguage() throws {
        let en = try shellText("en")
        #expect(en(.sampleCallNote).contains("made-up"))
        #expect(en(.sampleCallNote).contains("Nothing rings") && en(.sampleCallNote).contains("no call is made"))
        #expect(en(.sampleCallOpenDetail).contains("no call is made"))
        #expect(en(.reasonCallAudio) == "For now you talk on the Android phone.")
        // Call audio on this iPhone stays "Not yet" in the sample phone too (G2-MEDIA is open).
        #expect(ShellFeature.callAudioOnIPhone.availability(.sample) == .notYet)
        for lang in languages {
            let text = try shellText(lang)
            for key in previewKeys + [.reasonCallAudio] {
                let value = text(key)
                #expect(value != key.rawValue && !value.isEmpty, "\(lang) \(key)")
                #expect(!value.contains { $0.isNumber }, "\(lang) \(key): no digits")
            }
            // The buttons and the titles are words of their own, never the same text twice.
            #expect(Set(previewKeys.map(text)).count == previewKeys.count, "\(lang)")
        }
    }

    @Test func controlsHaveTheirOwnWordsSymbolsAndTiles() {
        let controls = DemoCallControl.allCases
        #expect(Set(controls.map(\.title)).count == controls.count)
        #expect(Set(controls.map(\.symbol)).count == controls.count)
        #expect(controls.allSatisfy { !$0.symbol.hasSuffix(".left") && !$0.symbol.hasSuffix(".right") })
        #expect(DemoCallControl.decline.tile == ShellTokens.Tile.alerts && DemoCallControl.answer.tile == ShellTokens.Tile.calls)
    }
}
