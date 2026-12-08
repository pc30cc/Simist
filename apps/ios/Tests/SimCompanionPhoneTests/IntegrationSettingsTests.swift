// Host tests of the D22 call switches (ADR-0010 Recommendation A; PRIVACY_DATA_MAP C3). Synthetic values only.

import Foundation
import SimCompanionPhone
import Testing

@Suite struct IntegrationSettingsTests {
    @Test func bothSwitchesAreOffUntilThePersonTurnsThemOn() {
        let s = IntegrationSettings(store: MemoryKeyValueStore())
        #expect(!s.systemCallScreen)
        #expect(!s.phoneRecents)
        #expect(!s.callsFromPhoneApp)
        #expect(!s.setupAnswered)
        #expect(s.setupOffersSwitches)
        #expect(s.callKitPolicy(mediaRoute: false) == .off)
    }

    @Test func theLegacyValueIsRemovedAndNeverCountsAsConsent() {
        let store = MemoryKeyValueStore([IntegrationSettings.legacyPhoneRecentsKey: true])
        let s = IntegrationSettings(store: store)
        #expect(!s.systemCallScreen, "the old Recents value turns nothing on")
        #expect(!s.phoneRecents)
        #expect(s.removeLegacyValues())
        #expect(store.object(forKey: IntegrationSettings.legacyPhoneRecentsKey) == nil)
        #expect(!s.removeLegacyValues(), "removed once")
        #expect(store.values.isEmpty, "nothing else written")
        // A stored "false" goes the same way.
        let other = MemoryKeyValueStore([IntegrationSettings.legacyPhoneRecentsKey: false])
        #expect(IntegrationSettings(store: other).removeLegacyValues())
        #expect(other.values.isEmpty)
    }

    @Test func theKeysAreNewAndDistinct() {
        let keys = [IntegrationSettings.systemCallScreenKey, IntegrationSettings.phoneRecentsKey,
                    IntegrationSettings.setupAnsweredKey, IntegrationSettings.legacyPhoneRecentsKey,
                    IntegrationSettings.lockScreenReplyKey, IntegrationSettings.contactsProviderKey,
                    IntegrationSettings.contactsProviderDisablePendingKey, IntegrationSettings.contactNamesKey]
        #expect(Set(keys).count == keys.count)
        #expect(IntegrationSettings.legacyPhoneRecentsKey == "callsInPhoneRecents")
    }

    @Test func namesFromThisIPhonesContactsAreOffUntilThePersonTurnsThemOn() {
        let store = MemoryKeyValueStore()
        let s = IntegrationSettings(store: store)
        #expect(!s.contactNames)
        s.contactNames = true
        #expect(s.contactNames)
        #expect(store.values.count == 1, "one Bool, under its own key")
        #expect(store.object(forKey: IntegrationSettings.contactNamesKey) as? Bool == true)
        s.contactNames = false
        #expect(!s.contactNames)
        // Anything but a stored Bool reads as off.
        #expect(!IntegrationSettings(store: MemoryKeyValueStore([IntegrationSettings.contactNamesKey: "yes"])).contactNames)
        #expect(!IntegrationSettings(store: MemoryKeyValueStore([IntegrationSettings.contactNamesKey: 1])).contactNames)
        // The other switches are untouched.
        s.contactNames = true
        #expect(!s.systemCallScreen && !s.contactsProvider && !s.lockScreenReply)
    }

    @Test func switchTwoWorksOnlyWhileSwitchOneIsOn() {
        let store = MemoryKeyValueStore()
        let s = IntegrationSettings(store: store)
        s.phoneRecents = true
        #expect(!s.phoneRecents, "ignored while switch 1 is off")
        #expect(store.object(forKey: IntegrationSettings.phoneRecentsKey) == nil)
        s.systemCallScreen = true
        #expect(s.systemCallScreen)
        #expect(!s.phoneRecents, "switch 1 alone does not turn Recents on")
        s.phoneRecents = true
        #expect(s.phoneRecents)
        #expect(s.callsFromPhoneApp)
        s.systemCallScreen = false
        #expect(!s.phoneRecents)
        #expect(!s.callsFromPhoneApp)
        s.systemCallScreen = true
        #expect(!s.phoneRecents, "turning switch 1 on again does not bring Recents back")
        s.phoneRecents = true
        s.phoneRecents = false
        #expect(!s.phoneRecents)
        #expect(s.systemCallScreen)
    }

    @Test func aStoredSwitchTwoWithoutSwitchOneReadsOff() {
        let s = IntegrationSettings(store: MemoryKeyValueStore([IntegrationSettings.phoneRecentsKey: true]))
        #expect(!s.phoneRecents)
        #expect(!s.callsFromPhoneApp)
    }

    @Test func valuesThatAreNotBoolsReadOff() {
        let s = IntegrationSettings(store: MemoryKeyValueStore([
            IntegrationSettings.systemCallScreenKey: "true", IntegrationSettings.phoneRecentsKey: 1,
            IntegrationSettings.setupAnsweredKey: "yes",
        ]))
        #expect(!s.systemCallScreen)
        #expect(!s.phoneRecents)
        #expect(!s.setupAnswered)
    }

    @Test func setupOffersTheSwitchesOnceAndASkipMeansOff() {
        let s = IntegrationSettings(store: MemoryKeyValueStore())
        s.skipSetup()
        #expect(s.setupAnswered)
        #expect(!s.setupOffersSwitches)
        #expect(!s.systemCallScreen)
        #expect(!s.phoneRecents)

        let t = IntegrationSettings(store: MemoryKeyValueStore())
        t.answerSetup(systemCallScreen: false, phoneRecents: true)
        #expect(t.setupAnswered)
        #expect(!t.systemCallScreen)
        #expect(!t.phoneRecents, "switch 2 needs switch 1")

        let u = IntegrationSettings(store: MemoryKeyValueStore())
        u.answerSetup(systemCallScreen: true, phoneRecents: false)
        #expect(u.systemCallScreen)
        #expect(!u.phoneRecents)

        let v = IntegrationSettings(store: MemoryKeyValueStore())
        v.answerSetup(systemCallScreen: true, phoneRecents: true)
        #expect(v.systemCallScreen)
        #expect(v.phoneRecents)
        #expect(!v.setupOffersSwitches)
    }

    @Test func thePolicyFollowsSwitchOneAndTheMediaRoute() {
        let s = IntegrationSettings(store: MemoryKeyValueStore())
        #expect(s.callKitPolicy(mediaRoute: true) == CallKitPolicy(systemCallScreen: false, mediaRoute: true))
        #expect(!s.callKitPolicy(mediaRoute: true).dialsThroughCallKit)
        s.systemCallScreen = true
        #expect(s.callKitPolicy(mediaRoute: false) == CallKitPolicy(systemCallScreen: true, mediaRoute: false))
        #expect(s.callKitPolicy(mediaRoute: true).dialsThroughCallKit)
    }

    @Test func userDefaultsStoresTheSwitches() throws {
        let suite = "sc-test-d22-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: IntegrationSettings.legacyPhoneRecentsKey)
        let s = IntegrationSettings(store: defaults)
        #expect(s.removeLegacyValues())
        #expect(defaults.object(forKey: IntegrationSettings.legacyPhoneRecentsKey) == nil)
        #expect(!s.phoneRecents)
        s.answerSetup(systemCallScreen: true, phoneRecents: true)
        let again = IntegrationSettings(store: defaults)
        #expect(again.systemCallScreen)
        #expect(again.phoneRecents)
        #expect(again.setupAnswered)
    }

    // Review of D22, finding 1: before the first unlock UserDefaults reads nothing. The switches are read again at
    // every refresh and a change is applied; the legacy value is removed only once protected data is available.
    @Test func theSwitchesAreReadAgainAndTheLegacyValueWaitsForProtectedData() {
        // Before the first unlock: the store reads nothing (an empty store here), only the legacy value is "there".
        let store = MemoryKeyValueStore([IntegrationSettings.legacyPhoneRecentsKey: true])
        let s = IntegrationSettings(store: store)
        var f = SwitchFollower()
        let off = SwitchFollower.Applied(policy: .off, recents: false)
        #expect(f.refresh(s, protectedDataAvailable: false, mediaRoute: false) == off, "the first refresh applies")
        #expect(store.object(forKey: IntegrationSettings.legacyPhoneRecentsKey) != nil, "no write before the unlock")
        #expect(!f.legacyRemoved)
        #expect(f.refresh(s, protectedDataAvailable: false, mediaRoute: false) == nil, "unchanged: nothing to apply")
        // After the unlock the person's choice can be read: the next refresh applies it.
        store.set(true, forKey: IntegrationSettings.systemCallScreenKey)
        store.set(true, forKey: IntegrationSettings.phoneRecentsKey)
        let on = SwitchFollower.Applied(policy: CallKitPolicy(systemCallScreen: true), recents: true)
        #expect(f.refresh(s, protectedDataAvailable: true, mediaRoute: false) == on)
        #expect(store.object(forKey: IntegrationSettings.legacyPhoneRecentsKey) == nil, "removed once readable")
        #expect(f.legacyRemoved)
        #expect(f.applied == on)
        #expect(f.refresh(s, protectedDataAvailable: true, mediaRoute: false) == nil)
        // A change in Settings, and the media route, are applied at the next refresh.
        s.systemCallScreen = false
        #expect(f.refresh(s, protectedDataAvailable: true, mediaRoute: true)
                == SwitchFollower.Applied(policy: CallKitPolicy(systemCallScreen: false, mediaRoute: true), recents: false))
    }
}

/// Names from this iPhone's own Contacts (spec §18): iOS is asked only when the person turns the switch on.
@Suite struct ContactNamesPolicyTests {
    @Test func offHoldsNoNamesWhateverIOSAllows() {
        for access in LocalContactsAccess.allCases {
            #expect(ContactNamesPolicy.step(on: false, access: access) == .clear)
            #expect(ContactNamesPolicy.step(on: false, access: access, turnedOn: true) == .clear)
        }
    }

    @Test func iOSIsAskedOnlyRightAfterThePersonTurnsItOn() {
        #expect(ContactNamesPolicy.step(on: true, access: .notAsked, turnedOn: true) == .askAccess)
        // At launch, on return to the app, after a Contacts change: never a question.
        #expect(ContactNamesPolicy.step(on: true, access: .notAsked) == .clear)
        // Once answered, turning it on again never asks again (iOS would not show it either).
        #expect(ContactNamesPolicy.step(on: true, access: .denied, turnedOn: true) == .clear)
        #expect(ContactNamesPolicy.step(on: true, access: .restricted, turnedOn: true) == .clear)
    }

    @Test func namesAreReadWhileOnAndAllowed() {
        for turnedOn in [false, true] {
            #expect(ContactNamesPolicy.step(on: true, access: .allowed, turnedOn: turnedOn) == .read)
            #expect(ContactNamesPolicy.step(on: true, access: .limited, turnedOn: turnedOn) == .read)
            #expect(ContactNamesPolicy.step(on: true, access: .denied, turnedOn: turnedOn) == .clear)
            #expect(ContactNamesPolicy.step(on: true, access: .restricted, turnedOn: turnedOn) == .clear)
        }
        #expect(LocalContactsAccess.allCases.filter(\.canRead) == [.allowed, .limited])
    }
}
