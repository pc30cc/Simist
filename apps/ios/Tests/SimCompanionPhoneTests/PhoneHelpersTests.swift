// Host tests of the WS-I pure helpers. Synthetic data only: fictional numbers in the +1 000 000 000x range,
// made-up texts.

import Foundation
import SimCompanionCommands
import SimCompanionPhone
import SimCompanionProtocol
import Testing

@Suite struct PhoneFormatTests {
    @Test func persianAndArabicIndicDigitsBecomeAscii() {
        #expect(PhoneFormat.asciiDigits("۰۱۲۳۴۵۶۷۸۹") == "0123456789")
        #expect(PhoneFormat.asciiDigits("٠١٢٣٤٥٦٧٨٩") == "0123456789")
        #expect(PhoneFormat.asciiDigits("a۱b") == "a1b")
    }

    @Test func dialStringDropsSeparatorsAndDirectionMarks() {
        #expect(PhoneFormat.dialString(" +1 (000) 000-0001 ") == "+10000000001")
        #expect(PhoneFormat.dialString("\u{2066}+1 000 000 0001\u{2069}") == "+10000000001")
        #expect(PhoneFormat.dialString("۰۰۰ ۰۰۰ ۰۰۰۱") == "0000000001")
        #expect(PhoneFormat.dialString("*100#") == "*100#")
    }

    @Test func aPlusInsideIsNotMovedSilently() {
        #expect(PhoneFormat.dialString("1+0000000001") != "+10000000001")
        #expect(NumberShape.of("1+0000000001") == .invalid)
    }

    @Test func groupingKeepsDigitsAndTheirOrder() {
        #expect(PhoneFormat.grouped("+10000000001") == "+1 000 000 0001")
        #expect(PhoneFormat.grouped("0000000001") == "000 000 0001")
        #expect(PhoneFormat.grouped("12345") == "12345")
        #expect(PhoneFormat.grouped("ACME-INFO") == "ACME-INFO")
        for n in ["+10000000001", "0000000001", "10000000", "+100000000000000000001"] {
            #expect(PhoneFormat.grouped(n).filter { $0 != " " } == n)
            #expect(!PhoneFormat.grouped(n).contains("  "))
        }
    }

    @Test func displayIsolatesNumbersForRightToLeftText() {
        let d = PhoneFormat.display("+10000000001")
        #expect(d.first == PhoneFormat.lri && d.last == PhoneFormat.pdi)
        let s = PhoneFormat.display("InfoSender")
        #expect(s.first == PhoneFormat.fsi && s.last == PhoneFormat.pdi)
        #expect(PhoneFormat.display("") == "")
    }

    @Test func matchKeyJoinsSpellingsOfOneNumber() {
        #expect(PhoneFormat.matchKey("+1 000 000 0001") == PhoneFormat.matchKey("0000000001"))
        #expect(PhoneFormat.matchKey("+10000000001") != PhoneFormat.matchKey("+10000000002"))
        #expect(PhoneFormat.matchKey("InfoSender") == PhoneFormat.matchKey("infosender"))
        #expect(PhoneFormat.matchKey("12345") != PhoneFormat.matchKey("InfoSender"))
    }
}

@Suite struct NumberShapeTests {
    @Test func shapes() {
        #expect(NumberShape.of("") == .empty)
        #expect(NumberShape.of("  ") == .empty)
        #expect(NumberShape.of("+1 000 000 0001") == .dialable("+10000000001"))
        #expect(NumberShape.of("۰۰۰۰۰۰۰۰۰۱") == .dialable("0000000001"))
        #expect(NumberShape.of("*100#") == .serviceCode("*100#"))
        #expect(NumberShape.of("*#06") == .invalidServiceCode)
        #expect(NumberShape.of("0000000001#") == .invalidServiceCode)
        #expect(NumberShape.of("12a4") == .invalid)
        #expect(NumberShape.of(String(repeating: "1", count: 21)) == .invalid)
        #expect(NumberShape.of("*" + String(repeating: "1", count: 31) + "#") == .invalidServiceCode)
    }

    @Test func dialableShapesAreAcceptedByTheCommandClientCharset() {
        // NumberShape and the client must agree, or the UI would offer a call the client refuses.
        for typed in ["+1 000 000 0001", "0000000001", "۰۰۰-۰۰۰-۰۰۰۱", "112"] {
            guard case .dialable(let n) = NumberShape.of(typed) else { Issue.record("not dialable"); continue }
            #expect(n.range(of: #"^\+?[0-9]{1,20}$"#, options: .regularExpression) != nil)
        }
    }

    @Test func repliesOnlyToNumbers() {
        #expect(NumberShape.canReply(to: "+10000000001"))
        #expect(NumberShape.canReply(to: "12345"))
        #expect(!NumberShape.canReply(to: "InfoSender"))
        #expect(!NumberShape.canReply(to: ""))
    }

    @Test func simChoicePrefersTheDefaultForTheUse() {
        var a = SCv1_SimStatus(); a.simRef = Data(repeating: 1, count: 12); a.defaultForSms = true
        var b = SCv1_SimStatus(); b.simRef = Data(repeating: 2, count: 12); b.defaultForCalls = true
        #expect(SimChoice.preferred([a, b], for: .calls)?.simRef == b.simRef)
        #expect(SimChoice.preferred([a, b], for: .sms)?.simRef == a.simRef)
        var c = SCv1_SimStatus(); c.simRef = Data(repeating: 3, count: 12)
        #expect(SimChoice.preferred([c, a], for: .calls)?.simRef == c.simRef)
        #expect(SimChoice.preferred([], for: .sms) == nil)
    }
}

@Suite struct MessageTextTests {
    @Test func gsmSegments() {
        #expect(MessageText.segments("") == .init(encoding: .gsm7, count: 0, remaining: 160))
        #expect(MessageText.segments(String(repeating: "a", count: 160)) == .init(encoding: .gsm7, count: 1, remaining: 0))
        #expect(MessageText.segments(String(repeating: "a", count: 161)) == .init(encoding: .gsm7, count: 2, remaining: 145))
        #expect(MessageText.segments(String(repeating: "a", count: 306)) == .init(encoding: .gsm7, count: 2, remaining: 0))
        // Extension characters take two septets.
        #expect(MessageText.segments(String(repeating: "€", count: 80)) == .init(encoding: .gsm7, count: 1, remaining: 0))
        #expect(MessageText.segments("a\r\nb").encoding == .gsm7)
    }

    @Test func ucs2Segments() {
        #expect(MessageText.segments("سلام").encoding == .ucs2)
        #expect(MessageText.segments(String(repeating: "س", count: 70)) == .init(encoding: .ucs2, count: 1, remaining: 0))
        #expect(MessageText.segments(String(repeating: "س", count: 71)) == .init(encoding: .ucs2, count: 2, remaining: 63))
        // An emoji is two UTF-16 units.
        #expect(MessageText.segments("🙂").remaining == 68)
    }

    @Test func sanitizedKeepsLineBreaksAndDropsControls() {
        #expect(MessageText.sanitized("a\u{0007}b\tc\nd\re\u{0085}f\u{007F}") == "ab\tc\nd\ref")
    }

    @Test func sendable() {
        #expect(MessageText.sendable("") == nil)
        #expect(MessageText.sendable(" \n\t") == nil)
        #expect(MessageText.sendable("\u{0007}") == nil)
        #expect(MessageText.sendable("Test text") == "Test text")
        #expect(MessageText.sendable(String(repeating: "x", count: 4000)) != nil)
        #expect(MessageText.sendable(String(repeating: "x", count: 4001)) == nil)
    }

    @Test func preview() {
        #expect(MessageText.preview("line one\n\nline   two") == "line one line two")
        let p = MessageText.preview(String(repeating: "word ", count: 40), maxCharacters: 20)
        #expect(p.count <= 20 && p.hasSuffix("…"))
        #expect(MessageText.preview("short", maxCharacters: 20) == "short")
    }
}

@Suite struct SyncPacerTests {
    @Test func oneRequestInFlightPerDatasetUntilAnsweredOrTimedOut() {
        var p = SyncPacer()
        let all: (SCv1_SyncDataset) -> Bool = { _ in true }
        #expect(p.due(needs: [.sms, .callLog], wanted: [.sms, .callLog], nowMs: 0, serves: all) == [.sms, .callLog])
        #expect(p.due(needs: [.sms, .callLog], wanted: [.sms, .callLog], nowMs: 1_000, serves: all).isEmpty)
        p.answered(.sms)
        #expect(p.due(needs: [.sms, .callLog], wanted: [.sms, .callLog], nowMs: 2_000, serves: all) == [.sms])
        #expect(p.due(needs: [.callLog], wanted: [.sms, .callLog], nowMs: 15_000, serves: all) == [.callLog])
    }

    @Test func onlyWantedServedAndNeededDatasets() {
        var p = SyncPacer()
        #expect(p.due(needs: [.contacts, .sms], wanted: [.sms], nowMs: 0, serves: { $0 != .sms }).isEmpty)
        #expect(p.due(needs: [.contacts], wanted: [.sms, .callLog], nowMs: 0, serves: { _ in true }).isEmpty)
    }

    @Test func capPerSessionAndMoreOnRequest() {
        var p = SyncPacer()
        p.maxPagesPerSession = 2
        for i in 0..<2 {
            #expect(p.due(needs: [.sms], wanted: [.sms], nowMs: UInt64(i), serves: { _ in true }) == [.sms])
            p.answered(.sms)
        }
        #expect(p.due(needs: [.sms], wanted: [.sms], nowMs: 10, serves: { _ in true }).isEmpty)
        #expect(p.reachedCap(.sms))
        p.allowMore(.sms)
        #expect(p.due(needs: [.sms], wanted: [.sms], nowMs: 11, serves: { _ in true }) == [.sms])
        p.notSent(.sms)
        #expect(p.due(needs: [.sms], wanted: [.sms], nowMs: 12, serves: { _ in true }) == [.sms])
        p.reset()
        #expect(!p.reachedCap(.sms))
    }
}
