// Phone numbers as the iPhone shows and reads them (WS-I). Written for this project; 2tell-old's PhoneFormat was
// not available to this workstream (see docs/workstreams/WS-I.md §2), so nothing here is copied.
//
// Pure: no locale database, no contact lookup. Numbers are shown, never logged.

import Foundation

public enum PhoneFormat {
    /// Left-to-right isolate (U+2066 … U+2069): a number keeps its digit order inside Persian (RTL) text.
    public static let lri: Character = "\u{2066}"
    /// First-strong isolate (U+2068 … U+2069): an alphanumeric sender id keeps its own direction.
    public static let fsi: Character = "\u{2068}"
    public static let pdi: Character = "\u{2069}"

    /// Persian (U+06F0–U+06F9) and Arabic-Indic (U+0660–U+0669) digits as ASCII; everything else unchanged.
    public static func asciiDigits(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for u in s.unicodeScalars {
            switch u.value {
            case 0x06F0...0x06F9: out.append(Unicode.Scalar(u.value - 0x06F0 + 0x30)!)
            case 0x0660...0x0669: out.append(Unicode.Scalar(u.value - 0x0660 + 0x30)!)
            default: out.append(u)
            }
        }
        return String(out)
    }

    /// What the user typed or pasted, reduced to the dial characters `0-9 + * #`: ASCII digits, separators
    /// (space, no-break space, `-`, `.`, `(`, `)`, `/`) and direction marks dropped. A `+` is kept only first.
    /// Other characters are kept, so that `NumberShape` can call the input invalid instead of guessing.
    public static func dialString(_ typed: String) -> String {
        let separators: Set<Unicode.Scalar> = [" ", "\u{00A0}", "\u{202F}", "-", ".", "(", ")", "/", "\t", "\n",
                                                "\u{200E}", "\u{200F}", "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}",
                                                "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}", "\u{202E}"]
        var out = String.UnicodeScalarView()
        for u in asciiDigits(typed.trimmingCharacters(in: .whitespacesAndNewlines)).unicodeScalars {
            if separators.contains(u) { continue }
            if u == "+" && !out.isEmpty { out.append("x"); continue } // a + inside: invalid, never silently moved
            out.append(u)
        }
        return String(out)
    }

    /// A number grouped for reading: the last four digits, then groups of three from the right
    /// (`+10000000001` → `+1 000 000 0001`). Short codes (up to six digits) and anything that is not
    /// `+?[0-9]+` are returned unchanged.
    public static func grouped(_ number: String) -> String {
        let plus = number.hasPrefix("+")
        let digits = plus ? String(number.dropFirst()) : number
        guard digits.count > 6, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return number }
        var groups: [Substring] = []
        var rest = Substring(digits)
        groups.insert(rest.suffix(4), at: 0)
        rest = rest.dropLast(4)
        while !rest.isEmpty {
            let take = min(3, rest.count)
            groups.insert(rest.suffix(take), at: 0)
            rest = rest.dropLast(take)
        }
        return (plus ? "+" : "") + groups.joined(separator: " ")
    }

    /// For display in any language: a number is grouped and wrapped in a left-to-right isolate; an alphanumeric
    /// sender id (or a short code) in a first-strong isolate. Empty in, empty out (the caller shows "unknown").
    /// [region]: ISO 3166 code whose national plan applies (`format(_:region:)`, adopted from Tether); when no plan
    /// groups the number, this file's own grouping is used.
    public static func display(_ address: String, region: String? = nil) -> String {
        guard !address.isEmpty else { return "" }
        let n = dialString(address)
        if n.range(of: #"^\+?[0-9*#]+$"#, options: .regularExpression) != nil {
            let planned = format(n, region: region)
            return String(lri) + (planned != n ? planned : grouped(n)) + String(pdi)
        }
        return String(fsi) + address + String(pdi)
    }

    /// A key that treats the same number in different spellings as one conversation: the last ten digits when the
    /// address is a number (`+1 000 000 0001` and `0000000001` match), the lower-cased address otherwise.
    /// Only for grouping in memory; never stored or logged.
    public static func matchKey(_ address: String) -> String {
        let n = dialString(address)
        if n.range(of: #"^\+?[0-9]+$"#, options: .regularExpression) != nil {
            let digits = n.filter(\.isNumber)
            return "n:" + String(digits.suffix(10))
        }
        return "a:" + address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
