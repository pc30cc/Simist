// Adapted from Tether 1.3.3 (MIT, d1f97d3; same code as 2tell-old b5998b5): ios/TetherCore/Sources/TetherCore/Util.swift (OTPExtractor, PhoneNumber, SearchText only)
// Copyright (c) 2026 The Tether authors. MIT licence: THIRD_PARTY_NOTICES.
// Changes: only these three enums are taken; the rest of Util.swift (jitter buffer, link helpers) is not.
import Foundation

/// Finds a one-time code in an SMS body (4–8 digits, preferring ones near "code"-like words).
public enum OTPExtractor {
    /// Words that announce a one-time code (lower-cased; Persian with and without hamza / ZWNJ variants).
    static let keywords = ["code", "otp", "pin", "password", "passcode", "verification", "one-time", "one time", "security code",
                           "کد", "رمز", "تایید", "تأیید", "پویا", "یکبار", "یک بار", "یک‌بار", "کلمه عبور", "گذرواژه"]
    /// Words that mark the number next to them as something else (money, balance, card, date, time, phone).
    static let notCode = ["ریال", "تومان", "مبلغ", "مانده", "موجودی", "برداشت", "واریز", "rial", "toman", "irr", "amount",
                          "balance", "usd", "$", "€", "کارت", "card", "حساب", "account", "تاریخ", "date", "ساعت", "time", "ثانیه",
                          "دقیقه", "seconds", "minutes", "sec", "min", "تلفن", "phone", "tel"]

    static let units = ["ریال", "تومان", "rial", "toman", "irr", "usd", "$", "€", "ثانیه", "دقیقه", "sec", "min"]

    public static func extract(_ text: String) -> String? { find(text)?.code }

    /// The one-time code in a message and where it is (UTF-16 range in the original string), or nil.
    ///
    /// Candidates are 4–8 digit runs (or 3+3 groups such as "123-456") that are not part of a longer number,
    /// a masked card ("6037**1234"), a date / time ("1403/08/30", "14:35") or a decimal / grouped amount
    /// ("1,250,000"). The message must contain a code keyword; the candidate nearest after a keyword wins,
    /// 5–6 digits preferred, and numbers next to money / card / date / time words are skipped.
    public static func find(_ text: String) -> (code: String, range: NSRange)? {
        let normalized = normalizeDigits(text)
        let lower = normalized.lowercased() as NSString
        var keywordEnds: [Int] = []
        var keywordStarts: [Int] = []
        for k in keywords {
            var search = NSRange(location: 0, length: lower.length)
            while true {
                let r = lower.range(of: k, options: [], range: search)
                if r.location == NSNotFound { break }
                keywordStarts.append(r.location); keywordEnds.append(NSMaxRange(r))
                search = NSRange(location: NSMaxRange(r), length: lower.length - NSMaxRange(r))
            }
        }
        guard !keywordEnds.isEmpty else { return nil }
        let ns = normalized as NSString
        var best: (score: Int, code: String, range: NSRange)?
        for m in candidate.matches(in: normalized, range: NSRange(location: 0, length: ns.length)) {
            let r = m.range
            let code = ns.substring(with: r).filter(\.isNumber)
            guard (4...8).contains(code.count) else { continue }
            // Context: ~14 characters on each side.
            let before = lower.substring(with: NSRange(location: max(0, r.location - 14), length: min(14, r.location)))
            let afterStart = NSMaxRange(r)
            let after = lower.substring(with: NSRange(location: afterStart, length: min(14, lower.length - afterStart)))
            // Bank texts are one field per line: context stops at a line break.
            let nearBefore = String(before.suffix(9).split(separator: "\n", omittingEmptySubsequences: false).last ?? "")
            let nearAfter = String(after.prefix(9).split(separator: "\n", omittingEmptySubsequences: false).first ?? "")
            // Labels come before a number ("مبلغ", "card", "date"); units after it ("ریال", "seconds").
            if notCode.contains(where: { nearBefore.contains($0) }) || units.contains(where: { nearAfter.contains($0) }) {
                // …unless a code keyword sits right before the number ("رمز: 1234 مبلغ" still is a code).
                if !keywordEnds.contains(where: { r.location - $0 >= 0 && r.location - $0 <= 4 }) { continue }
            }
            var score = (5...6).contains(code.count) ? 3 : 1
            if let d = keywordEnds.map({ r.location - $0 }).filter({ $0 >= 0 }).min() { score += d <= 3 ? 6 : d <= 30 ? 4 : 1 }
            if let d = keywordStarts.map({ $0 - NSMaxRange(r) }).filter({ $0 >= 0 }).min(), d <= 30 { score += 2 } // "123456 is your code"
            if best == nil || score > best!.score { best = (score, code, r) }
        }
        return best.map { ($0.code, $0.range) }
    }

    private static let candidate = try! NSRegularExpression(pattern:
        // Not glued to other digits, masks, dates, times, decimals or thousands separators.
        "(?<![\\d*/:.,،٫٬])(?<!\\d[-\\s])(?:\\d{3}[-\\s]\\d{3}|\\d{4,8})(?![\\d*/:٫٬])(?![.,،]\\d)(?![-\\s]\\d)")

    /// Converts Persian and Arabic-Indic digits to ASCII.
    public static func normalizeDigits(_ s: String) -> String {
        var out = ""
        for scalar in s.unicodeScalars {
            switch scalar.value {
            case 0x06F0...0x06F9: out.unicodeScalars.append(Unicode.Scalar(scalar.value - 0x06F0 + 0x30)!)
            case 0x0660...0x0669: out.unicodeScalars.append(Unicode.Scalar(scalar.value - 0x0660 + 0x30)!)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }
}

/// Normalises phone numbers for matching contacts to SMS / calls.
public enum PhoneNumber {
    public static func digits(_ s: String) -> String {
        OTPExtractor.normalizeDigits(s).filter { $0.isNumber || $0 == "+" }
    }

    /// Last 9 digits; good enough to match "+98912…" with "0912…".
    public static func matchKey(_ s: String) -> String {
        let d = digits(s).filter(\.isNumber)
        return String(d.suffix(9))
    }
}

/// Search as people type it: case, accents and Arabic / Persian letter variants (ي/ی, ك/ک, ة/ه, ZWNJ) do not
/// matter, and a number matches in any notation ("0912…" finds "+98 912…", Persian digits work).
public enum SearchText {
    public static func fold(_ s: String) -> String {
        var t = s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        for (a, b) in [("ي", "ی"), ("ى", "ی"), ("ك", "ک"), ("ة", "ه"), ("أ", "ا"), ("إ", "ا"), ("آ", "ا"), ("\u{200C}", ""), ("\u{200F}", "")] {
            t = t.replacingOccurrences(of: a, with: b)
        }
        return t
    }

    /// Digits of a typed number without a trunk prefix ("0") or the Iranian country code, so notations meet.
    public static func numberCore(_ s: String) -> String {
        var d = PhoneNumber.digits(s).filter(\.isNumber)
        if d.hasPrefix("0098") { d.removeFirst(4) } else if d.hasPrefix("98") && d.count > 10 { d.removeFirst(2) }
        while d.hasPrefix("0") { d.removeFirst() }
        return d
    }

    /// True when `query` matches any of the names or numbers.
    public static func matches(_ query: String, names: [String], numbers: [String]) -> Bool {
        let q = fold(query.trimmingCharacters(in: .whitespaces))
        if q.isEmpty { return true }
        if names.contains(where: { fold($0).contains(q) }) { return true }
        let qd = numberCore(query)
        guard qd.count >= 2, query.contains(where: { $0.isNumber }) else { return false }
        return numbers.contains { numberCore($0).contains(qd) }
    }
}
