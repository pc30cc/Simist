// Host tests of the shell's list presenters (Recents, Contacts, Messages) on synthetic ConversationStore fixtures:
// the Missed filter, search folding (case, accents, Arabic / Persian letter variants, Persian and Arabic-Indic digits),
// unread counts, A–Z sections, Arabic-script sections in their alphabet, which actions and empty states each feature
// state gives, and a list of a few thousand messages built in one pass. Only deterministic collation cases: names are
// compared by code point or by the explicit Arabic-script table, never by locale collation, which Linux and Apple
// Foundation do differently. Synthetic data only; numbers in +1 NPA 555-0100…0199.

import Foundation
import SimCompanionPhone
import SimCompanionProtocol
@testable import SimCompanionShell
import Testing

private let n1 = "+12025550101", n2 = "+12025550102", n3 = "+12025550103", n4 = "+12025550104", n5 = "+12025550105"
private let everything = Set(SCv1_CatalogueFeature.allCases.filter { $0 != .unspecified })

private func envelope(_ fill: (inout SCv1_Envelope) -> Void) -> SCv1_Envelope {
    var e = SCv1_Envelope()
    fill(&e)
    return e
}

private func entry(_ id: UInt64, _ number: String, _ type: SCv1_CallLogType, at t: UInt64, sim: Data = Data(),
                   presentation: SCv1_NumberPresentation = .allowed) -> SCv1_CallLogEntry {
    var c = SCv1_CallLogEntry()
    c.id = id
    c.number = number
    c.presentation = presentation
    c.type = type
    c.startedMs = t
    c.simRef = sim
    return c
}

private func person(_ id: UInt64, _ name: String, _ numbers: [String], starred: Bool = false, organization: String = "")
    -> SCv1_Contact {
    var c = SCv1_Contact()
    c.id = id
    c.displayName = name
    c.organization = organization
    c.starred = starred
    c.phones = numbers.map { n in
        var p = SCv1_ContactPhone()
        p.number = n
        p.type = .mobile
        return p
    }
    return c
}

private func sms(_ id: UInt64, _ address: String, _ body: String, box: SCv1_SmsBox = .inbox, at t: UInt64, read: Bool,
                 sim: Data = Data()) -> SCv1_SmsMessage {
    var m = SCv1_SmsMessage()
    m.id = id
    m.address = address
    m.body = body
    m.box = box
    m.timestampMs = t
    m.read = read
    m.simRef = sim
    return m
}

private func store(calls: [SCv1_CallLogEntry] = [], contacts: [SCv1_Contact] = [], messages: [SCv1_SmsMessage] = [])
    -> ConversationStore {
    let s = ConversationStore(noticeMarks: MemorySmsNoticeMarkStore(), nowMs: { 2_000_000_000_000 })
    if !contacts.isEmpty {
        s.observe(envelope { var p = SCv1_ContactsPage(); p.contacts = contacts; p.nextCursor = Data([1]); $0.contactsPage = p },
                  authenticated: true)
    }
    if !calls.isEmpty {
        s.observe(envelope { var p = SCv1_CallLogPage(); p.entries = calls; p.nextCursor = Data([1]); $0.callLogPage = p },
                  authenticated: true)
    }
    if !messages.isEmpty {
        s.observe(envelope { var p = SCv1_SmsPage(); p.messages = messages; p.nextCursor = Data([1]); $0.smsPage = p },
                  authenticated: true)
    }
    return s
}

private func sim(_ ref: String, label: String) -> SCv1_SimStatus {
    var s = SCv1_SimStatus()
    s.simRef = Data(ref.utf8)
    s.userLabel = label
    return s
}

private func context(_ s: ConversationStore, features: FeatureContext = .live(linked: true, served: everything),
                     sims: [SCv1_SimStatus] = [], sample: Bool = false) -> ListContext {
    ListContext(sample: sample, features: features, sims: sims, region: nil, name: { s.name(for: $0) })
}

// MARK: - Recents

@Suite struct RecentsPresenterTests {
    private let calls = [
        entry(1, n1, .incoming, at: 100),
        entry(2, n2, .outgoing, at: 200),
        entry(3, n3, .missed, at: 300),
        entry(4, n4, .rejected, at: 400),
        entry(5, n5, .blocked, at: 500),
        entry(6, "", .incoming, at: 600, presentation: .restricted),
    ]

    @Test func theMissedFilterKeepsOnlyMissedAndDeclinedCalls() {
        let s = store(calls: calls)
        let all = RecentsPresenter(filter: .all).list(s, context: context(s))
        #expect(all.rows.map(\.id) == [6, 5, 4, 3, 2, 1]) // newest first
        let missed = RecentsPresenter(filter: .missed).list(s, context: context(s))
        #expect(missed.rows.map(\.id) == [4, 3])
        #expect(missed.rows.allSatisfy { $0.kind.isMissed })
        #expect(missed.empty == nil)
        // Missed is a kind with its own symbol and word, never colour alone.
        #expect(CallKind.of(.missed) == .missed && CallKind.missed.word == .callTypeMissed && CallKind.missed.symbol == "phone.down")
        #expect(CallKind.of(.rejected) == .declined && CallKind.declined.isMissed)
        for k in [CallKind.incoming, .outgoing, .blocked, .other] { #expect(!k.isMissed, "\(k)") }
        #expect(Set(CallKind.allCases.map(\.word)).count == CallKind.allCases.count)
        #expect(RecentsFilter.missed.word == .recentsFilterMissed && RecentsFilter.all.word == .recentsFilterAll)
    }

    @Test func searchFoldsNamesAndPersianAndArabicIndicDigits() {
        let s = store(calls: calls, contacts: [person(1, "Maya", [n1]), person(2, "نیکی", [n2])])
        func ids(_ q: String, _ f: RecentsFilter = .all) -> [UInt64] {
            RecentsPresenter(filter: f, query: q).list(s, context: context(s)).rows.map(\.id)
        }
        #expect(ids("MAYA") == [1])
        #expect(ids("نيكي") == [2]) // Arabic yeh and kaf find the Persian ی and ک
        #expect(ids("۵۵۵۰۱۰۳") == [3]) // Persian digits
        #expect(ids("٥٥٥٠١٠٤") == [4]) // Arabic-Indic digits
        #expect(ids("202 555 0105") == [5])
        #expect(ids("555") == [5, 4, 3, 2, 1]) // never the withheld row
        #expect(ids("۵۵۵۰۱۰۳", .missed) == [3])
        #expect(ids("۵۵۵۰۱۰۲", .missed) == [])
        let none = RecentsPresenter(query: "zzz").list(s, context: context(s))
        #expect(none.rows.isEmpty && none.empty?.title == .searchNoResults)
    }

    @Test func aWithheldCallerHasAWordAndNothingToCallBack() {
        let s = store(calls: calls)
        let row = RecentsPresenter().list(s, context: context(s)).rows.first { $0.id == 6 }!
        #expect(row.title == .label(.numberWithheld))
        #expect(row.number == nil && row.callBack == .notApplicable && row.message == .notApplicable)
        let unknown = store(calls: [entry(9, "", .incoming, at: 1, presentation: .unknown)])
        #expect(RecentsPresenter().list(unknown, context: context(unknown)).rows.first?.title == .label(.numberUnknown))
    }

    @Test func callingBackFollowsCallDialAndTheSamplePhone() {
        let s = store(calls: calls, contacts: [person(1, "Maya", [n1])])
        func row(_ f: FeatureContext, sample: Bool = false) -> RecentRow {
            RecentsPresenter().list(s, context: context(s, features: f, sample: sample)).rows.first { $0.id == 1 }!
        }
        let served = row(.live(linked: true, served: everything))
        #expect(served.callBack == .available && served.message == .available && !served.isSample)
        #expect(served.title == .name("Maya") && served.number == n1)
        let noDial = row(.live(linked: true, served: everything.subtracting([.callDial])))
        #expect(noDial.callBack == .unavailable(.reasonNotSharedAllow))
        #expect(noDial.message == .available)
        #expect(row(.live(linked: false, served: everything)).callBack == .unavailable(.reasonNotLinked))
        #expect(row(.live(linked: true, served: nil)).callBack == .unavailable(.pillChecking))
        let sample = row(.sample, sample: true)
        #expect(sample.callBack == .available && sample.isSample)
        // A number nobody knows is formatted for reading in a left-to-right isolate.
        let stranger = RecentsPresenter().list(s, context: context(s)).rows.first { $0.id == 2 }!
        #expect(stranger.title == .number(PhoneFormat.display(n2)))
        if case .number(let shown) = stranger.title {
            #expect(shown.hasPrefix("\u{2066}") && shown.hasSuffix("\u{2069}") && shown.contains("555"))
        }
    }

    @Test func emptyStatesAndNotesNameTheReason() {
        let empty = store()
        func outcome(_ s: ConversationStore, _ f: FeatureContext, filter: RecentsFilter = .all) -> ListOutcome<RecentRow> {
            RecentsPresenter(filter: filter).list(s, context: context(s, features: f))
        }
        let notShared = outcome(empty, .live(linked: true, served: []))
        #expect(notShared.empty == EmptyState(title: .pillNotShared, detail: .reasonNotSharedAllow, symbol: "lock.shield"))
        #expect(outcome(empty, .live(linked: false, served: nil)).empty?.title == .statusNotLinked)
        #expect(outcome(empty, .live(linked: false, served: nil)).empty?.detail == .reasonNotLinked)
        #expect(outcome(empty, .live(linked: true, served: nil)).empty?.title == .pillChecking)
        #expect(outcome(empty, .live(linked: true, served: everything)).empty?.title == .recentsEmpty)
        let onlyIncoming = store(calls: [entry(1, n1, .incoming, at: 1)])
        #expect(outcome(onlyIncoming, .live(linked: true, served: everything), filter: .missed).empty?.title == .recentsEmptyMissed)
        // Copies held from earlier stay listed, with the reason above them.
        let held = outcome(onlyIncoming, .live(linked: false, served: everything))
        #expect(held.rows.count == 1 && held.empty == nil && held.note?.title == .statusNotLinked)
        #expect(outcome(onlyIncoming, .live(linked: true, served: everything)).note == nil)
    }

    @Test func aFilterOrSearchOverHeldCopiesSaysWhyItIsEmptyAndKeepsTheReasonAsANote() {
        // Copies held from earlier while not linked: an empty filter or search says "No missed calls" / "No results",
        // never "Not linked" as if the link made it fail; the reason stays as the note (review U3-R5).
        let s = store(calls: [entry(1, n1, .incoming, at: 1)])
        let notLinked = context(s, features: .live(linked: false, served: everything))
        let reason = EmptyState(title: .statusNotLinked, detail: .reasonNotLinked, symbol: "exclamationmark.circle")
        let missed = RecentsPresenter(filter: .missed).list(s, context: notLinked)
        #expect(missed.rows.isEmpty && missed.empty?.title == .recentsEmptyMissed && missed.note == reason)
        let search = RecentsPresenter(query: "zzz").list(s, context: notLinked)
        #expect(search.rows.isEmpty && search.empty?.title == .searchNoResults && search.note == reason)
        // All shows the held call, under the same note.
        let all = RecentsPresenter().list(s, context: notLinked)
        #expect(all.rows.map(\.id) == [1] && all.empty == nil && all.note == reason)
        // The Android phone stopped sharing: the same, with that reason.
        let notShared = RecentsPresenter(filter: .missed).list(s, context: context(s, features: .live(linked: true, served: [])))
        #expect(notShared.empty?.title == .recentsEmptyMissed && notShared.note?.title == .pillNotShared)
        // Nothing held: the reason itself is the empty state, without a note.
        let empty = store()
        let none = RecentsPresenter(filter: .missed).list(empty, context: context(empty, features: .live(linked: false, served: everything)))
        #expect(none.empty == reason && none.note == nil)
    }

    @Test func aTapCallsBackAsOnTheIPhoneOrOpensTheDetailsWithTheReason() {
        let s = store(calls: calls, contacts: [person(1, "Maya", [n1])])
        func rows(_ f: FeatureContext, sample: Bool = false) -> [UInt64: RecentRow] {
            Dictionary(uniqueKeysWithValues: RecentsPresenter().list(s, context: context(s, features: f, sample: sample))
                .rows.map { ($0.id, $0) })
        }
        let linked = rows(.live(linked: true, served: everything))
        for id in [1, 2, 3, 4, 5] as [UInt64] {
            #expect(linked[id]?.tap == .call && linked[id]?.hasDetails == true, "\(id)")
        }
        #expect(rows(.sample, sample: true)[3]?.tap == .call) // the sample phone's call only says what it did not do
        // Calling back not offered: the tap opens the details, where the reason is; never a call.
        for f in [FeatureContext.live(linked: true, served: everything.subtracting([.callDial])),
                  .live(linked: false, served: everything), .live(linked: true, served: nil)] {
            let r = rows(f)
            #expect(r[1]?.tap == .details && r[3]?.tap == .details, "\(f)")
            #expect(r[1]?.callBack.isAvailable == false)
        }
        // A withheld caller: nothing to call or open, in every state.
        #expect(linked[6]?.tap == RecentTap.none && linked[6]?.hasDetails == false)
        #expect(rows(.sample, sample: true)[6]?.tap == RecentTap.none)
    }

    @Test func onlyAnOutgoingCallCarriesTheSmallDirectionSymbolAndEveryRowItsWord() {
        let s = store(calls: calls)
        let rows = RecentsPresenter().list(s, context: context(s)).rows
        #expect(rows.first { $0.id == 2 }?.directionSymbol == "phone.arrow.up.right")
        for row in rows where row.id != 2 { #expect(row.directionSymbol == nil, "\(row.id)") }
        // The second line's word: a missed call is never colour alone.
        #expect(rows.first { $0.id == 3 }?.kind.word == .callTypeMissed)
        #expect(rows.first { $0.id == 4 }?.kind.word == .callTypeDeclined)
    }

    @Test func theSimBadgeShowsOnlyWithMoreThanOneSim() {
        let one = [sim("sample-ref-01", label: "Personal")]
        let two = one + [sim("sample-ref-02", label: "Work")]
        let s = store(calls: [entry(1, n1, .incoming, at: 1, sim: Data("sample-ref-02".utf8))])
        #expect(RecentsPresenter().list(s, context: context(s, sims: one)).rows[0].sim == nil)
        #expect(RecentsPresenter().list(s, context: context(s, sims: two)).rows[0].sim == .label("Work"))
        #expect(RecentsPresenter().list(s, context: context(s, sims: two)).rows[0].simRef == Data("sample-ref-02".utf8))
    }
}

// MARK: - Contacts

@Suite struct ContactsPresenterTests {
    private let people = [
        person(1, "Zoe", [n1], starred: true),
        person(2, "adam", [n2]),
        person(3, "Bob", [n3]),
        person(4, "Ben", [n4], starred: true),
        person(5, "نیکی", [n5]),
        person(6, "علي", ["+12025550106"]),
        person(7, "#1 Club", ["+12025550107"]),
        person(8, "", ["+12025550108"], organization: "Town library"),
        person(9, "", ["+12025550109"]),
    ]

    @Test func favouritesComeFirstThenAToZThenOtherScriptsThenHash() {
        let s = store(contacts: people)
        let out = ContactsPresenter().sections(s, context: context(s))
        #expect(out.sections.map(\.title) == [.favourites, .letter("A"), .letter("B"), .letter("T"), .letter("Z"),
                                              .letter("ع"), .letter("ن"), .other])
        #expect(out.sections[0].rows.map(\.title) == ["Ben", "Zoe"])
        #expect(out.sections[2].rows.map(\.title) == ["Ben", "Bob"]) // a favourite also stays in its letter
        #expect(out.sections.last!.rows.map(\.id) == [7, 9]) // "#1 Club" and a contact known only by its number
        #expect(out.sections.map(\.id).count == Set(out.sections.map(\.id)).count)
        #expect(out.empty == nil && out.note == nil)
    }

    @Test func searchShowsEachResultOnceAndFindsNumbersInAnyNotation() {
        let s = store(contacts: people)
        func titles(_ q: String) -> [String] {
            ContactsPresenter(query: q).sections(s, context: context(s)).sections.flatMap { $0.rows.map(\.title) }
        }
        #expect(titles("zo") == ["Zoe"]) // no favourites section while searching
        #expect(titles("علی") == ["علي"]) // Persian yeh finds Arabic yeh
        #expect(titles("۵۵۵۰۱۰۵") == ["نیکی"])
        #expect(titles("library") == ["Town library"])
        let none = ContactsPresenter(query: "qqq").sections(s, context: context(s))
        #expect(none.sections.isEmpty && none.empty?.title == .searchNoResults)
    }

    /// The letter sections of [names] (one contact each, given in reverse) in [order].
    private func letters(_ names: [String], _ order: ArabicScriptOrder) -> [String] {
        let contacts = names.reversed().enumerated().map { person(UInt64($0 + 1), $1, ["+12025550\(100 + $0 % 100)"]) }
        let s = store()
        return ContactsPresenter(letters: order).sections(contacts, context: context(s)).sections.compactMap {
            if case .letter(let l) = $0.title { return l } else { return nil }
        }
    }

    private func split(_ s: String) -> [String] { s.split(separator: " ").map(String.init) }

    @Test func arabicScriptSectionsFollowTheAlphabetNotCodePoints() {
        // Code points put پ چ ژ ک گ after و and ه before و (review U3-R4); the table gives the Persian alphabet.
        let persian = split("ا ب پ ت ث ج چ ح خ د ذ ر ز ژ س ش ص ض ط ظ ع غ ف ق ک گ ل م ن و ه ی")
        #expect(letters(persian, .persianUrdu) == persian)
        // Urdu's own letters at their Urdu places.
        let urdu = split("ا ب پ ت ٹ ث ج چ ح خ د ڈ ذ ر ڑ ز ژ س ش ص ض ط ظ ع غ ف ق ک گ ل م ن ں و ہ ھ ء ی ے")
        #expect(letters(urdu, .persianUrdu) == urdu)
        // Arabic: ك and ي are grouped with ک and ی and keep their Arabic places; ه comes before و; an Arabic app shows
        // its own ك and ي (review L10N-1), every other language the folded forms.
        let arabic = split("ا ب ت ث ج ح خ د ذ ر ز س ش ص ض ط ظ ع غ ف ق ك ل م ن ه و ي")
        #expect(letters(arabic, .arabic) == arabic)
        #expect(letters(arabic, .persianUrdu) == split("ا ب ت ث ج ح خ د ذ ر ز س ش ص ض ط ظ ع غ ف ق ک ل م ن و ه ی"))
        // Latin first, then the Arabic-script letters, then another script by code point, "#" last.
        let mixed = ContactsPresenter().sections([person(1, "گلاره", [n1]), person(2, "Omar", [n2]), person(3, "王", [n3]),
                                                  person(4, "پریا", [n4]), person(5, "123", [n5])], context: context(store()))
        #expect(mixed.sections.map(\.title) == [.letter("O"), .letter("پ"), .letter("گ"), .letter("王"), .other])
    }

    @Test func namesInsideASectionFollowTheAlphabetToo() {
        func titles(_ names: [String], _ order: ArabicScriptOrder) -> [String] {
            let contacts = names.enumerated().map { person(UInt64($0 + 1), $1, ["+12025550\(100 + $0 % 100)"]) }
            return ContactsPresenter(letters: order).sections(contacts, context: context(store())).sections.flatMap { $0.rows.map(\.title) }
        }
        let names = ["بیژن", "بهار", "بوتا", "بابک", "بگم", "بکتاش"]
        #expect(titles(names, .persianUrdu) == ["بابک", "بکتاش", "بگم", "بوتا", "بهار", "بیژن"])
        #expect(titles(names, .arabic) == ["بابک", "بکتاش", "بگم", "بهار", "بوتا", "بیژن"])
        // An Arabic spelling sorts with its Persian twin (folded), then by id.
        #expect(titles(["كريم", "کامران", "کریم"], .persianUrdu) == ["کامران", "كريم", "کریم"])
    }

    @Test func theAppLanguagePicksTheArabicScriptOrder() {
        for code in ["ar", "ar-EG", "ar_EG", "AR"] { #expect(ArabicScriptOrder(language: code) == .arabic, "\(code)") }
        for code in ["fa", "ur", "en", "zh-Hans", "id", "tr", "arn", "", nil] as [String?] {
            #expect(ArabicScriptOrder(language: code) == .persianUrdu, "\(String(describing: code))")
        }
        #expect(ContactsPresenter().letters == .persianUrdu)
        for order in ArabicScriptOrder.allCases {
            #expect(Set(order.alphabet).count == order.alphabet.count && order.alphabet.count == 40)
        }
    }

    @Test func aSearchOverHeldContactsWhileNotLinkedSaysNoResults() {
        let s = store(contacts: people)
        let ctx = context(s, features: .live(linked: false, served: nil))
        let none = ContactsPresenter(query: "qqq").sections(s, context: ctx)
        #expect(none.sections.isEmpty && none.empty?.title == .searchNoResults && none.note?.title == .statusNotLinked)
        let all = ContactsPresenter().sections(s, context: ctx)
        #expect(!all.sections.isEmpty && all.empty == nil && all.note?.title == .statusNotLinked)
    }

    @Test func anArabicAppShowsArabicLetterFormsForTheFoldedGroups() {
        // كريم and کریم, يوسف, ياسر and یاسمن share their sections; an Arabic app names them ك and ي, Persian and Urdu
        // ک and ی (review L10N-1). ى (alef maqsura) at the start folds with them too.
        let names = ["كريم", "کریم", "يوسف", "ياسر", "یاسمن", "كمال"]
        #expect(letters(names, .arabic) == ["ك", "ي"])
        #expect(letters(names, .persianUrdu) == ["ک", "ی"])
        #expect(ArabicScriptOrder.arabic.sectionLetter("ک") == "ك" && ArabicScriptOrder.arabic.sectionLetter("ی") == "ي")
        #expect(ArabicScriptOrder.arabic.sectionLetter("ه") == "ه" && ArabicScriptOrder.arabic.sectionLetter("A") == "A")
        for key in ["ک", "ی", "ه", "A"] { #expect(ArabicScriptOrder.persianUrdu.sectionLetter(key) == key) }
        let s = store()
        let contacts = names.enumerated().map { person(UInt64($0 + 1), $1, ["+12025550\(100 + $0)"]) }
        let rows = ContactsPresenter(letters: .arabic).sections(contacts, context: context(s)).sections
        #expect(rows.first { $0.title == .letter("ك") }?.rows.count == 3)
        #expect(rows.first { $0.title == .letter("ي") }?.rows.count == 3)
    }

    /// The letter sections of [names] with [latin].
    private func latinLetters(_ names: [String], _ latin: LatinSections) -> [String] {
        let contacts = names.enumerated().map { person(UInt64($0 + 1), $1, ["+12025550\(100 + $0 % 100)"]) }
        return ContactsPresenter(latin: latin).sections(contacts, context: context(store())).sections.compactMap {
            if case .letter(let l) = $0.title { return l } else { return nil }
        }
    }

    @Test func turkishLettersAreSectionsOfTheirOwnInATurkishApp() {
        let names = ["Zeynep", "Üm\u{0131}t", "Şule", "Sena", "Özge", "Oya", "İrem", "Irmak", "\u{0131}lgaz", "ilknur",
                     "Ğani", "Gül", "Çağla", "Can", "Ahmet"]
        // Turkish order: C Ç … G Ğ … I İ … O Ö … S Ş … U Ü; dotless ı is I, lower i is İ (review L10N-5).
        #expect(latinLetters(names, .turkish) == ["A", "C", "Ç", "G", "Ğ", "I", "İ", "O", "Ö", "S", "Ş", "Ü", "Z"])
        let turkish = ContactsPresenter(latin: .turkish).sections(
            names.enumerated().map { person(UInt64($0 + 1), $1, ["+12025550\(100 + $0)"]) }, context: context(store())).sections
        #expect(turkish.first { $0.title == .letter("I") }?.rows.map(\.title).sorted() == ["Irmak", "\u{0131}lgaz"].sorted())
        #expect(turkish.first { $0.title == .letter("İ") }?.rows.map(\.title).sorted() == ["ilknur", "İrem"].sorted())
        // Any other language folds them into the Latin letter (a known limit), and dotless ı never makes a lowercase
        // section after Z.
        #expect(latinLetters(names, .plain) == ["A", "C", "G", "I", "O", "S", "U", "Z"])
        // Decomposed İ (I + combining dot) is the same letter.
        #expect(ContactsPresenter.sectionKey("I\u{0307}rem", latin: .turkish) == "İ")
        #expect(ContactsPresenter.sectionKey("\u{0131}lgaz") == "I")
        #expect(ContactsPresenter.sectionKey("ilknur", latin: .turkish) == "İ")
        #expect(ContactsPresenter.sectionKey("ilknur") == "I")
        #expect(ContactsPresenter.sectionKey("émile", latin: .turkish) == "E")
    }

    @Test func theAppLanguagePicksTheLatinSections() {
        for code in ["tr", "tr-TR", "tr_TR", "TR"] { #expect(LatinSections(language: code) == .turkish, "\(code)") }
        for code in ["en", "fa", "ar", "az", "id", "zh-Hans", "", nil] as [String?] {
            #expect(LatinSections(language: code) == .plain, "\(String(describing: code))")
        }
        #expect(ContactsPresenter().latin == .plain)
    }

    @Test func sectionKeysAreDeterministic() {
        #expect(ContactsPresenter.sectionKey("ali") == "A")
        #expect(ContactsPresenter.sectionKey("Ali") == "A")
        #expect(ContactsPresenter.sectionKey("  maya") == "M")
        #expect(ContactsPresenter.sectionKey("كريم") == ContactsPresenter.sectionKey("کریم"))
        #expect(ContactsPresenter.sectionKey("کریم") == "ک")
        #expect(ContactsPresenter.sectionKey("أحمد") == "ا")
        #expect(ContactsPresenter.sectionKey("إيمان") == "ا")
        #expect(ContactsPresenter.sectionKey("") == "#")
        #expect(ContactsPresenter.sectionKey("   ") == "#")
        #expect(ContactsPresenter.sectionKey("123") == "#")
        #expect(ContactsPresenter.sectionKey("+1 202") == "#")
    }

    @Test func initialsKeepTheirCaseAndTheAvatarColourIsStable() {
        #expect(ContactsPresenter.initials("Maya") == "M")
        #expect(ContactsPresenter.initials("Town library") == "Tl")
        #expect(ContactsPresenter.initials("ılgaz İnce") == "ıİ") // never upper-cased (Turkish i)
        #expect(ContactsPresenter.initials("نیکی رضایی") == "نر")
        #expect(ContactsPresenter.initials("+1 202") == "")
        // FNV-1a of "Maya" is fixed: the same tile on every launch and device.
        #expect(ContactsPresenter.avatarTile("Maya") == ContactsPresenter.avatarTile("Maya"))
        #expect(ContactsPresenter.avatarTile("") == Int(2_166_136_261 % 8))
        for t in ["Maya", "Omar", "نیکی", "王"] { #expect((0..<ContactsPresenter.avatarTiles).contains(ContactsPresenter.avatarTile(t))) }
        #expect(Set(["Maya", "Omar", "Lina", "Daniel", "Grace", "Zoe", "Bob", "Ben"].map(ContactsPresenter.avatarTile)).count > 1)
    }

    @Test func detailOffersCallAndMessageOnlyWhenAvailable() {
        var c = person(1, "Maya", [n1, "+1 202-555-0101", "+1 202 555 0103;12"], organization: "Town library")
        var custom = SCv1_ContactPhone()
        custom.number = "+12025550104"
        custom.type = .custom
        custom.label = "Studio"
        c.phones.append(custom)
        let s = store(contacts: [c])
        let d = ContactsPresenter().detail(c, context: context(s, features: .live(linked: true, served: [.callDial])))
        #expect(d.title == "Maya" && d.organization == "Town library" && d.initials == "M" && !d.isSample)
        #expect(d.numbers.map(\.number) == [n1, "+1 202 555 0103", "+12025550104"]) // same number once; no extension part
        #expect(d.numbers.map(\.type) == [.word(.phoneTypeMobile), .word(.phoneTypeMobile), .custom("Studio")])
        #expect(d.numbers.allSatisfy { $0.call == .available })
        #expect(d.numbers.allSatisfy { $0.message == .unavailable(.reasonNotSharedAllow) })
        #expect(d.numbers[0].display.hasPrefix("\u{2066}"))
        let sample = ContactsPresenter().detail(c, context: context(s, features: .sample, sample: true))
        #expect(sample.isSample && sample.numbers.allSatisfy { $0.call == .available && $0.message == .available })
        let notLinked = ContactsPresenter().detail(c, context: context(s, features: .live(linked: false, served: nil)))
        #expect(notLinked.numbers.allSatisfy { $0.call == .unavailable(.reasonNotLinked) })
        #expect(PhoneTypeLabel.of(SCv1_ContactPhone()) == .word(.phoneTypeOther))
    }

    @Test func theDetailsRoundButtonsActOnTheNumbersThatOfferThemAndTheReasonsShowOnce() {
        var c = person(1, "Maya", [n1, n2])
        var landline = SCv1_ContactPhone()
        landline.number = "*100#" // a service code: never texted
        landline.type = .home
        c.phones.append(landline)
        let s = store(contacts: [c])
        let all = ContactsPresenter().detail(c, context: context(s))
        #expect(all.callTargets.map(\.number) == [n1, n2, "*100#"])
        #expect(all.messageTargets.map(\.number) == [n1, n2])
        #expect(all.reasons.isEmpty)
        let callsOnly = ContactsPresenter().detail(c, context: context(s, features: .live(linked: true, served: [.callDial])))
        #expect(callsOnly.callTargets.count == 3 && callsOnly.messageTargets.isEmpty)
        #expect(callsOnly.reasons == [.reasonNotSharedAllow]) // once, not once per number
        let notLinked = ContactsPresenter().detail(c, context: context(s, features: .live(linked: false, served: nil)))
        #expect(notLinked.callTargets.isEmpty && notLinked.messageTargets.isEmpty)
        #expect(notLinked.reasons == [.reasonNotLinked])
        let checking = ContactsPresenter().detail(c, context: context(s, features: .live(linked: true, served: nil)))
        #expect(checking.reasons == [.pillChecking])
        // A number that is no contact's: its own details, the number as the title, the same rules for its one row.
        let lone = ContactsPresenter.numberDetail(n3, context: context(s, features: .live(linked: true, served: [.smsSend])))
        #expect(lone.title == PhoneFormat.display(n3) && lone.initials.isEmpty && lone.organization == nil)
        #expect(lone.numbers.map(\.number) == [n3] && lone.numbers.first?.type == .word(.phoneTypeOther))
        #expect(lone.callTargets.isEmpty && lone.reasons == [.reasonNotSharedAllow])
        #expect(ContactsPresenter.numberDetail(n3, context: context(s, features: .sample, sample: true)).isSample)
        #expect(ContactsPresenter.reasons([]) == [])
    }

    @Test func aRowsInfoButtonFindsTheContactWithTheSameNumber() {
        let contacts = [person(1, "Maya", ["+1 (202) 555-0101"]), person(2, "Omar", [n2])]
        #expect(ContactsPresenter.contact(matching: "2025550101", in: contacts, region: "US")?.id == 1)
        #expect(ContactsPresenter.contact(matching: "+1 202 555 0102", in: contacts)?.id == 2)
        #expect(ContactsPresenter.contact(matching: n3, in: contacts) == nil)
        #expect(ContactsPresenter.contact(matching: "", in: contacts) == nil)
        // Ten national digits are a NANP number only in a NANP region; the same ten digits after another country code
        // are another number (the earlier last-ten-digits key joined them).
        #expect(ContactsPresenter.contact(matching: "2025550101", in: contacts, region: "TR") == nil)
        #expect(ContactsPresenter.contact(matching: "+90 202 555 0101", in: contacts) == nil)
    }

    @Test func withoutContactsSyncTheListSaysWhy() {
        let s = store()
        let out = ContactsPresenter().sections(s, context: context(s, features: .live(linked: true, served: [.smsSync])))
        #expect(out.empty?.title == .pillNotShared && out.empty?.detail == .reasonNotSharedAllow)
        #expect(ContactsPresenter().sections(s, context: context(s)).empty?.title == .contactsEmpty)
    }
}

// MARK: - Messages

@Suite struct ThreadListPresenterTests {
    private let messages = [
        sms(1, n1, "Lunch tomorrow?", at: 100, read: true),
        sms(2, n1, "Yes", box: .sent, at: 200, read: true),
        sms(3, n2, "قیمت جدید", at: 300, read: false),
        sms(4, n2, "*Call me* when you can", at: 400, read: false, sim: Data("sample-ref-02".utf8)),
        sms(5, "INFO", "Your parcel is on its way", at: 50, read: true),
    ]

    @Test func unreadCountsAndTheUnreadFilter() {
        let s = store(contacts: [person(1, "Maya", [n1])], messages: messages)
        let all = ThreadListPresenter().list(s, context: context(s))
        #expect(all.rows.map(\.address) == [n2, n1, "INFO"]) // newest first
        #expect(all.rows.map(\.unread) == [2, 0, 0])
        #expect(ThreadListPresenter.unreadCount(s) == 2)
        let unread = ThreadListPresenter(filter: .unread).list(s, context: context(s))
        #expect(unread.rows.map(\.address) == [n2])
        let none = store(messages: [sms(1, n1, "Hi", at: 1, read: true)])
        let empty = ThreadListPresenter(filter: .unread).list(none, context: context(none))
        #expect(empty.rows.isEmpty && empty.empty?.title == .threadsEmptyUnread)
        #expect(ThreadListPresenter.unreadCount(none) == 0)
        #expect(ThreadFilter.unread.word == .threadsFilterUnread)
    }

    @Test func searchMatchesNameNumberAndTextWithFolding() {
        let s = store(contacts: [person(1, "Maya", [n1])], messages: messages)
        func ids(_ q: String) -> [String] { ThreadListPresenter(query: q).list(s, context: context(s)).rows.map(\.address) }
        #expect(ids("maya") == [n1])
        #expect(ids("قيمت") == [n2]) // Arabic yeh finds the Persian text
        #expect(ids("۵۵۵۰۱۰۲") == [n2])
        #expect(ids("LUNCH") == [n1])
        #expect(ids("parcel") == ["INFO"])
        #expect(ThreadListPresenter(query: "nothing like it").list(s, context: context(s)).empty?.title == .searchNoResults)
    }

    @Test func rowsCarryTheirTitlePreviewSimAndWhetherOneCanReply() {
        let two = [sim("sample-ref-01", label: "Personal"), sim("sample-ref-02", label: "Work")]
        let s = store(contacts: [person(1, "Maya", [n1])], messages: messages)
        let rows = ThreadListPresenter().list(s, context: context(s, sims: two)).rows
        #expect(rows[0].title == .number(PhoneFormat.display(n2)) && rows[0].sim == .label("Work"))
        #expect(rows[0].preview == "Call me when you can") // formatting markers removed
        #expect(rows[1].title == .name("Maya") && rows[1].sim == nil && rows[1].canReply)
        #expect(!rows[2].canReply) // an alphanumeric sender
        #expect(rows.allSatisfy { !$0.isSample })
        #expect(ThreadListPresenter().list(s, context: context(s, sims: [two[1]])).rows[0].sim == nil)
    }

    @Test func composeAndEmptyStatesFollowTheFeatures() {
        let s = store()
        #expect(ThreadListPresenter.compose(context(s)) == .available)
        #expect(ThreadListPresenter.compose(context(s, features: .live(linked: true, served: [.smsSync]))) ==
                .unavailable(.reasonNotSharedAllow))
        #expect(ThreadListPresenter.compose(context(s, features: .sample, sample: true)) == .available)
        #expect(ThreadListPresenter().list(s, context: context(s)).empty?.title == .threadsEmpty)
        #expect(ThreadListPresenter().list(s, context: context(s, features: .live(linked: false, served: nil))).empty?.title ==
                .statusNotLinked)
        #expect(ThreadListPresenter().list(s, context: context(s, features: .live(linked: true, served: []))).empty?.title ==
                .pillNotShared)
    }

    @Test func theUnreadFilterOrASearchOverHeldTextsWhileNotLinkedSaysWhyItIsEmpty() {
        let s = store(messages: [sms(1, n1, "Hi", at: 1, read: true)])
        let ctx = context(s, features: .live(linked: false, served: everything))
        let unread = ThreadListPresenter(filter: .unread).list(s, context: ctx)
        #expect(unread.rows.isEmpty && unread.empty?.title == .threadsEmptyUnread && unread.note?.title == .statusNotLinked)
        let search = ThreadListPresenter(query: "zzz").list(s, context: ctx)
        #expect(search.rows.isEmpty && search.empty?.title == .searchNoResults && search.note?.title == .statusNotLinked)
        let all = ThreadListPresenter().list(s, context: ctx)
        #expect(all.rows.count == 1 && all.empty == nil && all.note?.title == .statusNotLinked)
    }

    @Test func theIndexReadsEveryMessageOnceAndAgreesWithTheThreads() {
        let s = store(contacts: [person(1, "Maya", [n1])], messages: messages)
        s.addOutgoing(OutgoingMessage(operationID: Data([1]), address: n3, body: "Sent from here", createdMs: 700))
        s.addOutgoing(OutgoingMessage(operationID: Data([2]), address: n1, body: "On my way", createdMs: 600))
        var keys = 0
        let index = ThreadIndex(s, keepTexts: true, key: { keys += 1; return PhoneFormat.matchKey($0) })
        // One grouping key per message or send, whatever the number of conversations (review U3-R1).
        #expect(keys == s.messages.count + s.outgoing.count && keys == 7)
        #expect(Set(index.newest.keys) == Set(s.conversations.map(\.id)))
        for c in s.conversations {
            let thread = s.thread(c.id)
            #expect(index.newest[c.id] == thread.last, "\(c.address)")
            #expect(index.texts[c.id]?.sorted() == thread.map { SearchText.fold($0.body) }.sorted(), "\(c.address)")
        }
        #expect(ThreadIndex(s, keepTexts: false).texts.isEmpty)
        // A row shows its conversation's newest item, a send from this iPhone too.
        let rows = ThreadListPresenter().list(s, context: context(s)).rows
        #expect(rows.map(\.address) == [n3, n1, n2, "INFO"])
        #expect(rows[0].preview == "Sent from here" && rows[1].preview == "On my way" && rows[1].sim == nil)
        #expect(ThreadListPresenter(query: "my way").list(s, context: context(s)).rows.map(\.address) == [n1])
    }

    @Test func aFewThousandMessagesListAndSearchQuickly() {
        // 3000 synthetic texts in 300 conversations. One `thread(_:)` scan per row took about 10 s for the list and as
        // long for a search in a debug build (review U3-R1); one pass takes well under a second.
        var addresses: [String] = []
        for i in 0..<300 {
            let area = 202 + i / 100, line = 100 + i % 100
            addresses.append("+1\(area)5550\(line)")
        }
        var texts: [SCv1_SmsMessage] = []
        for i in 0..<3000 {
            let t = UInt64(1_000 + i)
            texts.append(sms(UInt64(i + 1), addresses[i % 300], "Synthetic text \(i) about lunch", at: t, read: i % 7 != 0))
        }
        let s = store(messages: texts)
        let ctx = context(s)
        let clock = ContinuousClock()
        var listed = 0, found = -1, lunch = 0
        let list = clock.measure { listed = ThreadListPresenter().list(s, context: ctx).rows.count }
        let search = clock.measure { found = ThreadListPresenter(query: "zzz").list(s, context: ctx).rows.count }
        let match = clock.measure { lunch = ThreadListPresenter(query: "LUNCH").list(s, context: ctx).rows.count }
        #expect(listed == 300 && found == 0 && lunch == 300)
        for (name, d) in [("list", list), ("search", search), ("match", match)] {
            #expect(d < .seconds(3), "\(name) took \(d)")
        }
    }

    @Test func theFooterKeepsTheOlderMessagesStates() {
        #expect(ThreadListPresenter.footer(nil, syncCapped: true) == nil)
        #expect(ThreadListPresenter.footer(.available, syncCapped: false) == .loadMore)
        #expect(ThreadListPresenter.footer(.loading, syncCapped: false) == .loading)
        #expect(ThreadListPresenter.footer(.unknownOldest, syncCapped: false) == .unknown)
        #expect(ThreadListPresenter.footer(.nothingOlder, syncCapped: false) == .nothingOlder)
        #expect(ThreadListPresenter.footer(.full, syncCapped: false) == .full)
        #expect(ThreadListPresenter.footer(.nothingOlder, syncCapped: true) == .loadMore) // the tap lifts the sync's cap
        #expect(OlderFooter.allCases.filter(\.isTappable) == [.loadMore])
        #expect(Set(OlderFooter.allCases.map(\.word)).count == OlderFooter.allCases.count)
    }
}

extension ListOutcome where Row == ContactSection {
    var sections: [ContactSection] { rows }
}
