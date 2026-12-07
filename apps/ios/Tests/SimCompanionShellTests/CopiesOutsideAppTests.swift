// Host tests of `CopiesOutsideApp` (reviews SEC-R2-1, HC2-1, HC2-3; CopiedData.swift): while one of main's D22
// switches keeps copies outside this app (calls in the Phone app's Recents, the Android phone's contacts as a list in
// the Contacts app), Copied data, the share step and the guided tour never say "only in this app's memory" without
// "apart from", and list those copies; the delete and forget confirmations say that Recents stay and that the
// Contacts app's list goes with its switch turned off. The sample phone has none.

import Foundation
import SimCompanionShell
import Testing

@Suite struct CopiesOutsideAppTests {
    private let calls = CopiesOutsideApp(callsInPhoneApp: true, contactsInContactsApp: false)
    private let contacts = CopiesOutsideApp(callsInPhoneApp: false, contactsInContactsApp: true)
    private let both = CopiesOutsideApp(callsInPhoneApp: true, contactsInContactsApp: true)

    @Test func withNoSwitchOnTheTextsAreTheMemoryOnlyOnes() {
        let none = CopiesOutsideApp.none
        #expect(!none.any)
        #expect(none.copiedNote == [.copiedNote])
        #expect(none.shareNote == [.shareNote])
        #expect(none.tourCopiedDataBody == .tourCopiedDataBody)
        #expect(none.deleteMessage == [.copiedDeleteMessage])
        #expect(none.forgetMessage == [.forgetMessage])
    }

    @Test func eachSwitchAddsItsLineAndQualifiesTheMemoryNote() {
        #expect(calls.any && contacts.any && both.any)
        #expect(calls.copiedNote == [.copiedNoteOutside, .outsideCalls])
        #expect(contacts.copiedNote == [.copiedNoteOutside, .outsideContacts])
        #expect(both.copiedNote == [.copiedNoteOutside, .outsideCalls, .outsideContacts])
        #expect(calls.shareNote == [.shareNoteOutside, .outsideCalls])
        #expect(both.shareNote == [.shareNoteOutside, .outsideCalls, .outsideContacts])
        for outside in [calls, contacts, both] {
            #expect(outside.tourCopiedDataBody == .tourCopiedDataBodyOutside)
        }
    }

    @Test func theConfirmationsSayWhatStaysAndWhatGoes() {
        #expect(calls.deleteMessage == [.copiedDeleteMessage, .outsideCallsStay])
        #expect(contacts.deleteMessage == [.copiedDeleteMessage, .outsideContactsRemoved])
        #expect(both.deleteMessage == [.copiedDeleteMessage, .outsideCallsStay, .outsideContactsRemoved])
        #expect(calls.forgetMessage == [.forgetMessage, .outsideCallsStay])
        #expect(contacts.forgetMessage == [.forgetMessage, .outsideContactsRemoved])
        #expect(both.forgetMessage == [.forgetMessage, .outsideCallsStay, .outsideContactsRemoved])
    }

    @Test func theEnglishNeverClaimsMemoryOnlyWhileASwitchIsOn() throws {
        let en = try shellStrings("en")
        func text(_ k: ShellKey) throws -> String { try #require(en[k.rawValue], "\(k.rawValue)") }
        for outside in [calls, contacts, both] {
            let shown = try (outside.copiedNote + outside.shareNote + [outside.tourCopiedDataBody]).map(text)
            for t in shown where t.contains("memory") {
                #expect(t.contains("Apart from"), "\(t)")
            }
            // Message notifications still outlive the app, whatever the switches.
            #expect(try text(outside.copiedNote[0]).contains("Message notifications stay on this iPhone after the app closes."))
            #expect(try text(outside.tourCopiedDataBody).contains("Message notifications stay on this iPhone after the app closes."))
        }
        // Recents outlive Delete copies and Forget (PRIVACY_DATA_MAP C16); the Contacts app's list does not (C23), and
        // its switch is off afterwards, which nothing in the shell turns on again.
        let callsLine = try text(.outsideCalls)
        #expect(callsLine.contains("Phone app's Recents") && callsLine.contains("until you delete them in the Phone app"))
        #expect(callsLine.contains("delete copies") && callsLine.contains("forget your Android phone"))
        #expect(try text(.outsideCallsStay).contains("stay there"))
        let contactsLine = try text(.outsideContacts)
        #expect(contactsLine.contains("Contacts app") && contactsLine.contains("apps with access to your contacts can read"))
        let removed = try text(.outsideContactsRemoved)
        #expect(removed.contains("removed") && removed.contains("switch is turned off"))
        #expect(removed.contains("does not come back by itself"))
    }

    @Test func theTourShowsTheQualifiedTextOnlyOnTheCopiedDataStep() {
        for step in TourScript.steps {
            #expect(TourScript.body(step, outside: .none) == step.body)
            let expected: ShellKey = step.body == .tourCopiedDataBody ? .tourCopiedDataBodyOutside : step.body
            for outside in [calls, contacts, both] {
                #expect(TourScript.body(step, outside: outside) == expected, "\(step.id)")
            }
        }
        #expect(TourScript.steps.contains { $0.body == .tourCopiedDataBody })
    }

    @MainActor @Test func theSamplePhoneHasNone() throws {
        let src = DemoShellSource(nowMs: 1_800_000_000_000, text: try shellText("en"))
        #expect(src.copiesOutsideApp == .none)
    }
}
