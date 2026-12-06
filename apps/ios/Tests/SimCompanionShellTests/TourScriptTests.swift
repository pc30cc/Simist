// Host tests of the guided tour's script: about ten unique steps over the tabs, the keypad button, the link banner, the
// Android phone card, copied data and help; every text a Shell table key, every tour key used; Skip / Next / Done; the
// "seen" flag is not a launch argument; and its English text (en.lproj/Shell.strings) claims nothing the copy rules
// forbid and keeps "in testing" on every step about calls, call history, contacts and texts.

import SimCompanionShell
import Testing

@Suite struct TourScriptTests {
    @Test func theStepsAreUniqueAndAboutTen() {
        let steps = TourScript.steps
        #expect(steps.count == 10)
        #expect(Set(steps.map(\.id)).count == steps.count)
        #expect(Set(steps.map(\.title)).count == steps.count)
        #expect(Set(steps.map(\.body)).count == steps.count)
        let anchors = steps.compactMap(\.anchor)
        #expect(Set(anchors).count == anchors.count)
        #expect(steps.first?.anchor == nil) // the opening card has no spotlight
        #expect(steps.filter { $0.anchor == nil }.count == 1)
    }

    @Test func everyKeyIsInTheRegistryAndEveryTourKeyIsUsed() {
        let keys = TourScript.keys
        #expect(keys.allSatisfy { $0.rawValue.hasPrefix("tour.") })
        #expect(Set(keys).count == keys.count)
        #expect(Set(keys) == Set(ShellKey.allCases.filter { $0.rawValue.hasPrefix("tour.") }))
        #expect(keys.allSatisfy { ShellKey(rawValue: $0.rawValue) == $0 })
        #expect(TourScript.progress.placeholders == ["%1$lld", "%2$lld"])
        for s in TourScript.steps {
            #expect(s.title.placeholders.isEmpty && s.body.placeholders.isEmpty, "\(s.id)")
        }
    }

    @Test func itCoversTheTabsKeypadBannerCardCopiedDataAndHelp() {
        #expect(Set(TourScript.steps.compactMap(\.anchor)) == Set(TourAnchor.allCases))
        let tabAnchors: [TourAnchor: ShellTab] = [.callsTab: .calls, .contactsTab: .contacts, .messagesTab: .messages,
                                                  .settingsTab: .settings]
        for s in TourScript.steps {
            if let a = s.anchor, let tab = tabAnchors[a] { #expect(s.tab == tab, "\(a)") }
            if [.androidPhoneCard, .copiedData, .help].contains(s.anchor) { #expect(s.tab == .settings, "\(s.id)") }
            if s.anchor == .keypadButton { #expect(s.tab.showsKeypadButton) }
        }
        #expect(TourAnchor.allCases.filter(\.mayBeHidden) == [.linkBanner])
    }

    @Test func nextRunsToDoneAndSkipEnds() {
        var p = TourProgress()
        #expect(p.index == 0 && p.step == TourScript.steps[0])
        #expect(p.forward == .tourNext && p.position?.number == 1 && p.position?.of == 10)
        p.back()
        #expect(p.index == 0)
        for i in 1..<TourScript.steps.count {
            p.advance()
            #expect(p.index == i)
        }
        #expect(p.isLast && p.forward == .tourDone && p.position?.number == 10)
        p.advance()
        #expect(p.index == nil && p.step == nil && p.forward == nil && p.position == nil)
        p.advance()
        #expect(p.index == nil)
        var q = TourProgress()
        q.advance()
        q.back()
        #expect(q.index == 0)
        q.advance()
        q.skip()
        #expect(q.index == nil)
    }

    @Test func theSeenFlagIsNotALaunchArgument() {
        let k = TourScript.seenDefaultsKey
        #expect(!k.isEmpty && !k.hasPrefix("sc_"))
        #expect(!AppSurface.developmentKeys.contains(k) && k != AppSurface.uiKey && k != AppSurface.sampleKey)
    }

    @Test func theTabsAreFourWithTheKeypadInCallsAndContacts() {
        #expect(ShellTab.allCases == [.calls, .contacts, .messages, .settings])
        #expect(Set(ShellTab.allCases.map(\.title)).count == 4)
        #expect(ShellTab.allCases.filter(\.showsKeypadButton) == [.calls, .contacts])
        #expect(ShellTab.allCases.map(\.symbol) == ["phone.fill", "person.2.fill", "message.fill", "gearshape.fill"])
    }

    @Test func theTourClaimsNothingUnverified() throws {
        let intents = try shellStrings("en")
        let forbidden = ["full calling", "hd", "crystal", "encrypted", "secure", "talk on your iphone", "talk on this iphone",
                         "works", "coming soon", "gateway", "lk1", "noise", "l2cap", "gatt"]
        for k in TourScript.keys {
            let text = try #require(intents[k.rawValue], "\(k.rawValue) has no English text").lowercased()
            #expect(!text.isEmpty)
            for f in forbidden {
                let words = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" }).map(String.init)
                let hit = f.contains(" ") ? text.contains(f) : words.contains(f)
                #expect(!hit, "\(k.rawValue): \(f)")
            }
        }
        // The keypad step says where the call goes and where you talk.
        let keypad = try #require(intents[ShellKey.tourKeypadBody.rawValue])
        #expect(keypad.contains("Android phone's SIM") && keypad.contains("you talk on the Android phone"))
        // Calls, call history, contacts and texts have not run on a phone with a SIM: their steps keep "in testing"
        // (COPY-RULES.md sections 3 and 5), so the label cannot be dropped to make the tour look finished.
        for k in [ShellKey.tourCallsBody, .tourKeypadBody, .tourContactsBody, .tourMessagesBody] {
            let text = try #require(intents[k.rawValue]).lowercased()
            #expect(text.contains("in testing"), "\(k.rawValue)")
        }
        #expect(try #require(intents[ShellKey.tourKeypadBody.rawValue]).contains("Placing calls is in testing."))
        // Copies live in this app's memory only, but message notifications carry the text (LocalNotifier) and outlive
        // the app: the copied-data step says so and speaks for this app, not the whole iPhone (review U4-R3).
        let copied = try #require(intents[ShellKey.tourCopiedDataBody.rawValue])
        #expect(copied.contains("Message notifications stay on this iPhone after the app closes."))
        #expect(!copied.contains("What this iPhone holds"))
    }
}
