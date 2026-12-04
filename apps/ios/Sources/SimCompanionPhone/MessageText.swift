// Message text handling for the compose field and the conversation list (WS-I). Written for this project (2tell-old's
// MessageText was not available to this workstream). Texts are shown, never logged.

import Foundation
import SimCompanionProtocol

public enum MessageText {
    public enum Encoding: String, Sendable { case gsm7, ucs2 }

    /// How the text would travel as SMS: encoding, number of parts, and room left in the last part.
    /// An estimate for the compose field (the gateway's radio decides); national language shift tables are ignored.
    public struct Segments: Equatable, Sendable {
        public let encoding: Encoding
        public let count: Int
        public let remaining: Int

        public init(encoding: Encoding, count: Int, remaining: Int) {
            self.encoding = encoding
            self.count = count
            self.remaining = remaining
        }
    }

    /// GSM 03.38 default alphabet (one septet each).
    static let gsmBasic: Set<Character> = Set(
        "@£$¥èéùìòÇ\nØø\rÅåΔ_ΦΓΛΩΠΨΣΘΞÆæßÉ !\"#¤%&'()*+,-./0123456789:;<=>?¡ABCDEFGHIJKLMNOPQRSTUVWXYZÄÖÑÜ§¿abcdefghijklmnopqrstuvwxyzäöñüà")
    /// GSM 03.38 extension table (escape + one septet: two each).
    static let gsmExtension: Set<Character> = Set("^{}\\[~]|€\u{0C}")

    public static func segments(_ text: String) -> Segments {
        guard !text.isEmpty else { return Segments(encoding: .gsm7, count: 0, remaining: 160) }
        var septets = 0
        var gsm = true
        for c in text {
            if c == "\r\n" { septets += 2 } else if gsmBasic.contains(c) { septets += 1 } else if gsmExtension.contains(c) { septets += 2 } else { gsm = false; break }
        }
        if gsm {
            if septets <= 160 { return Segments(encoding: .gsm7, count: 1, remaining: 160 - septets) }
            let n = (septets + 152) / 153
            return Segments(encoding: .gsm7, count: n, remaining: n * 153 - septets)
        }
        let units = text.utf16.count
        if units <= 70 { return Segments(encoding: .ucs2, count: 1, remaining: 70 - units) }
        let n = (units + 66) / 67
        return Segments(encoding: .ucs2, count: n, remaining: n * 67 - units)
    }

    /// The catalogue's body-text rule (MESSAGES.md §3): control characters other than TAB, LF and CR removed.
    public static func sanitized(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { u in
            if u == "\t" || u == "\n" || u == "\r" { return true }
            return !(u.value <= 0x1F || (0x7F...0x9F).contains(u.value))
        }))
    }

    /// What the send button sends, or nil when nothing may be sent: the sanitized text, not only white space, and at
    /// most `max_sms_body_chars` code points (the limit the gateway checks).
    public static func sendable(_ text: String) -> String? {
        let s = sanitized(text)
        guard !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              s.unicodeScalars.count <= CatalogueLimits.maxSmsBodyChars else { return nil }
        return s
    }

    /// One line for a conversation row or a notification: white space and line breaks folded to single spaces,
    /// cut at [maxCharacters] with an ellipsis.
    public static func preview(_ text: String, maxCharacters: Int = 80) -> String {
        let folded = sanitized(text).split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard folded.count > maxCharacters, maxCharacters > 1 else { return folded }
        return String(folded.prefix(maxCharacters - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}
