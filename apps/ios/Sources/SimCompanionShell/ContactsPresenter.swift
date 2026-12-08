// Contacts and contact detail (D17-UI-PLAN.md section 8): the Android phone's contacts as this iPhone holds them
// (`ConversationStore.contactList`; read only, spec §18). Favourites first, then sections by first letter, with search.
//
// - Sections are deterministic on every platform: a Latin letter is its letter without accents (A–Z first, in
//   order); a letter of another script is its own section after them (Arabic and Persian letter variants folded:
//   ي/ی, ك/ک, أ/إ/آ/ا, ة/ه); a name that starts with no letter goes into "#", last. Inside a section, names are
//   ordered by their folded form, then by id. No locale collation is used: Linux and Apple Foundation differ there.
// - A section shows its letter in the app language's own form (review L10N-1): Arabic shows ي and ك for the folded
//   ی and ک groups; Persian and Urdu show ی and ک. In Turkish, Ç Ğ I İ Ö Ş Ü are letters of their own, in Turkish
//   order (A B C Ç … G Ğ H I İ … O Ö … S Ş … U Ü …; review L10N-5); in every other language they fold into the Latin
//   letter they are built on (İ and I under I, Ş under S), a known limit for the native reviewers. No case transform
//   is used: a–z map to A–Z through a fixed table, so Turkish İ/ı never depend on the device's locale.
// - Arabic-script letters follow an explicit alphabet table (`ArabicScriptOrder`), not their code points, which put
//   پ چ ژ ک گ after و (review U3-R4): Persian order with Urdu's own letters at their Urdu places, or the Arabic order
//   (ه before و) when the app's language is Arabic. Other scripts' letters follow by code point.
// - Favourites (starred) are a section of their own at the top and also stay in their letter's section. While
//   searching there is no favourites section, so a result shows once.
// - Avatars use initials (never upper-cased: Turkish dotted and dotless i) on a tile colour chosen by a fixed hash of
//   the name, so it is the same on every launch and every device.
// - Detail: each number with its localized phone type (a custom label as written). Call only when placing calls is
//   available, Message only when sending texts is; Copy is always offered. No add, edit, "my card" or photos.
// - The detail's round Message and Call buttons under the name (owner decision D36: as the iPhone's Contacts app) act
//   on the numbers that offer them (`messageTargets`, `callTargets`; a choice when there are several) and are not shown
//   when no number offers them; the reasons for what is not offered are listed once (`reasons`).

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

    /// The numbers the Call button calls: those that offer Call, in the contact's order.
    public var callTargets: [ContactNumberRow] { numbers.filter { $0.call.isAvailable } }
    /// The numbers the Message button texts: those that offer Message, in the contact's order.
    public var messageTargets: [ContactNumberRow] { numbers.filter { $0.message.isAvailable } }
    /// Why Call or Message is not offered, each reason once.
    public var reasons: [ShellKey] { ContactsPresenter.reasons(numbers) }
}

public struct ContactsPresenter: Equatable, Sendable {
    public var query: String
    /// The order of Arabic-script sections and names, and the letter forms they show: by the app's language
    /// (`ArabicScriptOrder(language:)`).
    public var letters: ArabicScriptOrder
    /// Which Latin letters are sections of their own: by the app's language (`LatinSections(language:)`).
    public var latin: LatinSections

    public init(query: String = "", letters: ArabicScriptOrder = .persianUrdu, latin: LatinSections = .plain) {
        self.query = query
        self.letters = letters
        self.latin = latin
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
        // Sorted once (each title folded once); every section keeps that order.
        let rows = sorted(shown.map { row($0, context: context) })
        var out: [ContactSection] = []
        if query.isEmpty {
            let starred = rows.filter(\.starred)
            if !starred.isEmpty { out.append(ContactSection(title: .favourites, rows: starred)) }
        }
        var groups: [String: [ContactRow]] = [:]
        for r in rows { groups[Self.sectionKey(r.title, latin: latin), default: []].append(r) }
        for key in groups.keys.sorted(by: { Self.sectionOrder($0, $1, letters: letters, latin: latin) }) {
            let title: SectionTitle = key == "#" ? .other : .letter(letters.sectionLetter(key))
            out.append(ContactSection(title: title, rows: groups[key]!))
        }
        let whenEmpty = contacts.isEmpty
            ? EmptyState(title: .contactsEmpty, detail: nil, symbol: "person.2")
            : EmptyState(title: .searchNoResults, detail: nil, symbol: "magnifyingglass")
        return .of(out, held: !contacts.isEmpty, feature: .contacts, availability: context.availability(.contacts),
                   whenEmpty: whenEmpty)
    }

    public func detail(_ c: SCv1_Contact, context: ListContext) -> ContactDetail {
        let title = ConversationStore.title(c)
        var seen = Set<String>()
        let numbers: [ContactNumberRow] = c.phones.compactMap { p in
            let n = ConversationStore.dialPart(p.number)
            guard !n.isEmpty, seen.insert(PhoneFormat.dialString(n)).inserted else { return nil }
            return Self.numberRow(n, type: PhoneTypeLabel.of(p), context: context)
        }
        let organization = !c.displayName.isEmpty && !c.organization.isEmpty ? c.organization : nil
        return ContactDetail(id: c.id, title: title, organization: organization, initials: Self.initials(title),
                             avatarTile: Self.avatarTile(title), numbers: numbers, isSample: context.sample)
    }

    /// The details of a number that is no contact's (a recent call's): the number as the title, no initials (the
    /// monogram shows a person symbol), its one row typed "Other".
    public static func numberDetail(_ number: String, context: ListContext) -> ContactDetail {
        let row = numberRow(number, context: context)
        return ContactDetail(id: 0, title: row.display, organization: nil, initials: "", avatarTile: avatarTile(number),
                             numbers: [row], isSample: context.sample)
    }

    /// One number with its actions: Call while placing calls is offered, Message while sending texts is and the number
    /// can take a text. Also the details of a number that is no contact's (a recent call's), typed "Other".
    public static func numberRow(_ number: String, type: PhoneTypeLabel = .word(.phoneTypeOther),
                                 context: ListContext) -> ContactNumberRow {
        ContactNumberRow(number: number, display: PhoneFormat.display(number, region: context.region), type: type,
                         call: context.action(.placeCalls),
                         message: NumberShape.canReply(to: number) ? context.action(.sendTexts) : .notApplicable)
    }

    /// Why Call or Message is not offered on [numbers], each reason once, in the numbers' order (Call's before
    /// Message's for each number).
    public static func reasons(_ numbers: [ContactNumberRow]) -> [ShellKey] {
        var out: [ShellKey] = []
        for row in numbers {
            for state in [row.call, row.message] {
                if case .unavailable(let reason?) = state, !out.contains(reason) { out.append(reason) }
            }
        }
        return out
    }

    /// The contact a number belongs to, for a row's info button: the first with the same number, as the row's name was
    /// found (`ContactNumberMatch`; national numbers under [region], the iPhone's; never a shared suffix alone).
    public static func contact(matching number: String, in contacts: [SCv1_Contact],
                               region: String? = nil) -> SCv1_Contact? {
        guard !number.isEmpty else { return nil }
        return ContactNumberMatch.first(matching: number, region: region, in: contacts,
                                        numbers: { $0.phones.map { ConversationStore.dialPart($0.number) } },
                                        name: ConversationStore.title)
    }

    func row(_ c: SCv1_Contact, context: ListContext) -> ContactRow {
        let title = ConversationStore.title(c)
        return ContactRow(id: c.id, title: title, initials: Self.initials(title), avatarTile: Self.avatarTile(title),
                          starred: c.starred, isSample: context.sample)
    }

    // MARK: Sections

    /// The section a title goes into: an unaccented Latin capital (in Turkish, also Ç Ğ İ Ö Ş Ü, and dotless ı under
    /// I), another script's first letter (Arabic-script variants folded), or "#". The key groups and orders; the
    /// letter shown for it is `ArabicScriptOrder.sectionLetter`.
    public static func sectionKey(_ title: String, latin: LatinSections = .plain) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, first.isLetter else { return "#" }
        if latin == .turkish, let letter = LatinSections.turkishCapitals[first] { return letter }
        let folded = SearchText.fold(String(first))
        guard let scalar = folded.unicodeScalars.first else { return "#" }
        if ("a"..."z").contains(scalar) { return String(Character(Unicode.Scalar(scalar.value - 0x20)!)) }
        if ("A"..."Z").contains(scalar) { return String(scalar) }
        if scalar == "\u{0131}" { return "I" } // dotless ı (the fold keeps it): its capital is I in every language
        return String(folded.prefix(1))
    }

    /// Latin letters first (A–Z, with Turkish's own letters at their places in [latin]), then other letters
    /// (Arabic-script letters in [letters]' alphabet, the rest by code point), "#" last.
    static func sectionOrder(_ a: String, _ b: String, letters: ArabicScriptOrder,
                             latin: LatinSections = .plain) -> Bool {
        if a == "#" || b == "#" { return b == "#" && a != "#" }
        switch (latin.rank(a), latin.rank(b)) {
        case let (ra?, rb?): return ra < rb
        case (.some, nil): return true
        case (nil, .some): return false
        case (nil, nil): return letters.weights(a).lexicographicallyPrecedes(letters.weights(b))
        }
    }

    /// By folded title (Arabic-script letters in [letters]' alphabet, the rest by code point: the same everywhere),
    /// then by id.
    func sorted(_ rows: [ContactRow]) -> [ContactRow] {
        rows.map { (key: letters.weights(SearchText.fold($0.title)), row: $0) }
            .sorted { $0.key != $1.key ? $0.key.lexicographicallyPrecedes($1.key) : $0.row.id < $1.row.id }
            .map(\.row)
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

/// The alphabet order of Arabic-script letters in contact sections and inside them (review U3-R4). Unicode code points
/// put the Persian and Urdu letters (پ چ ژ ک گ, ٹ ڈ ڑ ں ے) after the Arabic ones, so an explicit table is used. Titles
/// are folded first (`SearchText.fold`: ك → ک, ي and ى → ی, ة → ه, أ إ آ → ا), so Arabic and Persian spellings meet.
/// Persian and Arabic differ in one place, ه and و; the app's language picks the order. A letter not in the table
/// (another Arabic-script language's) follows the table's letters by code point.
public enum ArabicScriptOrder: String, Sendable, CaseIterable {
    /// Persian, with Urdu's own letters at their Urdu places: … ن ں و ه ہ ھ ء ی ے. Every language but Arabic.
    case persianUrdu
    /// Arabic: … ن ه و ی (Persian and Urdu letters next to the letter they are built on).
    case arabic

    /// [language]: the app's language as a BCP 47 tag or ISO 639 code (`Bundle.main.preferredLocalizations.first`).
    public init(language: String?) {
        let code = language?.split(whereSeparator: { $0 == "-" || $0 == "_" }).first?.lowercased()
        self = code == "ar" ? .arabic : .persianUrdu
    }

    /// The letters in order (the titles' folded forms).
    public var alphabet: [Unicode.Scalar] {
        switch self {
        case .persianUrdu: return Self.letters("ا ب پ ت ٹ ث ج چ ح خ د ڈ ذ ر ڑ ز ژ س ش ص ض ط ظ ع غ ف ق ک گ ل م ن ں و ه ہ ھ ء ی ے")
        case .arabic: return Self.letters("ا ب پ ت ٹ ث ج چ ح خ د ڈ ذ ر ڑ ز ژ س ش ص ض ط ظ ع غ ف ق ک گ ل م ن ں ه ہ ھ و ء ی ے")
        }
    }

    private static func letters(_ s: String) -> [Unicode.Scalar] {
        s.split(separator: " ").map { $0.unicodeScalars.first! }
    }

    /// The letter a section shows for its folded key (review L10N-1): Arabic writes its own ي and ك (the fold turns
    /// them into Persian ی and ک so that spellings meet); Persian and Urdu show the folded forms as they are.
    public func sectionLetter(_ key: String) -> String {
        guard self == .arabic else { return key }
        switch key {
        case "\u{06CC}": return "\u{064A}" // ی → ي
        case "\u{06A9}": return "\u{0643}" // ک → ك
        default: return key
        }
    }

    private static let ranks: [ArabicScriptOrder: [Unicode.Scalar: UInt32]] = Dictionary(uniqueKeysWithValues:
        allCases.map { order in
            (order, Dictionary(uniqueKeysWithValues: order.alphabet.enumerated().map { ($1, UInt32($0)) }))
        })

    /// One weight per scalar of [s]: a table letter sorts by its place in the alphabet, between U+061F and U+0621
    /// (after every other script below Arabic, before every other Arabic-script letter); any other scalar by its code
    /// point.
    func weights(_ s: String) -> [UInt32] {
        let rank = Self.ranks[self]!
        return s.unicodeScalars.map { u in rank[u].map { (0x0620 << 8) | $0 } ?? u.value << 8 }
    }
}

/// Which Latin first letters are sections of their own (review L10N-5). Everywhere the 26 letters A–Z, accents and
/// Turkish letters folded into the letter they are built on, except in Turkish, where Ç Ğ I İ Ö Ş Ü are letters of the
/// alphabet: A B C Ç D E F G Ğ H I İ J K L M N O Ö P R S Ş T U Ü V Y Z (Q, W and X at their Latin places). The section
/// letter comes from the title's own first letter through a fixed table (lower i is İ, lower ı is I), never from a case
/// transform.
public enum LatinSections: String, Sendable, CaseIterable {
    case plain
    case turkish

    /// [language]: the app's language as a BCP 47 tag or ISO 639 code (`Bundle.main.preferredLocalizations.first`).
    public init(language: String?) {
        let code = language?.split(whereSeparator: { $0 == "-" || $0 == "_" }).first?.lowercased()
        self = code == "tr" ? .turkish : .plain
    }

    /// Turkish first letters and their section (the capital in Turkish): only the letters Turkish treats apart.
    static let turkishCapitals: [Character: String] = [
        "\u{00E7}": "\u{00C7}", "\u{00C7}": "\u{00C7}", // ç Ç → Ç
        "\u{011F}": "\u{011E}", "\u{011E}": "\u{011E}", // ğ Ğ → Ğ
        "\u{0131}": "I", "I": "I", // ı I → I
        "i": "\u{0130}", "\u{0130}": "\u{0130}", // i İ → İ
        "\u{00F6}": "\u{00D6}", "\u{00D6}": "\u{00D6}", // ö Ö → Ö
        "\u{015F}": "\u{015E}", "\u{015E}": "\u{015E}", // ş Ş → Ş
        "\u{00FC}": "\u{00DC}", "\u{00DC}": "\u{00DC}", // ü Ü → Ü
    ]

    /// Turkish's own letters and the Latin letter each one follows.
    private static let turkishAfter: [String: String] = [
        "\u{00C7}": "C", "\u{011E}": "G", "\u{0130}": "I", "\u{00D6}": "O", "\u{015E}": "S", "\u{00DC}": "U",
    ]

    /// The place of a Latin section letter, nil for any other section: A–Z in order, Turkish's own letters right after
    /// the letter they follow (only in Turkish).
    func rank(_ key: String) -> Int? {
        let scalars = key.unicodeScalars
        if scalars.count == 1, let u = scalars.first, ("A"..."Z").contains(u) { return Int(u.value - 0x41) * 2 }
        if self == .turkish, let base = Self.turkishAfter[key], let r = Self.plain.rank(base) { return r + 1 }
        return nil
    }
}
