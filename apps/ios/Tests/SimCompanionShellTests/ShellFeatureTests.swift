// Host tests of feature availability and the "What works today" table: real data only when the Android phone's
// catalogue serves the feature; no status yet is its own state; call audio on this iPhone is never available while
// G2-MEDIA is open; the sample phone never makes an unbuilt feature available; left-out features are not listed.

import SimCompanionProtocol
import SimCompanionShell
import Testing

private let catalogue: [SCv1_CatalogueFeature] = SCv1_CatalogueFeature.allCases.filter { $0 != .unspecified }
private let everything = Set(catalogue)
/// What today's phones send: no SIM, nothing served.
private let today = FeatureContext.live(linked: true, served: [])

private let built: [ShellFeature] = [.readMessages, .sendTexts, .callHistory, .contacts, .placeCalls, .answerAndEndCalls]
private let leftOut: [ShellFeature] = [.hotspot, .photosAndFiles, .appleWatch, .liveActivity, .ringAndroidPhone, .editContacts,
                                       .deleteMessages]

@Suite struct ShellFeatureTests {
    @Test func callAudioOnThisIPhoneIsNeverAvailable() {
        let contexts: [FeatureContext] = [.sample, today, .live(linked: true, served: everything), .live(linked: true, served: nil),
                                          .live(linked: false, served: everything)]
        for c in contexts {
            #expect(ShellFeature.callAudioOnIPhone.availability(c) == .notYet, "\(c)")
        }
        #expect(ShellFeature.callAudioOnIPhone.isListedInUI)
        #expect(ShellFeature.callAudioOnIPhone.catalogueFeature == nil)
        #expect(ShellFeature.callAudioOnIPhone.reason(.notYet) == .reasonCallAudio)
    }

    @Test func ussdIsUnavailableUnlessServed() {
        #expect(ShellFeature.ussdCodes.availability(today) == .notYet)
        #expect(ShellFeature.ussdCodes.availability(.live(linked: true, served: everything.subtracting([.ussd]))) == .notYet)
        #expect(ShellFeature.ussdCodes.availability(.live(linked: true, served: [.ussd])) == .inTesting)
        #expect(ShellFeature.ussdCodes.availability(.sample) == .notYet)
        #expect(ShellFeature.ussdCodes.reason(.notYet) == .reasonUssdNotOffered)
    }

    @Test func nothingServedIsNotSharedEverywhere() {
        for f in built {
            #expect(f.availability(today) == .notShared, "\(f)")
            #expect(f.reason(.notShared) != nil)
        }
        #expect(ShellFeature.answerAndEndCalls.reason(.notShared) == .reasonNotSharedDefaultPhoneApp)
        #expect(ShellFeature.readMessages.reason(.notShared) == .reasonNotSharedAllow)
        for f in ShellFeature.allCases {
            #expect(!f.availability(today).showsData, "\(f)")
        }
    }

    @Test func noStatusYetIsCheckingNotNotShared() {
        let noStatus = FeatureContext.live(linked: true, served: nil)
        for f in built + [.ussdCodes] {
            #expect(f.availability(noStatus) == .checking, "\(f)")
        }
        #expect(FeatureAvailability.checking.pill == .pillChecking)
        #expect(FeatureAvailability.checking.pill != FeatureAvailability.notShared.pill)
    }

    @Test func notLinkedComesBeforeTheStatus() {
        for served in [nil, Set<SCv1_CatalogueFeature>(), everything] {
            for f in built + [.ussdCodes] {
                #expect(f.availability(.live(linked: false, served: served)) == .notLinked, "\(f)")
            }
        }
        #expect(ShellFeature.contacts.reason(.notLinked) == .reasonNotLinked)
    }

    @Test func eachCatalogueFeatureUnlocksOnlyItsOwnFeature() {
        for cf in catalogue {
            let unlocked = Set(ShellFeature.allCases.filter { $0.availability(.live(linked: true, served: [cf])) == .inTesting })
            let own = Set(ShellFeature.allCases.filter { $0.catalogueFeature == cf })
            #expect(unlocked == own, "\(cf)")
            #expect(own.count <= 1, "\(cf)")
        }
        // Each listed, built feature has exactly one catalogue feature, and no two share one.
        let mapped = ShellFeature.allCases.compactMap(\.catalogueFeature)
        #expect(Set(mapped).count == mapped.count)
        // SMS_MODIFY is never served and unlocks nothing; events and L2CAP are not features of their own here.
        for cf in [SCv1_CatalogueFeature.smsModify, .smsEvents, .callEvents, .l2Cap] {
            #expect(!mapped.contains(cf))
        }
        // With everything served, the built features and USSD are usable; the rest are not.
        for f in ShellFeature.allCases {
            let a = f.availability(.live(linked: true, served: everything))
            #expect(a == .inTesting ? (built + [.ussdCodes]).contains(f) : !(built + [.ussdCodes]).contains(f), "\(f)")
        }
    }

    @Test func theSamplePhoneNeverMakesAnUnbuiltFeatureAvailable() {
        for f in ShellFeature.allCases {
            let a = f.availability(.sample)
            if built.contains(f) {
                #expect(a == .sample, "\(f)")
            } else {
                #expect(a == .notYet || a == .leftOut, "\(f)")
                #expect(!a.showsData)
            }
        }
    }

    @Test func leftOutFeaturesAreNotListed() {
        for f in leftOut {
            #expect(!f.isListedInUI)
            #expect(f.title == nil)
            #expect(f.catalogueFeature == nil)
            for c in [FeatureContext.sample, today, .live(linked: true, served: everything)] {
                #expect(f.availability(c) == .leftOut)
            }
        }
        let listed = ShellFeature.allCases.filter(\.isListedInUI)
        #expect(Set(listed).isDisjoint(with: leftOut))
        #expect(listed.count + leftOut.count == ShellFeature.allCases.count)
        for f in listed { #expect(f.title != nil, "\(f)") }
        #expect(FeatureAvailability.leftOut.pill == nil)
    }

    @Test func settingsShowsOnlyThreeNotYetRows() {
        #expect(ShellFeature.settingsNotYet == [.callAudioOnIPhone, .chooseWhatToCopy, .privateMessagePreviews])
        for f in ShellFeature.settingsNotYet {
            #expect(f.availability(.live(linked: true, served: everything)) == .notYet)
            #expect(f.reason(.notYet) != nil, "every Not yet has a reason")
        }
        #expect(ShellFeature.shareStep == [.readMessages, .callHistory, .contacts])
        for f in ShellFeature.readyList { #expect(f.isListedInUI) }
    }

    @Test func pillsAreAWordWithATone() {
        #expect(FeatureAvailability.inTesting.pill == .pillInTesting)
        #expect(FeatureAvailability.notYet.pill == .pillNotYet)
        #expect(FeatureAvailability.notShared.pill == .pillNotShared)
        #expect(FeatureAvailability.notLinked.pill == .statusNotLinked)
        #expect(FeatureAvailability.sample.pill == .pillSample)
        for a in FeatureAvailability.allCases where a != .leftOut { #expect(a.pill != nil) }
        #expect(FeatureAvailability.allCases.filter(\.showsData) == [.inTesting, .sample])
    }
}

@Suite struct ReleaseFactsTests {
    @Test func theTableIsPinned() {
        let rows = ReleaseFacts.today.map { "\($0.item.rawValue)=\($0.status.rawValue)" }
        #expect(rows == [
            "linkWhileOpen=works",
            "linkInBackground=inTesting",
            "messagesHistoryContacts=inTesting",
            "calls=inTesting",
            "callAudioOnIPhone=notYet",
            "ussdCodes=notYet",
        ])
        #expect(ReleaseFacts.today.map(\.item) == ReleaseItem.allCases)
    }

    @Test func onlyPairingAndTheOpenAppLinkWork() {
        #expect(ReleaseFacts.today.filter { $0.status == .works }.map(\.item) == [.linkWhileOpen])
        // The two link rows, word for word by their keys (their English values are pinned with the table, U4).
        #expect(ReleaseFacts.today[0].title == .whatWorksLinkWhileOpen)
        #expect(ReleaseFacts.today[0].title.rawValue == "whatworks.link_while_open")
        #expect(ReleaseFacts.today[1].title == .whatWorksLinkInBackground)
        #expect(ReleaseFacts.today[1].title.rawValue == "whatworks.link_in_background")
        #expect(ReleaseFacts.status(of: .linkInBackground) == .inTesting)
        #expect(ReleaseFacts.status(of: .messagesHistoryContacts) == .inTesting)
        #expect(ReleaseFacts.status(of: .calls) == .inTesting)
    }

    @Test func callAudioAndUssdAreNotYetWithAReason() {
        #expect(ReleaseFacts.status(of: .callAudioOnIPhone) == .notYet)
        #expect(ReleaseFacts.status(of: .ussdCodes) == .notYet)
        for f in ReleaseFacts.today where f.status == .notYet { #expect(f.note != nil, "\(f.item)") }
        // The calls row says where the call goes and where you talk.
        #expect(ReleaseFacts.today[3].note == .whatWorksCallsNote)
        // The table and the feature decision agree on call audio.
        #expect(ShellFeature.callAudioOnIPhone.availability(.live(linked: true, served: everything)) == .notYet)
    }

    @Test func pillsHaveTheirOwnWordsAndTones() {
        #expect(ReleaseStatus.works.pill == .pillWorks)
        #expect(ReleaseStatus.inTesting.pill == .pillInTesting)
        #expect(ReleaseStatus.notYet.pill == .pillNotYet)
        #expect(Set(ReleaseStatus.allCases.map(\.tone)).count == 3)
        #expect(Set(ReleaseFacts.today.map(\.title)).count == ReleaseFacts.today.count)
    }
}
