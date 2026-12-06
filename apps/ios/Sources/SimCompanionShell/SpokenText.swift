// What a screen reader reads for a text message in the shell (COPY-RULES.md section 5: "screen readers never read the
// code"; MASTER_SPEC.txt section 22; D17-UI-PLAN.md section 5): a one-time code is read as a word ("one-time code",
// `ShellKey.spokenCode`), never as its digits. The bubble (ShellBubble.swift) and the conversation row
// (ThreadListView.swift) use it as their accessibility label; the text on screen is unchanged, and "Copy code" stays an
// explicit action whose label has no digits (`BubbleAction`). U9 review R2.
//
// - Every copy of the code in the text is replaced, not only the one `OTPExtractor` marked: "123-456", "123 456" and
//   Persian or Arabic-Indic digits included. A copy inside a phone number, link or e-mail address is part of that
//   item, not the code, and is left as it is.
// - Nil when the text holds no code: the view then keeps the text's own label (its links stay links).

import Foundation
import SimCompanionPhone

public enum SpokenText {
    /// The parsed message ([parsed], `MessageText.parse`) as read out, every one-time code replaced by [codeWord]; nil
    /// when it holds none.
    public static func message(_ parsed: ParsedMessage, codeWord: String) -> String? {
        var codes: [String] = []
        var marked: [NSRange] = []
        var others: [NSRange] = []
        for e in parsed.entities {
            if case .code(let c) = e.kind {
                codes.append(c)
                marked.append(e.range)
            } else {
                others.append(e.range)
            }
        }
        return redacting(parsed.text, codes: codes, marked: marked, keep: others, codeWord: codeWord)
    }

    /// [text] with every copy of the codes in [codes] (digits only, as `OTPExtractor` gives them) replaced by
    /// [codeWord]; [marked]: ranges already known to be a code; [keep]: ranges of other items left as they are. Nil
    /// when nothing was replaced.
    public static func redacting(_ text: String, codes: [String], marked: [NSRange] = [], keep: [NSRange] = [],
                                 codeWord: String) -> String? {
        let wanted = Set(codes.filter { !$0.isEmpty })
        guard !wanted.isEmpty else { return nil }
        // Persian and Arabic-Indic digits are one UTF-16 unit like ASCII ones, so ranges carry over.
        let normalized = OTPExtractor.normalizeDigits(text) as NSString
        var cuts = marked.filter { $0.location != NSNotFound && NSMaxRange($0) <= normalized.length }
        for m in digitRun.matches(in: normalized as String, range: NSRange(location: 0, length: normalized.length)) {
            let digits = normalized.substring(with: m.range).filter(\.isNumber)
            guard wanted.contains(digits),
                  !keep.contains(where: { NSIntersectionRange($0, m.range).length > 0 }) else { continue }
            cuts.append(m.range)
        }
        guard !cuts.isEmpty else { return nil }
        // Overlapping ranges become one; replaced from the end so the earlier ranges stay valid.
        var merged: [NSRange] = []
        for r in cuts.sorted(by: { $0.location < $1.location }) {
            if let last = merged.last, r.location <= NSMaxRange(last) {
                merged[merged.count - 1] = NSUnionRange(last, r)
            } else {
                merged.append(r)
            }
        }
        let out = NSMutableString(string: text)
        for r in merged.reversed() { out.replaceCharacters(in: r, with: codeWord) }
        return out as String
    }

    /// A run of digits that can be a code: 4 to 8 digits, or two groups of three joined by a space or a dash, not
    /// glued to other digits.
    private static let digitRun = try! NSRegularExpression(
        pattern: "(?<![0-9])(?:[0-9]{3}[-\\s][0-9]{3}|[0-9]{4,8})(?![0-9])")
}
