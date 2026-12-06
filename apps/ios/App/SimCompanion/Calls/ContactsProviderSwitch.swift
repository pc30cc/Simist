import Foundation
import Observation
import SimCompanionCommands
import SimCompanionPhone
import SimCompanionProtocol
#if SC_CONTACT_PROVIDER
import ContactProvider
import UIKit
#endif

/// Switch 3 of D22 (ADR-0010 B1): the Android phone's contacts as a separate, read-only list in the iPhone's Contacts
/// app, served by the Contact Provider extension (`App/SimCompanionContacts`, iOS 18+). Off unless the person turns it
/// on. The decisions are in SimCompanionPhone (`ContactsReread`, `ProvidedContactsPlanner`, host-tested); this class only
/// wires them to the command client, the file in the App Group container and `ContactProviderManager`.
///
/// The provider exists only in a build generated from `project-contacts.yml` (it defines `SC_CONTACT_PROVIDER` and adds
/// the extension and the App Group, which need the owner's developer account). In the default build, on iOS 17 and
/// without the App Group container, the switch is unavailable and stays off; nothing is stored.
///
/// Logs carry counts and states only, never a name or a number.
@MainActor
@Observable
final class ContactsProviderSwitch {
    enum Issue: Equatable {
        case denied
        case failed
    }

    /// Switch 3 as shown: on only while the provider is enabled.
    private(set) var isOn = false
    /// A change of the switch is under way (the system may ask the person).
    private(set) var busy = false
    private(set) var issue: Issue?
    /// False in the default build, before iOS 18, or without the App Group container.
    let available: Bool

    @ObservationIgnored var onLog: ((String) -> Void)?
    @ObservationIgnored private let client: CommandClient
    @ObservationIgnored private var reread = ContactsReread()
    @ObservationIgnored private let file: ProvidedContactsFile
    @ObservationIgnored private var activeObserver: NSObjectProtocol?

    init(client: CommandClient) {
        self.client = client
        let dir = Provider.supported
            ? FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: ProvidedContactsFile.appGroup) : nil
        file = ProvidedContactsFile(directory: dir)
        available = dir != nil
        guard available else { return }
        isOn = Provider.isEnabled()
        if !isOn { file.delete() } // a switch-off that did not finish (the app ended meanwhile)
        #if SC_CONTACT_PROVIDER
        activeObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.followSystemSetting() }
        }
        #endif
    }

    // MARK: The person's switch

    func set(_ on: Bool) {
        guard available, !busy, on != isOn else { return }
        issue = nil
        busy = true
        if on {
            Task {
                do {
                    try await Provider.enable()
                    isOn = true
                    onLog?("CONTACTS provider on")
                    reread.want()
                    startIfDue()
                } catch Provider.Failure.denied {
                    issue = .denied
                    onLog?("CONTACTS provider on refused")
                } catch {
                    issue = .failed
                    onLog?("CONTACTS provider on failed")
                }
                busy = false
            }
        } else {
            turnOff(reason: "switch")
            busy = false
        }
    }

    /// The person disabled the provider in Settings: the switch follows `isEnabled` (ADR-0010 B1 "Fit for D22").
    private func followSystemSetting() {
        guard available, isOn, !busy, !Provider.isEnabled() else { return }
        turnOff(reason: "settings")
    }

    /// Off: no re-read, the file goes now, and `disable()` deletes every provided contact (ADR-0010 B1).
    private func turnOff(reason: String) {
        isOn = false
        reread.reset()
        file.delete()
        onLog?("CONTACTS provider off reason=\(reason)")
        Task { await Provider.disable() }
    }

    // MARK: From PhoneCenter

    /// Unpair, or a new pairing committed: the list belongs to the earlier pairing (PRIVACY_DATA_MAP C23).
    func forgetPairing() {
        reread.reset()
        guard available else { return }
        file.delete()
        if isOn { turnOff(reason: "unpair") }
    }

    /// A gateway envelope, before the command client.
    func observe(_ e: SCv1_Envelope) {
        guard isOn else { return }
        switch reread.observe(e) {
        case .none:
            return
        case .fetch(let range):
            let id = fetch(range) // sent outside any mutation of `reread`: sending can end the session (and call back here)
            guard let outcome = reread.sent(id) else { return }
            finished(outcome)
        case .finished(let outcome):
            finished(outcome)
        }
        startIfDue()
    }

    private func finished(_ outcome: ContactsReread.Outcome) {
        switch outcome {
        case .complete(let read):
            apply(read)
        case .failed(let f):
            onLog?("CONTACTS provider read failed=\(f.rawValue) kept")
        }
    }

    /// The session became authenticated or ended.
    func sessionChanged(connected: Bool) {
        guard isOn else { return }
        if !connected {
            if case .failed? = reread.sessionEnded() { onLog?("CONTACTS provider read interrupted kept") }
            return
        }
        if ContactsReread.dueAtSessionStart(file.load(), nowMs: Self.wallMs()) { reread.want() }
        startIfDue()
    }

    /// Pull to refresh: read the list again.
    func refresh() {
        guard isOn else { return }
        reread.want()
        startIfDue()
    }

    /// Sends the re-read's first request when one is wanted and the gateway serves contacts.
    func startIfDue() {
        guard isOn, client.connected, client.deviceStatus?.features.contains(.contactsSync) == true,
              let range = reread.start() else { return }
        let id = fetch(range)
        _ = reread.sent(id) // a first request not sent stays wanted
    }

    /// One explicit fetch of the re-read (`sync_request.fetch_ids`, one range); nil when nothing was sent.
    private func fetch(_ range: ClosedRange<UInt64>) -> Data? {
        client.requestFetch(.contacts, ranges: [range], pageSize: ContactsReread.pageSize)
    }

    private func apply(_ read: [SCv1_Contact]) {
        let current: ProvidedContactList?
        switch file.read() {
        case .list(let l): current = l
        case .none: current = nil
        case .unreadable:
            // Damaged (a locked phone cannot run this: the app reads it after the first unlock): start a new list. The
            // extension answers the new scope's markers only, so the system enumerates the whole new list.
            current = nil
        }
        switch ProvidedContactsPlanner.apply(read: read, to: current, nowMs: Self.wallMs()) {
        case .keep(let why):
            onLog?("CONTACTS provider read=\(read.count) kept reason=\(why.rawValue)")
        case .store(let list, let updated, let deleted, let changed):
            guard file.write(list) else {
                onLog?("CONTACTS provider write failed")
                return
            }
            onLog?("CONTACTS provider read=\(read.count) items=\(list.items.count) updated=\(updated) deleted=\(deleted)")
            if changed { Task { await Provider.signal() } }
        }
    }

    private static func wallMs() -> UInt64 { UInt64(Date().timeIntervalSince1970 * 1000) }
}

/// `ContactProviderManager` behind one seam (only in the app, never in the extension: Apple's documentation). Each call
/// makes its own manager, so no manager crosses actors (the class is not documented as Sendable).
private enum Provider {
    enum Failure: Error { case denied, unavailable }

    static var supported: Bool {
        #if SC_CONTACT_PROVIDER
        if #available(iOS 18.0, *) { return true }
        #endif
        return false
    }

    static func isEnabled() -> Bool {
        #if SC_CONTACT_PROVIDER
        if #available(iOS 18.0, *) { return (try? ContactProviderManager())?.isEnabled ?? false }
        #endif
        return false
    }

    /// May show the system's prompt; `deniedByUser` when the person dismisses it.
    nonisolated static func enable() async throws {
        #if SC_CONTACT_PROVIDER
        if #available(iOS 18.0, *) {
            do {
                try await ContactProviderManager().enable()
            } catch ContactProviderError.deniedByUser {
                throw Failure.denied
            }
            return
        }
        #endif
        throw Failure.unavailable
    }

    /// Deletes every contact provided for the domain (`disable()`).
    nonisolated static func disable() async {
        #if SC_CONTACT_PROVIDER
        if #available(iOS 18.0, *) { try? await ContactProviderManager().disable() }
        #endif
    }

    /// Asks the extension to enumerate the list again (`signalEnumerator(for: .rootContainer)`).
    nonisolated static func signal() async {
        #if SC_CONTACT_PROVIDER
        if #available(iOS 18.0, *) { try? await ContactProviderManager().signalEnumerator() }
        #endif
    }
}
