// Which contact a phone number belongs to, for the names shown for numbers: the Android phone's contacts
// (`ConversationStore`) and, when the person turned it on, this iPhone's own Contacts (`ConversationStore.localNames`).
// Pure: no contact store, no locale database; numbers and names are never stored or logged here.
//
// Both numbers are reduced to `+?[0-9*#]+` first: every decimal digit as ASCII (Persian ۰–۹, Arabic-Indic ٠–٩, full
// width ０–９), separators dropped (spaces of every kind, dashes and hyphens, brackets, dots, slashes, direction and
// other format marks), a pause or wait (`,` `;`) and what follows cut off. A `+` that is not first, a letter or any
// other sign makes the text no number (an alphanumeric sender never gets a contact's name).
//
// Strong match, the same number:
// - the same digits as written: the only match of a short code (at most `shortCodeMaxDigits` digits) and of a service
//   code (with `*` or `#`);
// - the same full international number: a `+` or an international prefix ("00" everywhere; "011" in the NANP, "0011" in
//   Australia, "010" in Japan, "001"/"002" in South Korea, "810" in Russia and Kazakhstan) with the country code (a
//   trunk "0" kept after it, "+90 (0) 555 …", dropped where the country drops it: no Turkish, Iranian, British, …
//   national significant number starts with 0; Italy's "+39 06 …" keeps it), or a
//   national number expanded with the region's calling code: its trunk prefix dropped ("0555 012 34 56" in Turkey is
//   +90 555 012 34 56; "8 9…" in Russia; "06 …" in Hungary), written without it ("555 012 34 56"), or written with the
//   country's own code but no "+" ("90 555 012 34 56"); in the NANP ten digits, or eleven starting with 1; in a
//   country without a trunk prefix the national number as written (Italy's "06 …" is +39 06 …).
// Weak match, used only when no contact matches strongly and every contact so matched has the same name
// (`ContactNameIndex`): a national number written with the trunk "0" (at least `weakMinDigits` digits after it)
// against an international number of another country that also writes its national numbers with the trunk "0", whose
// whole national significant number is exactly those digits. The protocol does not carry the Android phone's SIM
// country, so national numbers are expanded with this iPhone's region; the weak match keeps the name of a contact
// saved as "0555 012 34 56" for "+90 555 012 34 56" on an iPhone set to another region. It is never made between two
// international numbers (different country codes are different numbers), never with a NANP number (never written with
// a leading 0), and never in a region whose national numbers keep or replace that 0 (Italy, Spain, Russia, …).
// Never a match on a suffix alone: "+1 555 012 3456" and "+90 555 012 34 56" end in the same ten digits and are
// different numbers.

import Foundation

/// A phone number as `ContactNumberMatch` compares it. Memory only; never stored or logged.
public struct ContactNumber: Hashable, Sendable {
    /// The number reduced to `+?[0-9*#]+` (`ContactNumberMatch.reduced`).
    public let written: String
    /// The full international numbers it stands for, as digits (country code then national significant number, no
    /// "+"): one for a number written with "+" or an international prefix, one or two for a national number in a known
    /// region, none for a short code, a service code or a national number of an unknown country.
    public let international: [String]
    /// A national number written with the trunk "0": the digits after it (at least `ContactNumberMatch.weakMinDigits`),
    /// for the weak match; nil otherwise.
    public let afterTrunk: String?
}

public enum ContactNumberMatch {
    public enum Strength: Int, Comparable, Sendable {
        /// A national number of uncertain country against an international one with that national number.
        case weak = 1
        /// The same number.
        case strong = 2

        public static func < (a: Strength, b: Strength) -> Bool { a.rawValue < b.rawValue }
    }

    /// A number of at most this many digits without "+" or an international prefix is a short code: it matches only
    /// the same digits.
    public static let shortCodeMaxDigits = 6
    /// The weak match needs at least this many digits after the trunk "0": a whole national significant number, never
    /// a local number or a fragment.
    public static let weakMinDigits = 9
    /// A full international number has at least this many digits (country code included).
    static let internationalMinDigits = 7
    /// More digits than a destination may carry (`NumberShape`, MESSAGES.md §3): not a phone number.
    static let maxDigits = 20

    /// [raw] as compared, or nil when it is not a phone number (letters, a misplaced "+", no digit, too long).
    /// [region]: ISO 3166 code whose national numbering applies to a number written without a country code (this
    /// iPhone's region; the Android phone's SIM country is not known to the iPhone); nil or a region without a plan
    /// here: national numbers have no country.
    public static func number(_ raw: String, region: String?) -> ContactNumber? {
        guard let written = reduced(raw) else { return nil }
        let short = ContactNumber(written: written, international: [], afterTrunk: nil)
        if written.contains("*") || written.contains("#") { return short }
        let plus = written.hasPrefix("+")
        let digits = plus ? String(written.dropFirst()) : written
        guard !digits.isEmpty, digits.count <= maxDigits else { return nil }
        let plan = region.flatMap { NumberPlan.of($0) }
        if plus { return international(written, digits) }
        for prefix in (plan?.internationalPrefixes ?? []) + ["00"] where digits.hasPrefix(prefix) {
            return international(written, String(digits.dropFirst(prefix.count)))
        }
        if digits.count <= shortCodeMaxDigits { return short }
        // The weak match only where a leading 0 is a trunk prefix, or cannot be national (NANP), or nothing is known.
        let trunkZeroRegion = plan.map { $0.trunk == .prefix("0") || $0.trunk == .nanp } ?? true
        let afterTrunk = trunkZeroRegion && digits.hasPrefix("0") && digits.count - 1 >= weakMinDigits
            ? String(digits.dropFirst()) : nil
        return ContactNumber(written: written, international: plan?.international(digits) ?? [], afterTrunk: afterTrunk)
    }

    /// How well [a] and [b] match; nil when they are different numbers (or either is no phone number).
    public static func strength(_ a: ContactNumber, _ b: ContactNumber) -> Strength? {
        if a.written == b.written { return .strong }
        if a.international.contains(where: b.international.contains) { return .strong }
        if weak(a.afterTrunk, b.international) || weak(b.afterTrunk, a.international) { return .weak }
        return nil
    }

    /// How well the numbers [a] and [b] match under [region] (`number(_:region:)`).
    public static func strength(_ a: String, _ b: String, region: String?) -> Strength? {
        guard let x = number(a, region: region), let y = number(b, region: region) else { return nil }
        return strength(x, y)
    }

    /// The first of [candidates] with a number that matches [number] strongly; else the first with a weak match when
    /// every candidate that matches weakly has the same [name]; else nil. For short lists (a row's info button); the
    /// name lookups use `ContactNameIndex`.
    public static func first<T>(matching number: String, region: String?, in candidates: [T],
                                numbers: (T) -> [String], name: (T) -> String) -> T? {
        guard let q = Self.number(number, region: region) else { return nil }
        var weakFirst: T?
        var weakNames = Set<String>()
        for c in candidates {
            var best: Strength?
            for n in numbers(c) {
                guard let other = Self.number(n, region: region), let s = strength(q, other) else { continue }
                best = max(best ?? s, s)
            }
            if best == .strong { return c }
            if best == .weak {
                if weakFirst == nil { weakFirst = c }
                weakNames.insert(name(c))
            }
        }
        return weakNames.count == 1 ? weakFirst : nil
    }

    // MARK: Reading a number

    /// [raw] reduced to `+?[0-9*#]+`: decimal digits of any script as ASCII, separators dropped, cut at a pause or wait
    /// (`,` `;`). Nil when it holds anything else (a letter, a "+" that is not first, another sign) or no digit.
    public static func reduced(_ raw: String) -> String? {
        var out = String.UnicodeScalarView()
        var hasDigit = false
        for u in raw.unicodeScalars {
            if u == "," || u == ";" { break } // a pause or a wait: dialled once the call is up, not part of the number
            if let d = asciiDigit(u) {
                out.append(d)
                hasDigit = true
                continue
            }
            switch u {
            case "+", "\u{FF0B}":
                guard out.isEmpty else { return nil }
                out.append("+")
            case "*", "\u{FF0A}": out.append("*")
            case "#", "\u{FF03}": out.append("#")
            default:
                guard isSeparator(u) else { return nil }
            }
        }
        return hasDigit ? String(out) : nil
    }

    /// A decimal digit of any script as its ASCII digit.
    static func asciiDigit(_ u: Unicode.Scalar) -> Unicode.Scalar? {
        if ("0"..."9").contains(u) { return u }
        guard u.properties.numericType == .decimal, let v = u.properties.numericValue, v >= 0, v <= 9 else { return nil }
        return Unicode.Scalar(UInt8(v) + 0x30)
    }

    /// Spaces, dashes and hyphens, brackets, dots, slashes, controls and format marks (direction marks, isolates,
    /// zero-width characters, the byte order mark).
    static func isSeparator(_ u: Unicode.Scalar) -> Bool {
        switch u.properties.generalCategory {
        case .spaceSeparator, .lineSeparator, .paragraphSeparator, .control, .format,
             .dashPunctuation, .openPunctuation, .closePunctuation:
            return true
        default:
            return [".", "/", "\u{00B7}", "\u{2027}", "\u{2212}", "\u{FF0E}", "\u{FF0F}"].contains(u)
        }
    }

    /// [digits] after "+" or an international prefix. A trunk "0" kept after the code of a country that drops it
    /// ("+90 (0) 555 …", "+44 (0)20 …") is dropped: no national significant number of those countries starts with 0.
    private static func international(_ written: String, _ digits: String) -> ContactNumber {
        guard digits.count >= internationalMinDigits, let cc = PhoneFormat.countryCode(of: digits) else {
            return ContactNumber(written: written, international: [], afterTrunk: nil)
        }
        let rest = digits.dropFirst(cc.count)
        let full = NumberPlan.trunkZeroCodes.contains(cc) && rest.hasPrefix("0") ? cc + rest.dropFirst() : digits
        return ContactNumber(written: written, international: full.count >= internationalMinDigits ? [full] : [],
                             afterTrunk: nil)
    }

    // MARK: The weak match

    /// [afterTrunk] is the whole national significant number of one of [internationals], of a country that writes its
    /// national numbers with the trunk "0".
    private static func weak(_ afterTrunk: String?, _ internationals: [String]) -> Bool {
        guard let afterTrunk else { return false }
        return internationals.contains { trunkZeroSignificant($0) == afterTrunk }
    }

    /// The national significant number of the full international number [international], when its country writes
    /// national numbers with the trunk "0" (`NumberPlan`); nil for any other country (NANP, no trunk prefix, unknown).
    public static func trunkZeroSignificant(_ international: String) -> String? {
        guard let cc = PhoneFormat.countryCode(of: international), NumberPlan.trunkZeroCodes.contains(cc) else {
            return nil
        }
        return String(international.dropFirst(cc.count))
    }
}

/// How a country writes national numbers, for `ContactNumberMatch`: its calling code, its trunk prefix and its
/// international prefixes besides "00". Only countries whose rules are certain are listed; a region not listed (or
/// none) leaves national numbers without a country.
struct NumberPlan: Sendable {
    enum Trunk: Equatable, Sendable {
        /// North American Numbering Plan: ten digits, or eleven starting with the trunk "1".
        case nanp
        /// A trunk prefix dropped in front of the national significant number.
        case prefix(String)
        /// No trunk prefix: the national number as written is the national significant number (a leading 0 stays).
        case none
    }

    let cc: String
    let trunk: Trunk
    /// International prefixes besides "00", tried first.
    let internationalPrefixes: [String]

    /// The full international numbers a national number [digits] (more than a short code, no "+") stands for.
    func international(_ digits: String) -> [String] {
        switch trunk {
        case .nanp:
            if digits.count == 10 { return ["1" + digits] }
            if digits.count == 11, digits.hasPrefix("1") { return [digits] }
            return [] // a seven-digit local number: the same digits only
        case .prefix(let t) where digits.hasPrefix(t):
            return [cc + digits.dropFirst(t.count)]
        case .prefix, .none:
            var out = [cc + digits]
            // The country's own code written without "+" ("90 555 012 34 56"): only with a whole number after it.
            if digits.hasPrefix(cc), digits.count - cc.count >= ContactNumberMatch.weakMinDigits - 1 { out.append(digits) }
            return out
        }
    }

    static func of(_ region: String) -> NumberPlan? { plans[region.lowercased()] }

    /// Calling codes of countries that write national numbers with the trunk "0" (the weak match's other side).
    static let trunkZeroCodes: Set<String> = Set(trunkZero.values)

    private static let nanp = ["us", "ca", "pr", "vi", "gu", "as", "mp", "ag", "ai", "bb", "bm", "bs", "dm", "do", "gd",
                               "jm", "kn", "ky", "lc", "ms", "sx", "tc", "tt", "vc", "vg"]

    /// Trunk prefix "0".
    private static let trunkZero: [String: String] = [
        "tr": "90", "ir": "98", "gb": "44", "de": "49", "fr": "33", "nl": "31", "be": "32", "ch": "41", "at": "43",
        "se": "46", "fi": "358", "ie": "353", "ro": "40", "bg": "359", "rs": "381", "hr": "385", "si": "386",
        "ba": "387", "mk": "389", "al": "355", "me": "382", "sk": "421", "ua": "380", "md": "373", "ge": "995",
        "am": "374", "az": "994", "ae": "971", "sa": "966", "il": "972", "jo": "962", "lb": "961", "sy": "963",
        "iq": "964", "ye": "967", "eg": "20", "ly": "218", "dz": "213", "ma": "212", "sd": "249", "ng": "234",
        "gh": "233", "ke": "254", "et": "251", "tz": "255", "ug": "256", "za": "27", "af": "93", "pk": "92",
        "in": "91", "bd": "880", "lk": "94", "np": "977", "cn": "86", "jp": "81", "kr": "82", "tw": "886",
        "th": "66", "my": "60", "id": "62", "ph": "63", "vn": "84", "mm": "95", "kg": "996", "au": "61", "nz": "64",
        "ar": "54", "pe": "51", "ve": "58", "ec": "593",
    ]

    /// No trunk prefix: the national number is dialled as written after the country code.
    private static let noTrunk: [String: String] = [
        "it": "39", "va": "39", "sm": "378", "es": "34", "pt": "351", "gr": "30", "dk": "45", "no": "47",
        "is": "354", "lu": "352", "mt": "356", "cy": "357", "ee": "372", "lv": "371", "cz": "420", "pl": "48",
        "qa": "974", "bh": "973", "om": "968", "kw": "965", "sg": "65", "hk": "852", "mo": "853", "mx": "52",
        "tn": "216",
    ]

    private static let otherIDD: [String: [String]] = [
        "au": ["0011"], "jp": ["010"], "kr": ["001", "002"], "ru": ["810"], "kz": ["810"],
    ]

    private static let plans: [String: NumberPlan] = {
        var out: [String: NumberPlan] = [:]
        for r in nanp { out[r] = NumberPlan(cc: "1", trunk: .nanp, internationalPrefixes: ["011"]) }
        for (r, cc) in trunkZero { out[r] = NumberPlan(cc: cc, trunk: .prefix("0"), internationalPrefixes: otherIDD[r] ?? []) }
        for (r, cc) in noTrunk { out[r] = NumberPlan(cc: cc, trunk: .none, internationalPrefixes: []) }
        for r in ["ru", "kz"] { out[r] = NumberPlan(cc: "7", trunk: .prefix("8"), internationalPrefixes: otherIDD[r] ?? []) }
        out["hu"] = NumberPlan(cc: "36", trunk: .prefix("06"), internationalPrefixes: [])
        return out
    }()
}

/// Names for numbers from one contact source (the Android phone's contacts, or this iPhone's), matched by
/// `ContactNumberMatch`: a number gets the name of the first entry, in the order given, with a strong match; without
/// one, the name of the entries with a weak match when they all have the same name; else none. Built once per list and
/// region; a lookup is a few dictionary reads. Memory only; never stored or logged.
public struct ContactNameIndex: Sendable {
    public struct Entry: Equatable, Sendable {
        /// The name shown for the entry's numbers; an entry without one is left out.
        public let name: String
        /// Its numbers as stored.
        public let numbers: [String]

        public init(name: String, numbers: [String]) {
            self.name = name
            self.numbers = numbers
        }
    }

    /// The region the numbers were read under.
    public let region: String?
    /// Entries with a name and at least one phone number.
    public let count: Int
    private let names: [String]
    private let byWritten: [String: Int]
    private let byInternational: [String: Int]
    /// Entries' international numbers of trunk-"0" countries by their national significant number (weak match).
    private let bySignificant: [String: [Int]]
    /// Entries' national numbers written with the trunk "0", by the digits after it (weak match).
    private let byAfterTrunk: [String: [Int]]

    public init(_ entries: [Entry] = [], region: String? = nil) {
        self.region = region
        var names: [String] = []
        var byWritten: [String: Int] = [:]
        var byInternational: [String: Int] = [:]
        var bySignificant: [String: [Int]] = [:]
        var byAfterTrunk: [String: [Int]] = [:]
        for e in entries where !e.name.isEmpty {
            let numbers = e.numbers.compactMap { ContactNumberMatch.number($0, region: region) }
            guard !numbers.isEmpty else { continue }
            let i = names.count
            names.append(e.name)
            for n in numbers {
                if byWritten[n.written] == nil { byWritten[n.written] = i }
                for d in n.international {
                    if byInternational[d] == nil { byInternational[d] = i }
                    if let s = ContactNumberMatch.trunkZeroSignificant(d) { bySignificant[s, default: []].append(i) }
                }
                if let t = n.afterTrunk { byAfterTrunk[t, default: []].append(i) }
            }
        }
        self.names = names
        self.byWritten = byWritten
        self.byInternational = byInternational
        self.bySignificant = bySignificant
        self.byAfterTrunk = byAfterTrunk
        count = names.count
    }

    public var isEmpty: Bool { count == 0 }

    /// The name for [number], or nil (no match, an ambiguous weak match, or no phone number).
    public func name(for number: String) -> String? {
        guard count > 0, !number.isEmpty, let q = ContactNumberMatch.number(number, region: region) else { return nil }
        var strong = byWritten[q.written]
        for d in q.international {
            if let i = byInternational[d], i < (strong ?? .max) { strong = i }
        }
        if let strong { return names[strong] }
        var weak = Set<Int>()
        if let t = q.afterTrunk { weak.formUnion(bySignificant[t] ?? []) }
        for d in q.international {
            if let s = ContactNumberMatch.trunkZeroSignificant(d) { weak.formUnion(byAfterTrunk[s] ?? []) }
        }
        let found = Set(weak.map { names[$0] })
        return found.count == 1 ? found.first : nil
    }
}
