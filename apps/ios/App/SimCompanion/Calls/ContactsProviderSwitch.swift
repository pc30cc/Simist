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
/// on. The decisions are in SimCompanionPhone (`ContactsProviderPolicy`, `ContactsReread`, `ProvidedContactsPlanner`,
/// host-tested); this class only wires them to the command client, `UserDefaults`, the file in the App Group container
/// and `ContactProviderManager`.
///
/// The person's choice and an unfinished off are stored with switches 1 and 2 (`IntegrationSettings.contactsProvider`,
/// `.contactsProviderDisablePending`, PRIVACY_DATA_MAP C23) and followed at launch, when the app becomes active and when
/// protected data becomes available (before it, `UserDefaults` reads nothing: nothing is decided, as `SwitchFollower`);
/// `isEnabled` only tells that the person disabled the provider in Settings. Provider calls run one at a time, in order.
///
/// The provider exists only in a build generated from `project-contacts.yml` (it defines `SC_CONTACT_PROVIDER` and adds
/// the extension and the App Group, which need the owner's developer account). In the default build, on iOS 17 and
/// without the App Group container, the switch is unavailable (not shown) and stays off; nothing is stored.
///
/// Logs carry counts, states and error kinds only, never a name or a number.
@MainActor
@Observable
final class ContactsProviderSwitch {
    enum Issue: Equatable {
        case denied
        case failed
    }

    /// Switch 3 as shown: the person's stored choice, while the provider is not known to be disabled.
    private(set) var isOn = false
    /// A change of the switch is under way (the system may ask the person).
    private(set) var busy = false
    private(set) var issue: Issue?
    /// False in the default build, before iOS 18, or without the App Group container.
    let available: Bool

    @ObservationIgnored var onLog: ((String) -> Void)?
    @ObservationIgnored private let client: CommandClient
    /// The App's integration settings (switches 1 to 3, UserDefaults), shared with `PhoneCenter`.
    @ObservationIgnored private let settings: IntegrationSettings
    @ObservationIgnored private var reread = ContactsReread()
    @ObservationIgnored private let file: ProvidedContactsFile
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// The provider calls, one after the other; how many are queued or running; a reconcile put off meanwhile.
    @ObservationIgnored private var calls: Task<Void, Never>?
    @ObservationIgnored private var callsInFlight = 0
    @ObservationIgnored private var reconcileLater = false
    /// Checks the re-read's request time-out.
    @ObservationIgnored private var timeout: Task<Void, Never>?

    init(client: CommandClient, settings: IntegrationSettings) {
        self.client = client
        self.settings = settings
        let dir = Provider.supported
            ? FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: ProvidedContactsFile.appGroup) : nil
        file = ProvidedContactsFile(directory: dir)
        available = dir != nil
        guard available else { return }
        #if SC_CONTACT_PROVIDER
        for name in [UIApplication.didBecomeActiveNotification, UIApplication.protectedDataDidBecomeAvailableNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reconcile() }
            })
        }
        #endif
        reconcile()
    }

    // MARK: The person's switch

    func set(_ on: Bool) {
        guard available, !busy, on != isOn else { return }
        issue = nil
        if on {
            busy = true
            enqueue { [weak self] in
                let result: Result<Void, Provider.Failure>
                do {
                    try await Provider.enable()
                    result = .success(())
                } catch let f as Provider.Failure {
                    result = .failure(f)
                } catch {
                    result = .failure(.unavailable)
                }
                self?.enabled(result)
            }
        } else {
            turnOff(reason: "switch")
        }
    }

    private func enabled(_ result: Result<Void, Provider.Failure>) {
        busy = false
        switch result {
        case .success:
            ContactsProviderPolicy.turnedOn(settings)
            isOn = true
            onLog?("CONTACTS provider on")
            reread.want()
            startIfDue()
        case .failure(.denied):
            issue = .denied
            onLog?("CONTACTS provider on refused")
        case .failure:
            issue = .failed
            onLog?("CONTACTS provider on failed")
        }
    }

    /// Follows the stored choice (`ContactsProviderPolicy.reconcile`): at launch, when the app becomes active (the
    /// person may have disabled the provider in Settings) and when protected data becomes available.
    private func reconcile() {
        guard available else { return }
        guard let plan = ContactsProviderPolicy.reconcile(settings, isEnabled: Provider.isEnabled(),
                                                          protectedDataAvailable: Self.protectedDataAvailable(),
                                                          callInFlight: callsInFlight > 0) else {
            if callsInFlight > 0 { reconcileLater = true }
            return
        }
        isOn = plan.isOn
        if !plan.mayRead { stopReading() }
        if plan.deleteFile { file.delete() }
        if plan.offBySystem { onLog?("CONTACTS provider off reason=settings") }
        if plan.disable { disable() }
        if plan.mayRead { startIfDue() }
    }

    /// Off: no re-read, the file goes now, and `disable()` deletes every provided contact (ADR-0010 B1). The off is
    /// stored before `disable()` runs, so an app ended meanwhile calls it again at its next launch.
    private func turnOff(reason: String) {
        ContactsProviderPolicy.turningOff(settings)
        isOn = false
        stopReading()
        file.delete()
        onLog?("CONTACTS provider off reason=\(reason)")
        disable()
    }

    private func disable() {
        enqueue { [weak self] in
            let ok = await Provider.disable()
            guard let self else { return }
            ContactsProviderPolicy.disableFinished(self.settings, ok: ok)
            if !ok { self.onLog?("CONTACTS provider disable failed") }
        }
    }

    /// Runs [call] after every provider call queued before it.
    private func enqueue(_ call: @escaping @MainActor @Sendable () async -> Void) {
        let previous = calls
        callsInFlight += 1
        calls = Task { @MainActor [weak self] in
            await previous?.value
            await call()
            guard let self else { return }
            self.callsInFlight -= 1
            if self.callsInFlight == 0, self.reconcileLater {
                self.reconcileLater = false
                self.reconcile()
            }
        }
    }

    private func stopReading() {
        reread.reset()
        timeout?.cancel()
        timeout = nil
    }

    // MARK: From PhoneCenter

    /// Unpair, or a new pairing committed: the list belongs to the earlier pairing (PRIVACY_DATA_MAP C23). The provider
    /// is disabled whatever the switch showed (an earlier off may not have finished).
    func forgetPairing() {
        stopReading()
        guard available else { return }
        turnOff(reason: "unpair")
    }

    /// A gateway envelope, before the command client. Seen also while off: the session's `device_status` (its
    /// authorization) and event sequence stay known if the switch is turned on later in the session.
    func observe(_ e: SCv1_Envelope) {
        let action = reread.observe(e, session: client.sessionNumber)
        guard isOn else { return }
        switch action {
        case .none:
            return
        case .fetch(let range):
            let id = fetch(range) // sent outside any mutation of `reread`: sending can end the session (and call back here)
            if let outcome = reread.sent(id, nowMs: Self.monotonicMs()) { finished(outcome) } else { armTimeout() }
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
        if !connected {
            if case .failed? = reread.sessionEnded(), isOn { onLog?("CONTACTS provider read interrupted kept") }
            return
        }
        guard isOn else { return }
        if ContactsReread.dueAtSessionStart(file.load(), nowMs: Self.wallMs()) { reread.want() }
        startIfDue()
    }

    /// Pull to refresh: read the list again.
    func refresh() {
        guard isOn else { return }
        reread.want()
        startIfDue()
    }

    /// Sends the re-read's first request when one is wanted and this session's authorization is complete (its
    /// `device_status` came, listing contacts).
    func startIfDue() {
        guard isOn, client.connected, let range = reread.start(session: client.sessionNumber) else { return }
        let id = fetch(range)
        _ = reread.sent(id, nowMs: Self.monotonicMs()) // a first request not sent stays wanted
        armTimeout()
    }

    /// Checks the request in flight at its deadline: no answer within `ContactsReread.requestTimeoutMs` ends the read as
    /// interrupted (wanted again).
    private func armTimeout() {
        timeout?.cancel()
        guard let deadline = reread.deadlineMs else { return }
        let now = Self.monotonicMs()
        let wait = deadline > now ? deadline - now : 0
        timeout = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: (wait + 1) * 1_000_000)
            guard !Task.isCancelled, let self else { return }
            if let outcome = self.reread.tick(nowMs: ContactsProviderSwitch.monotonicMs()) {
                self.finished(outcome)
                self.startIfDue()
            } else {
                self.armTimeout() // a later request is in flight: its own deadline
            }
        }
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
            if changed { enqueue { await Provider.signal() } }
        }
    }

    private static func wallMs() -> UInt64 { UInt64(Date().timeIntervalSince1970 * 1000) }
    private static func monotonicMs() -> UInt64 { DispatchTime.now().uptimeNanoseconds / 1_000_000 }

    private static func protectedDataAvailable() -> Bool {
        #if SC_CONTACT_PROVIDER
        return UIApplication.shared.isProtectedDataAvailable
        #else
        return true
        #endif
    }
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

    /// Nil when the manager cannot be made (then nothing is known).
    static func isEnabled() -> Bool? {
        #if SC_CONTACT_PROVIDER
        if #available(iOS 18.0, *) { return (try? ContactProviderManager())?.isEnabled }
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

    /// Deletes every contact provided for the domain (`disable()`); false when it failed (it is called again later).
    nonisolated static func disable() async -> Bool {
        #if SC_CONTACT_PROVIDER
        if #available(iOS 18.0, *) {
            do {
                try await ContactProviderManager().disable()
                return true
            } catch {
                return false
            }
        }
        #endif
        return true
    }

    /// Asks the extension to enumerate the list again (`signalEnumerator(for: .rootContainer)`).
    nonisolated static func signal() async {
        #if SC_CONTACT_PROVIDER
        if #available(iOS 18.0, *) { try? await ContactProviderManager().signalEnumerator() }
        #endif
    }
}
