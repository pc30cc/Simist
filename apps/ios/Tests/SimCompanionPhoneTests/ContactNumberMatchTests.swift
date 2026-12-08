// Host tests of the contact-name matcher (`ContactNumberMatch`, `ContactNameIndex`) and of the names the store gives
// (`ConversationStore.name(for:)`). Synthetic data only, never a real person's number: Turkish +90 555 01x xx xx (no
// subscriber number starts with 0), Iranian +98 912 000 01xx, NANP +1 202 555-01xx (the range kept for fiction),
// UK +44 7700 900xxx and Australian +61 491 570 xxx (ranges kept for drama), French +33 6 39 98 xx xx (kept for
// fiction), made-up names.

import Foundation
import SimCompanionPhone
import SimCompanionProtocol
import Testing

private let tr = "+90 555 012 34 56" // the contact's number in its international form
private let trDigits = "+905550123456" // as the Android phone relays it

private func strength(_ a: String, _ b: String, _ region: String?) -> ContactNumberMatch.Strength? {
    let one = ContactNumberMatch.strength(a, b, region: region)
    #expect(one == ContactNumberMatch.strength(b, a, region: region), "symmetric: \(a) / \(b)")
    return one
}

@Suite struct ContactNumberReadingTests {
    @Test func everyDigitScriptBecomesAscii() {
        #expect(ContactNumberMatch.reduced("۰۵۵۵ ۰۱۲ ۳۴ ۵۶") == "05550123456") // Persian
        #expect(ContactNumberMatch.reduced("٠٥٥٥ ٠١٢ ٣٤ ٥٦") == "05550123456") // Arabic-Indic
        #expect(ContactNumberMatch.reduced("＋９０ ５５５ ０１２ ３４ ５６") == "+905550123456") // full width
        #expect(ContactNumberMatch.reduced("+۹۰ ۵۵۵ 012 ٣٤ ٥٦") == "+905550123456") // mixed
    }

    @Test func separatorsOfEveryKindAreDropped() {
        let spellings = [
            "+90 (555) 012-34-56", "+90.555.012.34.56", "+90/555/012/34/56",
            "+90\u{00A0}555\u{00A0}012\u{00A0}34\u{00A0}56", // no-break spaces
            "+90\u{202F}555\u{2009}012\u{2007}34\u{200A}56", // narrow, thin, figure and hair spaces
            "+90\u{2011}555\u{2011}012\u{2011}34\u{2011}56", // non-breaking hyphens
            "+90\u{2013}555\u{2014}012\u{2212}34\u{2010}56", // dashes and a minus sign
            "\u{2066}+90 555 012 34 56\u{2069}", "\u{200E}+90 555 012 34 56\u{200F}", // isolates and marks
            "\u{202A}+90 555 012 34 56\u{202C}", "\u{FEFF}+90\u{200B}555 012 34 56", // embedding, BOM, zero width
            " \t+90 555 012 34 56\n",
        ]
        for s in spellings { #expect(ContactNumberMatch.reduced(s) == trDigits, "\(s.unicodeScalars.map(\.value))") }
    }

    @Test func aPauseOrWaitAndWhatFollowsAreNotPartOfTheNumber() {
        #expect(ContactNumberMatch.reduced("+90 555 012 34 56,123") == trDigits)
        #expect(ContactNumberMatch.reduced("+90 555 012 34 56;9") == trDigits)
    }

    @Test func lettersAMisplacedPlusOrNoDigitIsNoNumber() {
        #expect(ContactNumberMatch.reduced("InfoSender") == nil)
        #expect(ContactNumberMatch.reduced("+90 555 012 34 56 ext 12") == nil)
        #expect(ContactNumberMatch.reduced("1-800-FLOWERS") == nil)
        #expect(ContactNumberMatch.reduced("90+5550123456") == nil)
        #expect(ContactNumberMatch.reduced("( - )") == nil)
        #expect(ContactNumberMatch.reduced("") == nil)
        #expect(ContactNumberMatch.number(String(repeating: "1", count: 21), region: "tr") == nil)
    }
}

@Suite struct ContactNumberMatchTests {
    @Test func aTurkishNumberInEveryNotationIsTheSameNumberInTurkey() {
        let notations = [
            "0555 012 34 56", "05550123456", "555 012 34 56", "0 (555) 012-34-56", "(0555) 012 34 56",
            "+90 (555) 012-34-56", "+90 555 012 3456", "0090 555 012 34 56", "00 90 555 012 34 56", "90 555 012 34 56",
            "۰۵۵۵ ۰۱۲ ۳۴ ۵۶", "٠٥٥٥٠١٢٣٤٥٦", "+۹۰ ۵۵۵ ۰۱۲ ۳۴ ۵۶", "0555\u{2011}012\u{2011}34\u{2011}56",
        ]
        for n in notations {
            #expect(strength(n, trDigits, "tr") == .strong, "\(n)")
            #expect(strength(n, tr, "TR") == .strong, "\(n) (region in capitals)")
        }
    }

    @Test func internationalSpellingsMatchInEveryRegion() {
        for region in ["tr", "ir", "us", "gb", "it", "ru", "au", "jp", nil] as [String?] {
            #expect(strength("+90 (555) 012-34-56", trDigits, region) == .strong, "\(region ?? "nil")")
            #expect(strength("0090 555 012 34 56", trDigits, region) == .strong, "\(region ?? "nil")")
            // A trunk 0 kept after the country code of a country that drops it.
            #expect(strength("+90 (0) 555 012 34 56", trDigits, region) == .strong, "\(region ?? "nil")")
            #expect(strength("+90 0555 012 34 56", trDigits, region) == .strong, "\(region ?? "nil")")
            #expect(strength("+98 0912 000 0123", "+98 912 000 0123", region) == .strong, "\(region ?? "nil")")
            #expect(strength("+44 (0)7700 900123", "+44 7700 900123", region) == .strong, "\(region ?? "nil")")
            // Italy keeps its 0: "+39 06 …" and "+39 6 …" are different numbers.
            #expect(strength("+39 06 1234 5678", "+39 6 1234 5678", region) == nil, "\(region ?? "nil")")
            // Never across country codes, with or without that 0.
            #expect(strength("+90 0555 012 34 56", "+98 555 012 34 56", region) == nil, "\(region ?? "nil")")
        }
    }

    @Test func eachRegionsOwnNationalNumbersAndInternationalPrefixes() {
        #expect(strength("0912 000 0123", "+98 912 000 0123", "ir") == .strong)
        #expect(strength("912 000 0123", "+989120000123", "ir") == .strong)
        #expect(strength("(202) 555-0101", "+1 202 555 0101", "us") == .strong)
        #expect(strength("1 202 555 0101", "+12025550101", "us") == .strong)
        #expect(strength("011 90 555 012 34 56", trDigits, "us") == .strong)
        #expect(strength("07700 900123", "+44 7700 900123", "gb") == .strong)
        // Nine-digit national numbers (the earlier ten-digit key never joined these).
        #expect(strength("06 39 98 01 23", "+33 6 39 98 01 23", "fr") == .strong)
        #expect(strength("0491 570 156", "+61 491 570 156", "au") == .strong)
        #expect(strength("0011 90 555 012 34 56", trDigits, "au") == .strong)
        #expect(strength("010 90 555 012 34 56", trDigits, "jp") == .strong)
        // Italy keeps the leading 0; Russia's trunk prefix is 8, its international prefix 810.
        #expect(strength("06 1234 5678", "+39 06 1234 5678", "it") == .strong)
        #expect(strength("06 1234 5678", "+39 6 1234 5678", "it") == nil)
        #expect(strength("8 912 000 01 23", "+7 912 000 01 23", "ru") == .strong)
        #expect(strength("810 90 555 012 34 56", trDigits, "ru") == .strong)
        #expect(strength("06 30 123 4567", "+36 30 123 4567", "hu") == .strong)
    }

    @Test func differentCountryCodesWithTheSameNationalDigitsNeverMatch() {
        for region in ["tr", "ir", "us", "gb", nil] as [String?] {
            #expect(strength("+90 555 012 34 56", "+98 555 012 34 56", region) == nil, "\(region ?? "nil")")
            #expect(strength("0090 555 012 34 56", "+98 555 012 34 56", region) == nil, "\(region ?? "nil")")
            #expect(strength("+1 555 012 3456", "+90 555 012 3456", region) == nil, "\(region ?? "nil")")
            #expect(strength("+44 7700 900123", "+49 7700 900123", region) == nil, "\(region ?? "nil")")
        }
        // A national number written without the trunk 0 is only ever the region's.
        #expect(strength("(555) 012-3456", "+90 555 012 3456", "us") == nil)
        #expect(strength("555 012 34 56", "+98 555 012 34 56", "tr") == nil)
        #expect(strength("555 012 34 56", "+90 555 012 34 56", "ir") == nil)
    }

    @Test func aSharedSuffixAloneIsNoMatch() {
        #expect(strength("012 34 56", tr, "tr") == nil) // the last seven digits
        #expect(strength("55 012 34 56", tr, "tr") == nil)
        #expect(strength("+1 202 555 0101", "+44 202 555 0101", nil) == nil)
        #expect(strength("+90 555 012 34 56", "+90 555 012 34 57", "tr") == nil)
        #expect(strength("+90 555 012 34 56", "+90 555 012 34 560", "tr") == nil)
    }

    @Test func shortCodesAndServiceCodesMatchOnlyTheSameDigits() {
        #expect(strength("4040", "4040", "tr") == .strong)
        #expect(strength("40 40", "٤٠٤٠", nil) == .strong)
        #expect(strength("4040", "04040", "tr") == nil)
        #expect(strength("4040", "+90 4040", "tr") == nil)
        #expect(strength("123456", "+90 555 0123456", "tr") == nil)
        #expect(strength("123456", "0123456", "tr") == nil)
        #expect(strength("*123#", "*123#", "tr") == .strong)
        #expect(strength("*123#", "123", "tr") == nil)
        #expect(strength("InfoSender", "InfoSender", "tr") == nil) // a sender id is never a contact's number
    }

    @Test func aNationalNumberOfAnotherCountryMatchesOnlyWeakly() {
        // Saved as "0555 012 34 56" on an iPhone set to Iran (or to no known region): the Android phone relays
        // "+90 555 012 34 56". The whole national number after the trunk 0 is the international number's.
        for region in ["ir", "gb", "us", nil] as [String?] {
            #expect(strength("0555 012 34 56", trDigits, region) == .weak, "\(region ?? "nil")")
            #expect(strength("۰۵۵۵ ۰۱۲ ۳۴ ۵۶", trDigits, region) == .weak, "\(region ?? "nil")")
        }
        // An Iranian number saved as "0912 000 0123" on an iPhone set to Turkey, and the Android phone relays
        // "+98 912 000 0123": weak, so a name is given only when no contact has the number strongly (the index).
        #expect(strength("0912 000 0123", "+98 912 000 0123", "tr") == .weak)
        #expect(strength("0912 000 0123", "+90 912 000 0123", "tr") == .strong)
        // Not where a leading 0 is part of the national number or another trunk prefix is used.
        #expect(strength("0555 012 34 56", trDigits, "it") == nil)
        #expect(strength("0555 012 34 56", trDigits, "ru") == nil)
        // Never without the trunk 0, never with fewer than nine digits after it, never with a NANP number.
        #expect(strength("555 012 34 56", trDigits, "ir") == nil)
        #expect(strength("0 1234 5678", "+90 1234 5678", nil) == nil)
        #expect(strength("0 202 555 0101", "+1 202 555 0101", nil) == nil)
        // Never between two national numbers of an unknown country that differ.
        #expect(strength("0555 012 34 56", "0555 012 34 57", nil) == nil)
        #expect(strength("0555 012 34 56", "0555 012 3456", nil) == .strong)
    }
}

@Suite struct ContactNameIndexTests {
    private func index(_ entries: [(String, [String])], region: String?) -> ContactNameIndex {
        ContactNameIndex(entries.map { ContactNameIndex.Entry(name: $0.0, numbers: $0.1) }, region: region)
    }

    @Test func aNumberGetsTheNameOfItsContactInAnyNotation() {
        let i = index([("Deniz Example", ["0555 012 34 56"]), ("Sara Example", ["+98 912 000 0123"])], region: "tr")
        for n in [trDigits, "05550123456", "+90 (555) 012-34-56", "0090 555 012 34 56", "+۹۰۵۵۵۰۱۲۳۴۵۶"] {
            #expect(i.name(for: n) == "Deniz Example", "\(n)")
        }
        #expect(i.name(for: "+989120000123") == "Sara Example")
        #expect(i.name(for: "00989120000123") == "Sara Example")
        #expect(i.count == 2 && !i.isEmpty)
    }

    @Test func noNameForAnotherCountrysNumberOrASuffix() {
        let i = index([("Deniz Example", [tr])], region: "tr")
        #expect(i.name(for: "+98 555 012 34 56") == nil)
        #expect(i.name(for: "+1 555 012 3456") == nil)
        #expect(i.name(for: "012 34 56") == nil)
        #expect(i.name(for: "InfoSender") == nil)
        #expect(i.name(for: "") == nil)
    }

    @Test func theFirstStrongMatchWinsAndBeatsAWeakOne() {
        // In Iran "0555 012 34 56" is +98 555 012 34 56 (strong for the Iranian number); for the Turkish number it is
        // only a weak match, and the contact saved with +90 is the strong one.
        let i = index([("Weak Example", ["0555 012 34 56"]), ("Strong Example", [tr]), ("Later Example", [trDigits])],
                      region: "ir")
        #expect(i.name(for: trDigits) == "Strong Example")
        #expect(i.name(for: "+98 555 012 34 56") == "Weak Example")
    }

    @Test func aWeakMatchNamesANumberOnlyWhenItIsUnambiguous() {
        let one = index([("Deniz Example", ["0555 012 34 56"])], region: "ir")
        #expect(one.name(for: trDigits) == "Deniz Example")
        let same = index([("Deniz Example", ["0555 012 34 56"]), ("Deniz Example", ["05550123456"])], region: nil)
        #expect(same.name(for: trDigits) == "Deniz Example")
        let two = index([("Deniz Example", ["0555 012 34 56"]), ("Other Example", ["(0555) 012 34 56"])], region: nil)
        #expect(two.name(for: trDigits) == nil)
        // The other way round: a national number relayed for an international contact.
        let intl = index([("Deniz Example", [tr]), ("Sara Example", ["+98 912 000 0123"])], region: nil)
        #expect(intl.name(for: "05550123456") == "Deniz Example")
        let twins = index([("Deniz Example", [tr]), ("Other Example", ["+98 555 012 34 56"])], region: nil)
        #expect(twins.name(for: "05550123456") == nil)
    }

    @Test func entriesWithoutANameOrANumberAreLeftOut() {
        let i = index([("", [tr]), ("Letters Example", ["InfoSender"]), ("Deniz Example", ["+90 555 012 34 57", tr])],
                      region: "tr")
        #expect(i.count == 1)
        #expect(i.name(for: trDigits) == "Deniz Example")
        #expect(ContactNameIndex().name(for: trDigits) == nil)
    }

    @Test func theFirstOfManyListsFindsItsContact() {
        struct Row { let id: Int; let name: String; let numbers: [String] }
        let rows = [Row(id: 1, name: "Sara Example", numbers: ["+98 912 000 0123"]),
                    Row(id: 2, name: "Deniz Example", numbers: ["0555 012 34 56,12"]),
                    Row(id: 3, name: "Deniz Again", numbers: [tr])]
        func first(_ n: String, _ region: String?) -> Int? {
            ContactNumberMatch.first(matching: n, region: region, in: rows, numbers: \.numbers, name: \.name)?.id
        }
        #expect(first(trDigits, "tr") == 2)
        #expect(first(trDigits, "ir") == 3) // the strong one, though later
        #expect(first("+44 7700 900123", "tr") == nil)
        #expect(first("+1 555 012 3456", "tr") == nil)
        #expect(first("09120000123", "ir") == 1)
    }
}

@Suite struct ConversationStoreNameTests {
    private func page(_ contacts: [(UInt64, String, String, [String])]) -> SCv1_Envelope {
        var p = SCv1_ContactsPage()
        p.contacts = contacts.map { id, name, organization, numbers in
            var c = SCv1_Contact()
            c.id = id
            c.displayName = name
            c.organization = organization
            c.phones = numbers.map { n in
                var ph = SCv1_ContactPhone()
                ph.number = n
                ph.type = .mobile
                return ph
            }
            return c
        }
        var e = SCv1_Envelope()
        e.contactsPage = p
        return e
    }

    @Test func theAndroidPhonesContactsNameNumbersUnderTheRegion() {
        let s = ConversationStore()
        s.numberRegion = "tr"
        s.observe(page([(1, "Deniz Example", "", ["0555 012 34 56"]), (2, "", "Example Bakery", ["+90 555 012 34 99"])]),
                  authenticated: true)
        #expect(s.name(for: trDigits) == "Deniz Example")
        #expect(s.name(for: "05550123499") == "Example Bakery")
        #expect(s.name(for: "+98 912 000 0123") == nil)
        #expect(s.name(for: "+1 555 012 3456") == nil) // the same last ten digits, another country
        // A change of region indexes the contacts again: in the US "0555 …" is no national number.
        s.numberRegion = "us"
        #expect(s.name(for: trDigits) == "Deniz Example") // weak, unambiguous
        #expect(s.name(for: "05550123456") == "Deniz Example") // the same digits
        s.numberRegion = "it"
        #expect(s.name(for: trDigits) == nil)
    }

    @Test func aContactWithoutANameNamesNoNumber() {
        let s = ConversationStore()
        s.observe(page([(1, "", "", [tr, "+90 555 012 34 57"])]), authenticated: true)
        #expect(s.name(for: "+90 555 012 34 57") == nil) // never another of its numbers as a name
        #expect(ConversationStore.title(s.contacts[1]!) == tr) // the Contacts list still shows it by its number
    }

    @Test func thisIPhonesContactsNameWhatTheAndroidPhonesDoNot() {
        let s = ConversationStore()
        s.numberRegion = "tr"
        s.observe(page([(1, "Android Name", "", ["+98 912 000 0123"])]), authenticated: true)
        // An Iranian number saved without its country code on an iPhone set to Turkey: a weak match on this iPhone.
        let local = ContactNameIndex([.init(name: "iPhone Name", numbers: ["0555 012 34 56"]),
                                      .init(name: "iPhone Other", numbers: ["0912 000 0123"])], region: "tr")
        s.setLocalNames(local)
        #expect(s.name(for: trDigits) == "iPhone Name")
        #expect(s.name(for: "+98 912 000 0123") == "Android Name") // the Android phone's contacts come first
        #expect(s.name(for: "+98 912 000 0199") == nil)
        // "Delete copies" and Unpair clear the Android phone's data, not this iPhone's own names.
        s.clear()
        #expect(s.name(for: "+98 912 000 0123") == "iPhone Other")
        #expect(s.name(for: trDigits) == "iPhone Name")
        s.setLocalNames(ContactNameIndex())
        #expect(s.name(for: trDigits) == nil)
    }
}
