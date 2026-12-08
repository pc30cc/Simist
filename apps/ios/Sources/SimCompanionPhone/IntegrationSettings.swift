// The iPhone-integration switches for calls (owner decision D22; ADR-0010 Recommendation A and the owner's answers of
// 2026-12-06), as a pure, host-tested type. The App reads and writes them through `UserDefaults`; tests inject a
// `MemoryKeyValueStore`.
//
// - Switch 1, the system call screen: an incoming gateway call rings on the iPhone's own call screen (CallKit), for the
//   ring only. Off: no call uses CallKit; an incoming call is a notification from this app.
// - Switch 2, calls in the Phone app's Recents (`includesCallsInRecents`). Recents entries come only from CallKit calls,
//   so it is in effect only while switch 1 is on; turning switch 1 off turns it off too.
// - Both are off until the person turns them on, in Settings or when setup offers them once. A skipped setup counts as
//   answered with both off (D22: "privacy defaults stay off until the user turns a switch on or answers at setup").
// - The value stored before RC1 under `callsInPhoneRecents` (for example by a test toggle) is removed at launch, once
//   protected data is available (`SwitchFollower`), and is never read: it never counts as consent (PRIVACY_DATA_MAP C3).
// - Switch 3 (ADR-0010 B1), the Android phone's contacts as a list in the iPhone's Contacts app: the person's choice
//   and an off whose `ContactProviderManager.disable()` has not finished (PRIVACY_DATA_MAP C23). Off until the person
//   turns it on. The App follows the stored choice, never `isEnabled` alone, and decides only once protected data is
//   available (`ContactsProviderPolicy`).
// - NF-2, owner decision D27 (NATIVE-FEEL §9 Q1): "Reply from the Lock Screen without unlocking". Off until the person
//   turns it on after a warning (`NotificationRoutes.lockScreenReplyDefault`); off, iOS asks for an unlock before a
//   Reply from a text notification runs. Kept like switches 1 and 2: a preference of this iPhone, not reset at Unpair.
// - Names from this iPhone's own Contacts (spec §18, `ContactNamesPolicy`): off until the person turns it on on the
//   shell's General page, where iOS then asks for Contacts access. A preference of this iPhone, not reset at Unpair.
// Only Bools are stored, under the keys below; nothing about a call, a contact, a number or a name.

import Foundation

/// The few values the settings keep. `UserDefaults` in the App; `MemoryKeyValueStore` in tests.
public protocol KeyValueStore: AnyObject {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
    func removeObject(forKey key: String)
}

extension UserDefaults: KeyValueStore {}

/// An in-memory store (tests, previews).
public final class MemoryKeyValueStore: KeyValueStore {
    public private(set) var values: [String: Any]

    public init(_ values: [String: Any] = [:]) { self.values = values }

    public func object(forKey key: String) -> Any? { values[key] }

    public func set(_ value: Any?, forKey key: String) {
        if let value { values[key] = value } else { values[key] = nil }
    }

    public func removeObject(forKey key: String) { values[key] = nil }
}

public struct IntegrationSettings {
    /// Switch 1: the system call screen for the ring (D22).
    public static let systemCallScreenKey = "sc_d22_system_call_screen_v1"
    /// Switch 2: calls in the Phone app's Recents (D22). Read only together with switch 1.
    public static let phoneRecentsKey = "sc_d22_phone_recents_v1"
    /// Setup has offered the switches and the person answered or skipped (they are offered once).
    public static let setupAnsweredKey = "sc_d22_setup_answered_v1"
    /// The "Show calls in the Phone app" value of builds before D22 (RC1). Removed at launch, never read.
    public static let legacyPhoneRecentsKey = "callsInPhoneRecents"
    /// Switch 3: the Android phone's contacts in the iPhone's Contacts app (D22, ADR-0010 B1). The person's choice.
    public static let contactsProviderKey = "sc_d22_contacts_provider_v1"
    /// Switch 3: an off (the switch, Settings, Unpair) whose `ContactProviderManager.disable()` has not finished yet.
    public static let contactsProviderDisablePendingKey = "sc_d22_contacts_provider_disable_pending_v1"
    /// NF-2 (D27): "Reply from the Lock Screen without unlocking".
    public static let lockScreenReplyKey = "sc_nf2_lock_screen_reply_v1"
    /// Names from this iPhone's own Contacts for the Android phone's numbers (spec §18).
    public static let contactNamesKey = "sc_contact_names_v1"

    public let store: KeyValueStore

    public init(store: KeyValueStore) { self.store = store }

    /// At launch, before anything reads a switch: the legacy value goes, whatever it held. True when one was stored.
    @discardableResult
    public func removeLegacyValues() -> Bool {
        let had = store.object(forKey: Self.legacyPhoneRecentsKey) != nil
        store.removeObject(forKey: Self.legacyPhoneRecentsKey)
        return had
    }

    /// A stored Bool; anything else (nothing stored, another type) reads as off.
    private func flag(_ key: String) -> Bool { store.object(forKey: key) as? Bool ?? false }

    /// Switch 1. Turning it off turns switch 2 off as well, so switching it on again never brings Recents back without
    /// a new choice.
    public var systemCallScreen: Bool {
        get { flag(Self.systemCallScreenKey) }
        nonmutating set {
            store.set(newValue, forKey: Self.systemCallScreenKey)
            if !newValue { store.set(false, forKey: Self.phoneRecentsKey) }
        }
    }

    /// Switch 2 as it works: on only while switch 1 is on and the person turned it on. Turning it on while switch 1 is
    /// off is ignored (Settings shows it disabled then).
    public var phoneRecents: Bool {
        get { systemCallScreen && flag(Self.phoneRecentsKey) }
        nonmutating set {
            guard !newValue || systemCallScreen else { return }
            store.set(newValue, forKey: Self.phoneRecentsKey)
        }
    }

    /// Calls started from the Phone app's Recents or a contact card (`INStartCallIntent`) are handled only while both
    /// switches are on (ADR-0010 A2, A3).
    public var callsFromPhoneApp: Bool { phoneRecents }

    public var setupAnswered: Bool { flag(Self.setupAnsweredKey) }

    /// Setup offers the switches once: until the person answered or skipped.
    public var setupOffersSwitches: Bool { !setupAnswered }

    /// The person's answers at setup. Switch 2 is kept only with switch 1.
    public func answerSetup(systemCallScreen: Bool, phoneRecents: Bool) {
        self.systemCallScreen = systemCallScreen
        self.phoneRecents = systemCallScreen && phoneRecents
        store.set(true, forKey: Self.setupAnsweredKey)
    }

    /// Setup skipped: both switches off, and setup does not ask again (they stay in Settings).
    public func skipSetup() {
        answerSetup(systemCallScreen: false, phoneRecents: false)
    }

    /// Switch 3 as the person chose it (`ContactsProviderPolicy` moves it with the provider calls).
    public var contactsProvider: Bool {
        get { flag(Self.contactsProviderKey) }
        nonmutating set { store.set(newValue, forKey: Self.contactsProviderKey) }
    }

    /// Switch 3: an off whose `disable()` has not finished; it is called again until it succeeds.
    public var contactsProviderDisablePending: Bool {
        get { flag(Self.contactsProviderDisablePendingKey) }
        nonmutating set { store.set(newValue, forKey: Self.contactsProviderDisablePendingKey) }
    }

    /// NF-2 (D27): a Reply from a text notification runs without an unlock. Anything but a stored Bool reads as the
    /// default (off).
    public var lockScreenReply: Bool {
        get { store.object(forKey: Self.lockScreenReplyKey) as? Bool ?? NotificationRoutes.lockScreenReplyDefault }
        nonmutating set { store.set(newValue, forKey: Self.lockScreenReplyKey) }
    }

    /// Names from this iPhone's own Contacts (`ContactNamesPolicy`): off unless the person turned it on.
    public var contactNames: Bool {
        get { flag(Self.contactNamesKey) }
        nonmutating set { store.set(newValue, forKey: Self.contactNamesKey) }
    }

    /// The call plan's policy. [mediaRoute]: whether a call's audio can run on this iPhone (ADR-0010 Amendment 1; the
    /// App knows, today lab builds only).
    public func callKitPolicy(mediaRoute: Bool) -> CallKitPolicy {
        CallKitPolicy(systemCallScreen: systemCallScreen, mediaRoute: mediaRoute)
    }
}

/// What the App applies from the switches, and when (review of D22). A Bluetooth relaunch can run the app before the
/// first unlock after a restart (EV-B04-BG-3 B9), when `UserDefaults` reads nothing: the switches then read off, and a
/// value read once at launch would stay off for the whole process while Settings later shows it on. So the App asks
/// again when protected data becomes available and at every change of the command client; only a change is applied.
/// The pre-RC1 value is removed only once protected data is available, never by a write before the first unlock.
public struct SwitchFollower: Sendable {
    /// The plan's policy and the Recents setting last applied.
    public struct Applied: Equatable, Sendable {
        public var policy: CallKitPolicy
        public var recents: Bool

        public init(policy: CallKitPolicy, recents: Bool) {
            self.policy = policy
            self.recents = recents
        }
    }

    public private(set) var applied: Applied?
    public private(set) var legacyRemoved = false

    public init() {}

    /// Reads [settings] now. [protectedDataAvailable]: `UIApplication.isProtectedDataAvailable`. Returns what to apply
    /// when it differs from what was applied (the first call always returns it); nil when nothing changed.
    public mutating func refresh(_ settings: IntegrationSettings, protectedDataAvailable: Bool,
                                 mediaRoute: Bool) -> Applied? {
        if protectedDataAvailable && !legacyRemoved {
            settings.removeLegacyValues()
            legacyRemoved = true
        }
        let now = Applied(policy: settings.callKitPolicy(mediaRoute: mediaRoute), recents: settings.phoneRecents)
        guard now != applied else { return nil }
        applied = now
        return now
    }
}
