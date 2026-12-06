// Switch 3 of D22 (ADR-0010 B1): the Android phone's contacts as a separate, read-only list in the iPhone's Contacts
// app. The person's choice and an unfinished off are kept in `UserDefaults` (keys below, Bools only), and the App
// follows them, never `ContactProviderManager.isEnabled` alone (review M2 of claude/d22-contacts): an off, or an Unpair
// whose `disable()` never finished, must not come back on at the next launch, and a manager that fails must not show
// the switch off while the provider stays on. The App glue is `ContactsProviderSwitch`; the decisions are here, host-
// tested.

import Foundation

extension IntegrationSettings {
    /// Switch 3: the person's choice. Off until they turn it on; anything but a stored Bool reads as off.
    public static let contactsProviderKey = "sc_d22_contacts_provider_v1"
    /// An off (the switch, Settings, Unpair) whose `ContactProviderManager.disable()` has not finished yet.
    public static let contactsProviderDisablePendingKey = "sc_d22_contacts_provider_disable_pending_v1"

    private func contactsFlag(_ key: String) -> Bool { store.object(forKey: key) as? Bool ?? false }

    public var contactsProvider: Bool {
        get { contactsFlag(Self.contactsProviderKey) }
        nonmutating set { store.set(newValue, forKey: Self.contactsProviderKey) }
    }

    public var contactsProviderDisablePending: Bool {
        get { contactsFlag(Self.contactsProviderDisablePendingKey) }
        nonmutating set { store.set(newValue, forKey: Self.contactsProviderDisablePendingKey) }
    }
}

/// What the App does with switch 3 at launch, when it becomes active and when protected data becomes available, and how
/// the stored values move with the provider calls. The App makes one provider call at a time (`enable`, `disable`,
/// `signalEnumerator`, in order).
public enum ContactsProviderPolicy {
    public struct Plan: Equatable, Sendable {
        /// The switch as shown.
        public var isOn: Bool
        /// Call `ContactProviderManager.disable()` (again): it deletes every contact provided.
        public var disable: Bool
        /// Delete the list file in the App Group container.
        public var deleteFile: Bool
        /// A re-read of the Android contacts may start (never while off).
        public var mayRead: Bool
        /// The stored choice was on and is now off: the person disabled the provider in Settings (or the system did).
        public var offBySystem: Bool

        public init(isOn: Bool, disable: Bool, deleteFile: Bool, mayRead: Bool, offBySystem: Bool = false) {
            self.isOn = isOn
            self.disable = disable
            self.deleteFile = deleteFile
            self.mayRead = mayRead
            self.offBySystem = offBySystem
        }
    }

    /// The plan now; nil when nothing may be decided yet (ask again later):
    /// - before the first unlock after a restart (`protectedDataAvailable` false), `UserDefaults` reads nothing, so the
    ///   choice would read as off and a provider the person turned on would be disabled;
    /// - while a provider call is in flight (`callInFlight`): `enable()` shows a system prompt, and the App becomes
    ///   active again before it returns, when the choice is not stored yet.
    ///
    /// [isEnabled]: `ContactProviderManager.isEnabled`, nil when the manager could not be made. With the choice on, only
    /// a provider known to be disabled (Settings) turns it off. Records an off it decides (choice off, disable pending).
    public static func reconcile(_ settings: IntegrationSettings, isEnabled: Bool?, protectedDataAvailable: Bool,
                                 callInFlight: Bool) -> Plan? {
        guard protectedDataAvailable, !callInFlight else { return nil }
        let chosen = settings.contactsProvider
        if chosen && !settings.contactsProviderDisablePending && isEnabled != false {
            return Plan(isOn: true, disable: false, deleteFile: false, mayRead: true)
        }
        // Off: chosen off, an off not finished, or the provider was disabled in Settings while the choice was on.
        let disable = chosen || settings.contactsProviderDisablePending || isEnabled != false
        if disable { turningOff(settings) }
        return Plan(isOn: false, disable: disable, deleteFile: true, mayRead: false, offBySystem: chosen)
    }

    /// `enable()` succeeded: the choice is on, and an earlier off that had not finished is superseded.
    public static func turnedOn(_ settings: IntegrationSettings) {
        settings.contactsProvider = true
        settings.contactsProviderDisablePending = false
    }

    /// An off (the switch, Settings, Unpair), recorded before `disable()` is called, so that an app ended meanwhile
    /// calls it again at its next launch.
    public static func turningOff(_ settings: IntegrationSettings) {
        settings.contactsProvider = false
        settings.contactsProviderDisablePending = true
    }

    /// `disable()` returned. A failed one stays pending and is called again at the next reconcile.
    public static func disableFinished(_ settings: IntegrationSettings, ok: Bool) {
        if ok && !settings.contactsProvider { settings.contactsProviderDisablePending = false }
    }
}
