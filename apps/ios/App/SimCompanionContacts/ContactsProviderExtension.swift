import Contacts
import ContactProvider
import Foundation
import SimCompanionPhone

// D22 switch 3 (ADR-0010 B1): the Contact Provider extension (iOS 18+) that serves the Android phone's contacts, as
// the app stored them in the App Group container, to the system's Contacts database. Built only from
// `apps/ios/project-contacts.yml` (owner action: App Group and signing). It reads the shared file and nothing else: no
// link, no network, no logs. The paging decisions are `ProvidedContactsPaging` (SimCompanionPhone, host-tested); the
// API shapes follow Apple's ContactProvider documentation (ContactProviderExtension, ContactItemEnumerator).
//
// Named `SimCompanionContactsExtension`, not `ContactProviderExtension`: a class with the protocol's name does not
// compile (Apple Developer Forums thread 760546).

@main
final class SimCompanionContactsExtension: ContactProviderExtension {
    private let rootEnumerator: ProvidedContactsEnumerator

    required init() {
        let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: ProvidedContactsFile.appGroup)
        rootEnumerator = ProvidedContactsEnumerator(file: ProvidedContactsFile(directory: dir))
    }

    /// Only the default domain is used (`ContactProviderManager()` in the app).
    func configure(for domain: any ContactProviderDomain) {}

    func enumerator(for collection: ContactItem.Identifier) -> any ContactItemEnumerator {
        rootEnumerator
    }

    func invalidate() async {}
}

/// Content and changes of the one list (the root container), read from the file at each call.
final class ProvidedContactsEnumerator: ContactItemEnumerator, @unchecked Sendable {
    private let file: ProvidedContactsFile

    init(file: ProvidedContactsFile) {
        self.file = file
    }

    func enumerateContent(in page: ContactItemPage, for observer: any ContactItemContentObserver) async {
        let list: ProvidedContactList?
        switch file.read() {
        case .none: list = nil // nothing stored: nothing provided
        case .list(let l): list = l
        case .unreadable:
            // Locked before the first unlock, or damaged: never answered as "no contacts".
            observer.didFinishEnumeratingContentWithError(ContactProviderError.cannotEnumerate)
            return
        }
        let initial = page == .initialPage || page.generationMarker.isEmpty
        let step = ProvidedContactsPaging.content(list, marker: initial ? nil : page.generationMarker,
                                                  offset: initial ? 0 : page.offset,
                                                  pageSize: max(1, observer.suggestedPageSize))
        switch step {
        case .expired:
            // The app wrote a newer list during this enumeration: the system starts a new one.
            observer.didFinishEnumeratingContentWithError(ContactProviderError.pageExpired)
        case .page(let items, let next, let end):
            observer.didEnumerate(items.map(Self.item))
            if let next {
                observer.didFinishEnumeratingPage(upTo: ContactItemPage(generationMarker: next.marker, offset: next.offset))
            } else if let end {
                observer.didFinishEnumeratingContent(upTo: end)
            }
        }
    }

    func enumerateChanges(startingAt syncAnchor: ContactItemSyncAnchor, for observer: any ContactItemChangeObserver) async {
        let list: ProvidedContactList?
        switch file.read() {
        case .none: list = nil
        case .list(let l): list = l
        case .unreadable:
            observer.didFinishEnumeratingChangesWithError(ContactProviderError.cannotEnumerate)
            return
        }
        let step = ProvidedContactsPaging.changes(list, anchor: syncAnchor.generationMarker, offset: syncAnchor.offset,
                                                  batchSize: max(1, observer.suggestedBatchSize))
        switch step {
        case .expired:
            // Another list (switch off and on, a new pairing) or older than the change log: the system discards its
            // copy and enumerates the content again.
            observer.didFinishEnumeratingChangesWithError(ContactProviderError.changeAnchorExpired)
        case .batch(let b):
            if !b.updated.isEmpty { observer.didUpdate(b.updated.map(Self.item)) }
            if !b.deleted.isEmpty { observer.didDelete(b.deleted.map { ContactItem.Identifier($0) }) }
            observer.didFinishEnumeratingChanges(upTo: ContactItemSyncAnchor(generationMarker: b.anchor, offset: b.offset),
                                                 moreComing: b.moreComing)
        }
    }

    func invalidate() async {}

    /// One provided contact as a Contacts item: the whole Android display name as the given name (no split), the
    /// numbers with their labels. No photo, no e-mail, no note (none are sent by the gateway).
    static func item(_ c: ProvidedContact) -> ContactItem {
        let m = CNMutableContact()
        if c.isOrganization {
            m.contactType = .organization
        } else {
            m.givenName = c.name
        }
        m.organizationName = c.organization
        m.phoneNumbers = c.phones.map { p in
            CNLabeledValue(label: label(p), value: CNPhoneNumber(stringValue: p.number))
        }
        return .contact(m, ContactItem.Identifier(c.id))
    }

    private static func label(_ p: ProvidedContactPhone) -> String {
        switch p.kind {
        case "mobile": return CNLabelPhoneNumberMobile
        case "home": return CNLabelHome
        case "work": return CNLabelWork
        case "main": return CNLabelPhoneNumberMain
        case "custom" where !p.label.isEmpty: return p.label
        default: return CNLabelOther
        }
    }
}
