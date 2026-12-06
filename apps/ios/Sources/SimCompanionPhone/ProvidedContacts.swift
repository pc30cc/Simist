import Foundation
import SimCompanionProtocol

// D22 switch 3 (ADR-0010 B1): the Android phone's contacts as a separate, read-only list in the iPhone's Contacts app,
// provided by a Contact Provider extension (iOS 18+). This file is the pure part, host-tested on Linux: the item model,
// the mapping from the gateway's `Contact`, the planner that applies a complete re-read to the stored list, the paging
// the extension serves to the system, and the file the app and the extension share. The app glue
// (`ContactsProviderSwitch`) and the extension (`App/SimCompanionContacts`) only wire these. Names and numbers are user
// content: never logged; logs carry counts only.

/// One phone number of a provided contact. `kind` is one of `ProvidedContactPhone.kinds`; `label` only with "custom".
public struct ProvidedContactPhone: Codable, Equatable, Sendable {
    public static let kinds: Set<String> = ["mobile", "home", "work", "main", "other", "custom"]
    public var number: String
    public var kind: String
    public var label: String

    public init(number: String, kind: String, label: String = "") {
        self.number = number
        self.kind = kind
        self.label = label
    }
}

/// One contact as the Contacts app gets it (`ContactItem.contact(CNMutableContact, Identifier)` in the extension).
/// `id` is scoped to the list (one pairing): `<scope>.s.<stable id hex>`, or `<scope>.g.<gateway id>` when the gateway
/// sent no stable id (a gateway built before `Contact.stable_id`, or a contact without a lookup key).
public struct ProvidedContact: Codable, Equatable, Sendable {
    public var id: String
    public var gatewayID: UInt64
    /// The Android display name, whole: no split into given and family names (wrong for many names and scripts).
    public var name: String
    public var organization: String
    public var phones: [ProvidedContactPhone]
    /// The gateway's opaque revision (0 = not known): compared, never ordered.
    public var revision: UInt64

    public init(id: String, gatewayID: UInt64, name: String, organization: String, phones: [ProvidedContactPhone],
                revision: UInt64) {
        self.id = id
        self.gatewayID = gatewayID
        self.name = name
        self.organization = organization
        self.phones = phones
        self.revision = revision
    }

    /// Shown as an organization when it has no name but an organization.
    public var isOrganization: Bool { name.isEmpty && !organization.isEmpty }
}

/// The stored list (the file in the App Group container) with a bounded log of what each generation changed, so the
/// extension can serve change enumerations; an anchor the log no longer covers is answered "expired" and the system
/// enumerates the whole list again.
public struct ProvidedContactList: Codable, Equatable, Sendable {
    public struct Change: Codable, Equatable, Sendable {
        public var generation: UInt64
        public var updated: [String]
        public var deleted: [String]

        public init(generation: UInt64, updated: [String], deleted: [String]) {
            self.generation = generation
            self.updated = updated
            self.deleted = deleted
        }
    }

    public static let format = 1
    public var format: Int
    /// A random token minted with the list (switch on, new pairing): every item id starts with it.
    public var scope: String
    /// Increases with every change applied (1 for a new list).
    public var generation: UInt64
    /// Sorted by id.
    public var items: [ProvidedContact]
    /// The log is complete for the generations after this one.
    public var logBase: UInt64
    public var changes: [Change]
    /// The iPhone's wall clock at the last complete re-read applied (ms since 1970).
    public var readAtMs: UInt64

    public init(scope: String, items: [ProvidedContact], readAtMs: UInt64) {
        self.format = Self.format
        self.scope = scope
        self.generation = 1
        self.items = items.sorted { $0.id < $1.id }
        self.logBase = 1
        self.changes = []
        self.readAtMs = readAtMs
    }

    /// At most this many log entries and ids in the log; older entries go (their anchors expire).
    public static let maxChanges = 32
    public static let maxLoggedIDs = 10_000

    /// The list after [items] replaced the current ones: a new generation and its log entry, or nil when nothing changed.
    func replacing(with items: [ProvidedContact]) -> (list: ProvidedContactList, updated: Int, deleted: Int)? {
        let old = Dictionary(uniqueKeysWithValues: self.items.map { ($0.id, $0) })
        let new = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        let updated = items.filter { old[$0.id] != $0 }.map(\.id).sorted()
        let deleted = old.keys.filter { new[$0] == nil }.sorted()
        guard !updated.isEmpty || !deleted.isEmpty else { return nil }
        var next = self
        next.generation += 1
        next.items = items.sorted { $0.id < $1.id }
        next.changes.append(Change(generation: next.generation, updated: updated, deleted: deleted))
        while !next.changes.isEmpty, next.changes.count > Self.maxChanges
                || next.changes.reduce(0, { $0 + $1.updated.count + $1.deleted.count }) > Self.maxLoggedIDs {
            next.logBase = next.changes.removeFirst().generation
        }
        return (next, updated.count, deleted.count)
    }
}

/// The gateway's `Contact` to a provided item.
public enum ProvidedContactsMapper {
    /// A new list's scope: 8 random bytes as hex (no device or pairing identifier).
    public static func newScope() -> String {
        var g = SystemRandomNumberGenerator()
        return (0..<8).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &g)) }.joined()
    }

    public static func item(_ c: SCv1_Contact, scope: String) -> ProvidedContact {
        let id = c.stableID.count == CatalogueLimits.contactStableIdBytes
            ? "\(scope).s.\(c.stableID.map { String(format: "%02x", $0) }.joined())"
            : "\(scope).g.\(c.id)"
        return ProvidedContact(id: id, gatewayID: c.id, name: c.displayName, organization: c.organization,
                               phones: c.phones.compactMap(phone), revision: c.revision)
    }

    static func phone(_ p: SCv1_ContactPhone) -> ProvidedContactPhone? {
        guard !p.number.isEmpty else { return nil }
        switch p.type {
        case .mobile: return ProvidedContactPhone(number: p.number, kind: "mobile")
        case .home: return ProvidedContactPhone(number: p.number, kind: "home")
        case .work: return ProvidedContactPhone(number: p.number, kind: "work")
        case .main: return ProvidedContactPhone(number: p.number, kind: "main")
        case .custom where !p.label.isEmpty: return ProvidedContactPhone(number: p.number, kind: "custom", label: p.label)
        default: return ProvidedContactPhone(number: p.number, kind: "other")
        }
    }

    /// Items for a complete read: one per id (the first by gateway id wins), at most `maxItems`, by gateway id. A
    /// contact with no name, no organization and no number is left out.
    public static func items(_ read: [SCv1_Contact], scope: String) -> [ProvidedContact] {
        var seen = Set<String>()
        var out: [ProvidedContact] = []
        for c in read.sorted(by: { $0.id < $1.id }) {
            let i = item(c, scope: scope)
            guard !(i.name.isEmpty && i.organization.isEmpty && i.phones.isEmpty), seen.insert(i.id).inserted else { continue }
            out.append(i)
            if out.count == ProvidedContactsPlanner.maxItems { break }
        }
        return out
    }
}

/// What a complete re-read does to the stored list.
public enum ProvidedContactsPlan: Equatable, Sendable {
    public enum KeepReason: String, Equatable, Sendable {
        /// The read brought no contact: an Android phone whose contacts permission was revoked (or an old gateway that
        /// answers a refused read with an empty page) must never empty the list. The person's real "no contacts" keeps
        /// the old list until the switch goes off or Unpair.
        case emptyRead
    }

    case keep(KeepReason)
    /// Write [list]; signal the extension when [changed] (a new list, or items updated or deleted).
    case store(ProvidedContactList, updated: Int, deleted: Int, changed: Bool)
}

public enum ProvidedContactsPlanner {
    /// The same bound as the contacts the app holds (`ConversationStore.maxContacts`).
    public static let maxItems = ConversationStore.maxContacts

    /// [read]: every contact of one complete re-read (only a complete read may come here: never one cut by an error, a
    /// session end or a refusal). [list]: the stored list, nil when there is none (switch just turned on, new pairing).
    public static func apply(read: [SCv1_Contact], to list: ProvidedContactList?, nowMs: UInt64,
                             newScope: () -> String = ProvidedContactsMapper.newScope) -> ProvidedContactsPlan {
        guard var list, list.format == ProvidedContactList.format else {
            let scope = newScope()
            let items = ProvidedContactsMapper.items(read, scope: scope)
            guard !items.isEmpty else { return .keep(.emptyRead) }
            return .store(ProvidedContactList(scope: scope, items: items, readAtMs: nowMs),
                          updated: items.count, deleted: 0, changed: true)
        }
        let items = ProvidedContactsMapper.items(read, scope: list.scope)
        guard !items.isEmpty else { return .keep(.emptyRead) } // a stored list is never emptied by a read
        guard let next = list.replacing(with: items) else {
            list.readAtMs = nowMs
            return .store(list, updated: 0, deleted: 0, changed: false)
        }
        var l = next.list
        l.readAtMs = nowMs
        return .store(l, updated: next.updated, deleted: next.deleted, changed: true)
    }
}

/// The paging the extension serves (`ContactItemEnumerator`): content in pages, changes in batches. Markers carry the
/// list's scope and generations; a marker of another list or one the log no longer covers is "expired", which the
/// extension reports as `ContactProviderError.pageExpired` / `.changeAnchorExpired` (the system then discards its copy and
/// enumerates the whole list again).
public enum ProvidedContactsPaging {
    public struct Marker: Equatable, Sendable {
        public var scope: String
        public var base: UInt64
        public var target: UInt64

        public init(scope: String, base: UInt64, target: UInt64) {
            self.scope = scope
            self.base = base
            self.target = target
        }

        public var data: Data { Data("sc1|\(scope)|\(base)|\(target)".utf8) }

        public init?(_ data: Data) {
            let p = String(decoding: data, as: UTF8.self).split(separator: "|", omittingEmptySubsequences: false)
            guard p.count == 4, p[0] == "sc1", let b = UInt64(p[2]), let t = UInt64(p[3]), b <= t else { return nil }
            self.init(scope: String(p[1]), base: b, target: t)
        }
    }

    /// The marker of a list (or of no list: nothing to provide).
    public static func marker(_ list: ProvidedContactList?) -> Marker {
        Marker(scope: list?.scope ?? "-", base: list?.generation ?? 0, target: list?.generation ?? 0)
    }

    public enum ContentStep: Equatable, Sendable {
        /// Send [items]; then either the next page (`didFinishEnumeratingPage`) or the end (`didFinishEnumeratingContent`).
        case page([ProvidedContact], next: (marker: Data, offset: Int)?, end: Data?)
        case expired

        public static func == (a: ContentStep, b: ContentStep) -> Bool {
            switch (a, b) {
            case (.expired, .expired): return true
            case let (.page(i1, n1, e1), .page(i2, n2, e2)):
                return i1 == i2 && n1?.marker == n2?.marker && n1?.offset == n2?.offset && e1 == e2
            default: return false
            }
        }
    }

    /// One content page. [marker] nil: the system's initial page (a new content enumeration).
    public static func content(_ list: ProvidedContactList?, marker: Data?, offset: Int, pageSize: Int) -> ContentStep {
        let current = Self.marker(list)
        if let marker, Marker(marker) != current { return .expired } // the list changed during the enumeration
        let items = list?.items ?? []
        let start = marker == nil ? 0 : max(0, offset)
        guard start <= items.count else { return .expired }
        let end = min(items.count, start + max(1, pageSize))
        let page = Array(items[start..<end])
        return end < items.count ? .page(page, next: (current.data, end), end: nil) : .page(page, next: nil, end: current.data)
    }

    public struct ChangeBatch: Equatable, Sendable {
        public var updated: [ProvidedContact]
        public var deleted: [String]
        public var anchor: Data
        public var offset: Int
        public var moreComing: Bool
    }

    public enum ChangeStep: Equatable, Sendable {
        case batch(ChangeBatch)
        case expired
    }

    /// One batch of changes after the anchor. An anchor with offset 0 (from the end of a content enumeration or of a
    /// change series) takes every change up to the list's current generation; a series in progress keeps its target, so
    /// its batches are deterministic while the app writes newer generations.
    public static func changes(_ list: ProvidedContactList?, anchor: Data, offset: Int, batchSize: Int) -> ChangeStep {
        guard let list, let m = Marker(anchor), m.scope == list.scope, m.base >= list.logBase,
              m.base <= list.generation, offset >= 0 else { return .expired }
        let target = offset == 0 ? list.generation : m.target
        guard target <= list.generation, target >= m.base else { return .expired }
        // The net change from base to target: the last of an id's changes wins.
        var state: [String: Bool] = [:] // id → updated (true) or deleted (false)
        for c in list.changes where c.generation > m.base && c.generation <= target {
            for id in c.deleted { state[id] = false }
            for id in c.updated { state[id] = true }
        }
        let ops = state.keys.sorted { (state[$0]! ? 1 : 0, $0) < (state[$1]! ? 1 : 0, $1) } // deletions first
        guard offset <= ops.count else { return .expired }
        let end = min(ops.count, offset + max(1, batchSize))
        let byID = Dictionary(uniqueKeysWithValues: list.items.map { ($0.id, $0) })
        var updated: [ProvidedContact] = []
        var deleted: [String] = []
        for id in ops[offset..<end] {
            if state[id]! {
                if let i = byID[id] { updated.append(i) } // gone since target: a later change deletes it
            } else {
                deleted.append(id)
            }
        }
        if end < ops.count {
            return .batch(ChangeBatch(updated: updated, deleted: deleted,
                                      anchor: Marker(scope: list.scope, base: m.base, target: target).data, offset: end,
                                      moreComing: true))
        }
        return .batch(ChangeBatch(updated: updated, deleted: deleted,
                                  anchor: Marker(scope: list.scope, base: target, target: target).data, offset: 0,
                                  moreComing: false))
    }
}

/// The list in a file shared by the app and its Contact Provider extension (the App Group container in the app; any
/// directory in tests). Written atomically, readable after the first unlock (`completeUntilFirstUserAuthentication`;
/// the extension must not run before it), excluded from backups. Deleted when switch 3 goes off and at Unpair.
public final class ProvidedContactsFile: @unchecked Sendable {
    public static let name = "sc-provided-contacts-v1.json"
    /// The App Group of the app and its Contact Provider extension (placeholder id until D01; the owner registers it,
    /// `apps/ios/project-contacts.yml`).
    public static let appGroup = "group.com.example.simcompanion.companion"
    private let directory: URL?

    public init(directory: URL?) {
        self.directory = directory
    }

    public var url: URL? { directory?.appendingPathComponent(Self.name, isDirectory: false) }

    public enum ReadResult: Equatable, Sendable {
        /// No file: nothing is provided.
        case none
        case list(ProvidedContactList)
        /// The file is there but cannot be read now (before the first unlock) or is damaged: never taken as "no contacts".
        case unreadable
    }

    public func read() -> ReadResult {
        guard let url else { return .none }
        guard FileManager.default.fileExists(atPath: url.path) else { return .none }
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode(ProvidedContactList.self, from: data),
              list.format == ProvidedContactList.format else { return .unreadable }
        return .list(list)
    }

    /// The stored list, nil when there is none or it cannot be read.
    public func load() -> ProvidedContactList? {
        if case .list(let l) = read() { return l }
        return nil
    }

    @discardableResult
    public func write(_ list: ProvidedContactList) -> Bool {
        guard let url, let data = try? JSONEncoder().encode(list) else { return false }
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        return Self.commit(write: { try data.write(to: url, options: options) }, exclude: {
            #if canImport(Darwin)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true // again after each write: an atomic write makes a new file
            var target = url
            try target.setResourceValues(values)
            #endif
        }, remove: { try? FileManager.default.removeItem(at: url) })
    }

    /// The steps of `write`, apart for tests. A failed write leaves the earlier file as it was: an atomic write replaces
    /// it only once complete, and that file was excluded from backups when it was written. A file written but perhaps not
    /// excluded from backups is never kept: it is removed (the extension then provides nothing until the next read).
    static func commit(write: () throws -> Void, exclude: () throws -> Void, remove: () -> Void) -> Bool {
        do { try write() } catch { return false }
        do { try exclude() } catch {
            remove()
            return false
        }
        return true
    }

    public func delete() {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
