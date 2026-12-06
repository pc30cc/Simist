// Host tests of the shell's list presenters (Recents, Contacts, Messages) on synthetic ConversationStore fixtures:
// the Missed filter, search folding (case, accents, Arabic / Persian letter variants, Persian and Arabic-Indic digits),
// unread counts, A–Z sections, and which actions and empty states each feature state gives. Only deterministic
// collation cases: names are compared by code point, never by locale collation, which Linux and Apple Foundation
// do differently. Synthetic data only; numbers in +1 NPA 555-0100…0199.

import Foundation
import SimCompanionPhone
import SimCompanionProtocol
import SimCompanionShell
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

    @Test func aRowsInfoButtonFindsTheContactByItsLastTenDigits() {
        let contacts = [person(1, "Maya", ["+1 (202) 555-0101"]), person(2, "Omar", [n2])]
        #expect(ContactsPresenter.contact(matching: "2025550101", in: contacts)?.id == 1)
        #expect(ContactsPresenter.contact(matching: "+1 202 555 0102", in: contacts)?.id == 2)
        #expect(ContactsPresenter.contact(matching: n3, in: contacts) == nil)
        #expect(ContactsPresenter.contact(matching: "", in: contacts) == nil)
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
