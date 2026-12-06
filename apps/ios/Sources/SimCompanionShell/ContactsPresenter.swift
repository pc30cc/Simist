// Contacts and contact detail (D17-UI-PLAN.md section 8): the Android phone's contacts as this iPhone holds them
// (`ConversationStore.contactList`; read only, spec §18). Favourites first, then sections by first letter, with search.
//
// - Sections are deterministic on every platform: a Latin letter is its letter without accents (A–Z first, in
//   order); a letter of another script is its own section after them (Arabic and Persian letter variants folded:
//   ي/ی, ك/ک, أ/إ/آ/ا, ة/ه); a name that starts with no letter goes into "#", last. Inside a section, names are
//   ordered by their folded form, then by id. No locale collation is used: Linux and Apple Foundation differ there.
// - Favourites (starred) are a section of their own at the top and also stay in their letter's section. While
//   searching there is no favourites section, so a result shows once.
// - Avatars use initials (never upper-cased: Turkish dotted and dotless i) on a tile colour chosen by a fixed hash of
//   the name, so it is the same on every launch and every device.
// - Detail: each number with its localized phone type (a custom label as written). Call only when placing calls is
//   available, Message only when sending texts is; Copy is always offered. No add, edit, "my card" or photos.

import Foundation
import SimCompanionPhone
import SimCompanionProtocol

public enum SectionTitle: Equatable, Sendable {
    /// Starred contacts.
    case favourites
    /// A first letter, shown as is.
    case letter(String)
    /// Names that start with no letter ("#").
    case other
}

public struct ContactRow: Equatable, Sendable, Identifiable {
    /// The gateway's contact id.
    public let id: UInt64
    /// The name, else the organization, else the first number (`ConversationStore.title`).
    public let title: String
    public let initials: String
    /// Index into the avatar tile colours (0 ..< `ContactsPresenter.avatarTiles`).
    public let avatarTile: Int
    public let starred: Bool
    public let isSample: Bool
}

public struct ContactSection: Equatable, Sendable, Identifiable {
    public let title: SectionTitle
    public let rows: [ContactRow]

    public var id: String {
        switch title {
        case .favourites: return "*favourites"
        case .letter(let l): return l
        case .other: return "#"
        }
    }
}

/// A phone type's word: localized, or the contact's own label as written.
public enum PhoneTypeLabel: Equatable, Sendable {
    case word(ShellKey)
    case custom(String)

    public static func of(_ p: SCv1_ContactPhone) -> PhoneTypeLabel {
        switch p.type {
        case .mobile: return .word(.phoneTypeMobile)
        case .home: return .word(.phoneTypeHome)
        case .work: return .word(.phoneTypeWork)
        case .main: return .word(.phoneTypeMain)
        case .custom where !p.label.isEmpty: return .custom(p.label)
        default: return .word(.phoneTypeOther)
        }
    }
}

public struct ContactNumberRow: Equatable, Sendable, Identifiable {
    /// The number as dialled (`ConversationStore.dialPart`: without a pause or extension part).
    public let number: String
    /// Formatted for reading, in a left-to-right isolate.
    public let display: String
    public let type: PhoneTypeLabel
    public let call: ActionState
    public let message: ActionState

    public var id: String { number }
}

public struct ContactDetail: Equatable, Sendable {
    public let id: UInt64
    public let title: String
    /// The organization, when the title is a name.
    public let organization: String?
    public let initials: String
    public let avatarTile: Int
    public let numbers: [ContactNumberRow]
    public let isSample: Bool
}

public struct ContactsPresenter: Equatable, Sendable {
    public var query: String

    public init(query: String = "") {
        self.query = query
    }

    /// The number of avatar tile colours (the eight icon-tile colours of the design tokens).
    public static let avatarTiles = 8

    public func sections(_ store: ConversationStore, context: ListContext) -> ListOutcome<ContactSection> {
        sections(store.contactList, context: context)
    }

    public func sections(_ contacts: [SCv1_Contact], context: ListContext) -> ListOutcome<ContactSection> {
        let shown = query.isEmpty ? contacts : contacts.filter {
            SearchText.matches(query, names: [$0.displayName, $0.organization], numbers: $0.phones.map(\.number))
        }
        let rows = shown.map { row($0, context: context) }
        var out: [ContactSection] = []
        if query.isEmpty {
            let starred = rows.filter(\.starred).sorted(by: Self.order)
            if !starred.isEmpty { out.append(ContactSection(title: .favourites, rows: starred)) }
        }
        var groups: [String: [ContactRow]] = [:]
        for r in rows { groups[Self.sectionKey(r.title), default: []].append(r) }
        for key in groups.keys.sorted(by: Self.sectionOrder) {
            let title: SectionTitle = key == "#" ? .other : .letter(key)
            out.append(ContactSection(title: title, rows: groups[key]!.sorted(by: Self.order)))
        }
        let whenEmpty = contacts.isEmpty
            ? EmptyState(title: .contactsEmpty, detail: nil, symbol: "person.2")
            : EmptyState(title: .searchNoResults, detail: nil, symbol: "magnifyingglass")
        return .of(out, feature: .contacts, availability: context.availability(.contacts), whenEmpty: whenEmpty)
    }

    public func detail(_ c: SCv1_Contact, context: ListContext) -> ContactDetail {
        let title = ConversationStore.title(c)
        var seen = Set<String>()
        let numbers: [ContactNumberRow] = c.phones.compactMap { p in
            let n = ConversationStore.dialPart(p.number)
            guard !n.isEmpty, seen.insert(PhoneFormat.dialString(n)).inserted else { return nil }
            return ContactNumberRow(number: n, display: PhoneFormat.display(n, region: context.region), type: PhoneTypeLabel.of(p),
                                    call: context.action(.placeCalls),
                                    message: NumberShape.canReply(to: n) ? context.action(.sendTexts) : .notApplicable)
        }
        let organization = !c.displayName.isEmpty && !c.organization.isEmpty ? c.organization : nil
        return ContactDetail(id: c.id, title: title, organization: organization, initials: Self.initials(title),
                             avatarTile: Self.avatarTile(title), numbers: numbers, isSample: context.sample)
    }

    /// The contact a number belongs to (same last ten digits, `PhoneFormat.matchKey`), for a row's info button.
    public static func contact(matching number: String, in contacts: [SCv1_Contact]) -> SCv1_Contact? {
        guard !number.isEmpty else { return nil }
        let key = PhoneFormat.matchKey(number)
        guard key.hasPrefix("n:"), key.count > 2 else { return nil }
        return contacts.first { $0.phones.contains { PhoneFormat.matchKey(ConversationStore.dialPart($0.number)) == key } }
    }

    func row(_ c: SCv1_Contact, context: ListContext) -> ContactRow {
        let title = ConversationStore.title(c)
        return ContactRow(id: c.id, title: title, initials: Self.initials(title), avatarTile: Self.avatarTile(title),
                          starred: c.starred, isSample: context.sample)
    }

    // MARK: Sections

    /// The section a title goes into: an unaccented Latin capital, another script's first letter (Arabic-script
    /// variants folded), or "#".
    public static func sectionKey(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, first.isLetter else { return "#" }
        let folded = SearchText.fold(String(first))
        guard let scalar = folded.unicodeScalars.first else { return "#" }
        if ("a"..."z").contains(scalar) { return String(scalar).uppercased() }
        if ("A"..."Z").contains(scalar) { return String(scalar) }
        return String(folded.prefix(1))
    }

    /// A–Z first, then other letters by code point, "#" last.
    static func sectionOrder(_ a: String, _ b: String) -> Bool {
        if a == "#" || b == "#" { return b == "#" && a != "#" }
        let la = isLatinCapital(a), lb = isLatinCapital(b)
        if la != lb { return la }
        return Array(a.unicodeScalars.map(\.value)).lexicographicallyPrecedes(b.unicodeScalars.map(\.value))
    }

    static func isLatinCapital(_ s: String) -> Bool {
        s.unicodeScalars.count == 1 && ("A"..."Z").contains(s.unicodeScalars.first!)
    }

    /// By folded title (code points, the same everywhere), then by id.
    static func order(_ a: ContactRow, _ b: ContactRow) -> Bool {
        let fa = Array(SearchText.fold(a.title).unicodeScalars.map(\.value))
        let fb = Array(SearchText.fold(b.title).unicodeScalars.map(\.value))
        return fa != fb ? fa.lexicographicallyPrecedes(fb) : a.id < b.id
    }

    // MARK: Avatars

    /// The first letter of up to two words, as written (no case change).
    public static func initials(_ title: String) -> String {
        let words = title.split(whereSeparator: { $0.isWhitespace })
        let letters = words.compactMap { w in w.first(where: \.isLetter) }
        return String(letters.prefix(2))
    }

    /// FNV-1a over the title's UTF-8, so the colour is stable across launches (Swift's `Hasher` is seeded per process).
    public static func avatarTile(_ title: String) -> Int {
        var h: UInt32 = 2_166_136_261
        for b in title.utf8 {
            h ^= UInt32(b)
            h = h &* 16_777_619
        }
        return Int(h % UInt32(avatarTiles))
    }
}
