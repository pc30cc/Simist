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
                    IntegrationSettings.setupAnsweredKey, IntegrationSettings.legacyPhoneRecentsKey]
        #expect(Set(keys).count == keys.count)
        #expect(IntegrationSettings.legacyPhoneRecentsKey == "callsInPhoneRecents")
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
}
