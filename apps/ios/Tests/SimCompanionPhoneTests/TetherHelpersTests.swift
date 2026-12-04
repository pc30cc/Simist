// Tests of the helpers adopted from Tether 1.3.3 (MIT, d1f97d3; same code as 2tell-old b5998b5), written for this
// project after Tether's own tests (PhoneFormatTests, PhoneFormatTableTests, MessageTextTests, NumberDetectionTests).
// Synthetic data only: Tether's realistic-looking mobile numbers are replaced by zero-filled ones, the US 555-01xx
// range and the UK drama range; message texts are made up.

import Foundation
import SimCompanionPhone
import Testing

@Suite struct TetherPhoneFormatTests {
    private func f(_ s: String, _ r: String? = nil) -> String { PhoneFormat.format(s, region: r) }

    @Test func international() {
        #expect(f("+989120000000") == "+98 912 000 0000")
        #expect(f("+982100000000") == "+98 21 0000 0000")
        #expect(f("+15550100001") == "+1 (555) 010-0001")
        #expect(f("+10000000001") == "+1 (000) 000-0001")
        #expect(f("+447700900123") == "+44 7700 900123")
        #expect(f("+4915100000000") == "+49 151 00000000")
        #expect(f("+33600000000") == "+33 6 00 00 00 00")
        #expect(f("+905300000000") == "+90 530 000 00 00")
        #expect(f("+971500000000") == "+971 50 000 0000")
        #expect(f("+3540000000") == "+354 000 0000")
        #expect(f("00989120000000") == "+98 912 000 0000")
        #expect(f("+98 912-000 0000") == "+98 912 000 0000")
    }

    @Test func national() {
        #expect(f("09120000000", "ir") == "0912 000 0000")
        #expect(f("02100000000", "IR") == "021 0000 0000")
        #expect(f("5550100001", "us") == "(555) 010-0001")
        #expect(f("15550100001", "us") == "1 (555) 010-0001")
        #expect(f("07700900123", "gb") == "07700 900123")
        #expect(f("09120000000") == "09120000000") // region unknown
        #expect(f("09120000000", "zz") == "09120000000")
    }

    @Test func passThrough() {
        for s in ["*#06#", "*100#", "#31#0912", "Carrier", "Bank-Info", "10000000", "112", "5555", "123456", "", "+", "+9",
                  "0912", "۰۹۱۲۰۰۰۰۰۰۰", "+98 912 000 0000 ext 2"] {
            #expect(f(s, "ir") == s)
            #expect(f(s, "us") == s)
        }
        #expect(f("+989120000000000000") == "+98 9120000000000000") // longer than the plan
    }

    @Test func asYouTypeAndIdempotent() {
        let typed = "+989120000001"
        let steps = (1...typed.count).map { f(String(typed.prefix($0))) }
        #expect(steps == ["+", "+9", "+98", "+98 9", "+98 91", "+98 912", "+98 912 0", "+98 912 00", "+98 912 000",
                          "+98 912 000 0", "+98 912 000 00", "+98 912 000 000", "+98 912 000 0001"])
        for s in steps + ["09120000000", "+447700900123", "*#06#", "5550100"] {
            #expect(f(f(s, "ir"), "ir") == f(s, "ir"))
            // Display only: the digits never change.
            #expect(f(s, "ir").filter { $0.isNumber || $0 == "+" } == s.filter { $0.isNumber || $0 == "+" } || f(s, "ir") == s)
        }
    }

    @Test func displayUsesTheCountryPlanWhenItKnowsOne() {
        #expect(PhoneFormat.display("+989120000000", region: "ir") == "\u{2066}+98 912 000 0000\u{2069}")
        #expect(PhoneFormat.display("09120000000", region: "ir") == "\u{2066}0912 000 0000\u{2069}")
        // Unknown plan: this target's own grouping.
        #expect(PhoneFormat.display("0000000001", region: nil) == "\u{2066}000 000 0001\u{2069}")
        #expect(PhoneFormat.display("*100#", region: "ir") == "\u{2066}*100#\u{2069}")
    }

    @Test func searchMeetsAnyNotation() {
        #expect(SearchText.matches("0912 000", names: [], numbers: [f("+989120000000")]))
        #expect(SearchText.matches("(555) 010", names: [], numbers: ["+15550100001"]))
        #expect(SearchText.matches("علی", names: ["علي"], numbers: [])) // Arabic yeh = Persian yeh
        #expect(!SearchText.matches("Zed", names: ["Example"], numbers: ["+15550100001"]))
        #expect(SearchText.matches("", names: [], numbers: []))
    }
}

@Suite struct TetherNumberShapeTests {
    @Test func thingsThatOnlyLookLikeNumbers() {
        for s in ["2024-11-23", "23/11/2024", "23.11.2024", "۱۴۰۳/۰۹/۰۲", "1.2.3.4", "192.168.1.10", "1,250,000",
                  "12,345,678.90", "1234567.89", "09:00-17:30"] {
            #expect(NumberShape.isNotAPhoneNumber(s), "\(s)")
        }
        for s in ["+15550100001", "0912 000 0000", "021-0000-0000", "555.010.0001"] {
            #expect(!NumberShape.isNotAPhoneNumber(s), "\(s)")
        }
    }

    @Test func maskingKeepsTheLength() {
        let t = "Total 12,345,678.90 on 2024-11-23, call 0912 000 0000"
        let m = NumberShape.maskingNonPhones(t)
        #expect(m.count == t.count)
        #expect(!m.contains("678.90") && !m.contains("2024-11-23") && m.contains("0912 000 0000"))
    }
}

@Suite struct TetherMessageTextTests {
    private func phones(_ s: String) -> [String] {
        MessageText.parse(s).entities.compactMap { if case .phone(let n) = $0.kind { return n } else { return nil } }
    }

    @Test func oneTimeCodes() {
        #expect(MessageText.parse("Your code is 482913").code == "482913")
        #expect(OTPExtractor.extract("کد تایید شما: ۴۸۲۹۱۳") == "482913")
        #expect(OTPExtractor.extract("Amount 250000 rial paid") == nil) // no code keyword
        #expect(OTPExtractor.extract("code 1234 amount 9,000,000 rial") == "1234")
    }

    @Test func formattingMarkersAreAppliedAndRemoved() {
        let p = MessageText.parse("Sale *big* today, _only_ online. Use `SAVE10`")
        #expect(p.text == "Sale big today, only online. Use SAVE10")
        #expect(p.styles.count == 3)
        #expect(MessageText.plain("*Important:* pay _today_") == "Important: pay today")
        #expect(MessageText.plain("USSD *100*1#") == "USSD *100*1#") // a code is not bold text
    }

    @Test func linksMailAndPhones() {
        let p = MessageText.parse("Mail help@example.com or call +1 (555) 010-0123, see https://example.com/x")
        let kinds = p.entities.map(\.kind)
        #expect(kinds.contains(.email("help@example.com")))
        #expect(kinds.contains(.phone("+15550100123")))
        #expect(kinds.contains { if case .link = $0 { return true } else { return false } })
    }

    @Test func datesAndAmountsAreNotPhones() {
        for t in ["Meeting on 2024-11-23 at the office", "Total 1,250,000 Rials", "Update to 17.2.1 now", "Opening hours 09:00-17:30"] {
            #expect(phones(t).isEmpty, "\(t)")
        }
        #expect(phones("My number: 0912 000 0000") == ["09120000000"])
        #expect(phones("شماره من ۰۹۱۲۰۰۰۰۰۰۰ است") == ["09120000000"])
    }

    @Test func directionAndIsolates() {
        #expect(MessageText.isRightToLeft("سلام، لینک: https://example.com"))
        #expect(!MessageText.isRightToLeft("Hello سلام"))
        #expect(MessageText.isRightToLeft("123 کد"))
        let p = MessageText.parse("کارت: ۶۰۳۷**۱۲۳۴")
        #expect(p.rightToLeft && !p.isolates.isEmpty)
        #expect(MessageText.parse("Card 6037**1234").isolates.isEmpty)
    }
}
