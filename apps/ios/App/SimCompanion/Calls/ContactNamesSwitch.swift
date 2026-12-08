import Contacts
import Foundation
import Observation
import SimCompanionPhone
import UIKit

/// Names from this iPhone's own Contacts for the numbers the Android phone relays (spec §18; `ContactNamesPolicy`):
/// without it the app names a number only from the Android phone's contacts, so a contact saved only on this iPhone
/// never named a message, a call or a notification. Off until the person turns it on (the shell's General page); iOS
/// asks for Contacts access right then, never at launch. The decisions are in SimCompanionPhone (`ContactNamesPolicy`,
/// `ContactNameIndex`, host-tested); this class only wires them to `UserDefaults` (`IntegrationSettings.contactNames`),
/// `CNContactStore` and the store's name lookup.
///
/// While the switch is on and iOS allows it (all contacts, or the ones the person chose), the contacts with a phone
/// number are read off the main thread (a name, else the organization, and the numbers) and indexed under this iPhone's
/// region; read again when the app becomes active, when protected data becomes available and when Contacts change.
/// Off, or access refused: an empty index. Memory only (PRIVACY_DATA_MAP C27); logs carry counts and states, never a
/// name or a number.
@MainActor
@Observable
final class ContactNamesSwitch {
    /// The person's switch, as stored.
    private(set) var isOn = false
    /// iOS's Contacts access for this app.
    private(set) var access: LocalContactsAccess = .notAsked
    /// iOS is asking the person.
    private(set) var busy = false

    @ObservationIgnored var onLog: ((String) -> Void)?
    /// The names read, on the main actor (an empty index when off or not allowed).
    @ObservationIgnored var onNames: ((ContactNameIndex) -> Void)?
    @ObservationIgnored private let settings: IntegrationSettings
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var reading: Task<Void, Never>?
    /// Bumped by every read and every clear, so a slower earlier read never replaces a later answer.
    @ObservationIgnored private var generation = 0
    /// Names are held now (a read was delivered since the last clear).
    @ObservationIgnored private var holding = false

    init(settings: IntegrationSettings) {
        self.settings = settings
        let names: [Notification.Name] = [UIApplication.didBecomeActiveNotification,
                                          UIApplication.protectedDataDidBecomeAvailableNotification,
                                          NSLocale.currentLocaleDidChangeNotification, .CNContactStoreDidChange]
        for name in names {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.follow() }
            })
        }
        follow()
    }

    /// The person's switch. On: iOS asks for Contacts access if it has not yet, then the contacts are read. Off: the
    /// names go at once.
    func set(_ on: Bool) {
        guard !busy, on != isOn else { return }
        settings.contactNames = on
        isOn = on
        access = Self.currentAccess()
        onLog?("CONTACTS names on=\(on) access=\(access.rawValue)")
        switch ContactNamesPolicy.step(on: on, access: access, turnedOn: true) {
        case .askAccess: askAccess()
        case .read: read()
        case .clear: clear()
        }
    }

    /// Reads the stored switch and iOS's access again and acts on them. Nothing is decided before the first unlock
    /// after a restart: `UserDefaults` reads nothing then (as `SwitchFollower`).
    func follow() {
        guard UIApplication.shared.isProtectedDataAvailable, !busy else { return }
        isOn = settings.contactNames
        access = Self.currentAccess()
        switch ContactNamesPolicy.step(on: isOn, access: access) {
        case .read: read()
        case .clear, .askAccess: clear()
        }
    }

    private func askAccess() {
        busy = true
        Task { [weak self] in
            await ContactNamesSwitch.requestAccess()
            guard let self else { return }
            self.busy = false
            self.access = ContactNamesSwitch.currentAccess()
            self.onLog?("CONTACTS names asked access=\(self.access.rawValue)")
            self.follow()
        }
    }

    /// iOS's question to the person (the system alert, with the project's NSContactsUsageDescription text).
    nonisolated private static func requestAccess() async {
        _ = try? await CNContactStore().requestAccess(for: .contacts)
    }

    private func read() {
        generation += 1
        let generation = self.generation
        let region = Locale.current.region?.identifier.lowercased()
        reading?.cancel()
        reading = Task.detached(priority: .utility) { [weak self] in
            let read = ContactNamesSwitch.readContacts()
            let index = ContactNameIndex(read.entries, region: region)
            await self?.deliver(index, failed: read.failed, generation: generation)
        }
    }

    private func deliver(_ index: ContactNameIndex, failed: Bool, generation: Int) {
        guard generation == self.generation, isOn, access.canRead else { return }
        holding = !index.isEmpty
        onNames?(index)
        onLog?("CONTACTS names read count=\(index.count) access=\(access.rawValue)" + (failed ? " failed=true" : ""))
    }

    private func clear() {
        generation += 1
        reading?.cancel()
        reading = nil
        guard holding else { return }
        holding = false
        onNames?(ContactNameIndex())
        onLog?("CONTACTS names cleared")
    }

    /// Every contact with a phone number and a name (else an organization), at most `ContactNamesPolicy.maxContacts`.
    /// Off the main thread; a refused or failed read gives none.
    nonisolated private static func readContacts() -> (entries: [ContactNameIndex.Entry], failed: Bool) {
        let keys: [CNKeyDescriptor] = [CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
                                       CNContactOrganizationNameKey as CNKeyDescriptor,
                                       CNContactPhoneNumbersKey as CNKeyDescriptor]
        let request = CNContactFetchRequest(keysToFetch: keys)
        var entries: [ContactNameIndex.Entry] = []
        do {
            try CNContactStore().enumerateContacts(with: request) { contact, stop in
                guard !contact.phoneNumbers.isEmpty else { return }
                let full = CNContactFormatter.string(from: contact, style: .fullName) ?? ""
                let name = full.isEmpty ? contact.organizationName : full
                guard !name.isEmpty else { return }
                entries.append(ContactNameIndex.Entry(name: name, numbers: contact.phoneNumbers.map { $0.value.stringValue }))
                if entries.count >= ContactNamesPolicy.maxContacts { stop.pointee = true }
            }
        } catch {
            return ([], true)
        }
        return (entries, false)
    }

    /// iOS's Contacts access for this app now.
    nonisolated static func currentAccess() -> LocalContactsAccess {
        let status = CNContactStore.authorizationStatus(for: .contacts)
        if #available(iOS 18.0, *), status == .limited { return .limited }
        switch status {
        case .notDetermined: return .notAsked
        case .authorized: return .allowed
        case .restricted: return .restricted
        case .denied: return .denied
        default: return .denied
        }
    }
}
