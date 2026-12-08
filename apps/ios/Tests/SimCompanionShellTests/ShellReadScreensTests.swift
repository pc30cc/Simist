// Host tests of NF-3 in the product shell (owner decision D38; docs/workstreams/WS-NF3.md section 11): the shell's
// screen reports (`ShellReadScreens`: told once per view, released only after told, hidden under the shell's own
// sheets, a Recents mode change as the old list going), the same `ShownScreens` counts as the development views when
// the live source passes them on, the sample phone reading its own made-up store by the live phone's rule in memory
// only (a thread shown reads its texts, Recents sees the missed call, a new sample phone starts unread again, nothing
// reaches a live store), and D38 item 3 (`RecentsMode`, the list of missed calls of their own: its rows, its earlier
// line and empty states, and that it shows every missed call not seen). Synthetic data only; numbers in
// +1 NPA 555-0100…0199.

import Foundation
import SimCompanionPhone
import SimCompanionProtocol
@testable import SimCompanionShell
import Testing

private let n1 = "+12025550101", n2 = "+12025550102", n3 = "+12025550103"
private let everything = Set(SCv1_CatalogueFeature.allCases.filter { $0 != .unspecified })
private let noCallLog = everything.subtracting([.callLogSync])

/// A sink that records every report.
@MainActor
private final class Recorder: ShellReadSink {
    var reports: [ShellReadReport] = []
    func readScreen(_ screen: ReadScreen, shown: Bool) { reports.append(ShellReadReport(screen: screen, shown: shown)) }
}

/// A sink that counts as `LiveShellSource` → `PhoneCenter.screenAppeared` / `screenDisappeared` do.
@MainActor
private final class Counting: ShellReadSink {
    var screens = ShownScreens()
    func readScreen(_ screen: ReadScreen, shown: Bool) {
        if shown { screens.appeared(screen) } else { screens.disappeared(screen) }
    }
}

private func shown(_ s: ReadScreen) -> ShellReadReport { ShellReadReport(screen: s, shown: true) }
private func gone(_ s: ReadScreen) -> ShellReadReport { ShellReadReport(screen: s, shown: false) }

private let callLog = ReadScreen.missedCalls(.callLog)
private let ownList = ReadScreen.missedCalls(.missedCalls)

@Suite struct ShellReadScreensTests {
    @MainActor @Test func aViewIsToldOnceAndReleasedOnlyAfterItWasTold() {
        let r = Recorder()
        let screens = ShellReadScreens(sink: r)
        let a = UUID(), b = UUID()
        let thread = ShellReadScreens.thread(n1)
        screens.show(thread, by: a)
        screens.show(thread, by: a) // SwiftUI's appearance again, without a disappearance
        #expect(r.reports == [shown(thread)] && screens.reported == [thread])
        screens.hide(b) // never appeared: releases nothing
        #expect(r.reports == [shown(thread)])
        // Another view of the same conversation: its own report, so the count stays right.
        screens.show(thread, by: b)
        screens.hide(a)
        screens.hide(a) // one too many: nothing
        #expect(r.reports == [shown(thread), shown(thread), gone(thread)] && screens.reported == [thread])
        screens.hide(b)
        #expect(r.reports.last == gone(thread) && r.reports.count == 4 && screens.reported.isEmpty)
    }

    @MainActor @Test func theShellsThreadIsTheMessagesListsConversation() {
        #expect(ShellReadScreens.thread(n1) == .thread(PhoneFormat.matchKey(n1), inNoticeSheet: false))
        #expect(ShellReadScreens.thread(n1) == ShellReadScreens.thread("+1 202 555 0101"), "one conversation")
    }

    @MainActor @Test func theShellsSheetsCoverTheScreensUnderThem() {
        let r = Recorder()
        let screens = ShellReadScreens(sink: r)
        let thread = ShellReadScreens.thread(n1)
        let view = UUID(), recents = UUID(), keypad = UUID(), tour = UUID()
        screens.show(thread, by: view)
        screens.show(callLog, by: recents)
        r.reports = []
        screens.coverShown(keypad)
        #expect(screens.covered && r.reports == [gone(thread), gone(callLog)])
        screens.coverShown(tour) // a second one over it: already covered
        screens.coverShown(keypad) // again: nothing
        #expect(r.reports.count == 2)
        // A view that comes and goes under the sheets is not told.
        let other = UUID()
        screens.show(ShellReadScreens.thread(n2), by: other)
        screens.hide(other)
        screens.hide(view) // gone under the sheet: it was told gone already
        #expect(r.reports.count == 2 && screens.reported == [callLog])
        screens.coverHidden(keypad)
        #expect(screens.covered && r.reports.count == 2, "the tour still covers them")
        screens.coverHidden(keypad) // not open: nothing
        screens.coverHidden(tour)
        #expect(!screens.covered && r.reports == [gone(thread), gone(callLog), shown(callLog)])
        screens.coverHidden(tour)
        #expect(r.reports.count == 3)
    }

    @MainActor @Test func aRecentsModeChangeIsTheOldListGoingAndTheNewOneAppearing() {
        let r = Recorder()
        let screens = ShellReadScreens(sink: r)
        let recents = UUID(), elsewhere = UUID()
        screens.update(ownList, by: recents) // not on display (a tab not selected): told when it appears
        #expect(r.reports.isEmpty && screens.reported.isEmpty)
        screens.show(callLog, by: recents)
        screens.update(ownList, by: recents) // the status no longer lists the call log
        #expect(r.reports == [shown(callLog), gone(callLog), shown(ownList)] && screens.reported == [ownList])
        screens.update(ownList, by: recents)
        screens.update(callLog, by: elsewhere)
        #expect(r.reports.count == 3)
        // Changed under a sheet: told when the sheet closes, the new list only.
        let sheet = UUID()
        screens.coverShown(sheet)
        screens.update(callLog, by: recents)
        screens.coverHidden(sheet)
        #expect(Array(r.reports.suffix(2)) == [gone(ownList), shown(callLog)] && r.reports.count == 5)
        screens.hide(recents)
        #expect(r.reports.last == gone(callLog))
    }

    /// The live source passes the reports to `PhoneCenter`, counted with the development views' (`ShownScreens`): a
    /// thread open in the shell and in a tapped notice's sheet is neither counted twice nor released early.
    @MainActor @Test func theShellAndTheDevelopmentViewsShareOneCount() {
        let live = Counting()
        let screens = ShellReadScreens(sink: live)
        let id = PhoneFormat.matchKey(n1)
        let shellThread = UUID()
        screens.show(ShellReadScreens.thread(n1), by: shellThread)
        screens.show(ShellReadScreens.thread(n1), by: shellThread)
        live.screens.threadAppeared(id, inNoticeSheet: true) // its notice tapped: the sheet over the shell
        #expect(live.screens.visibleThreads(covering: 1) == [id], "the sheet's thread")
        live.screens.threadDisappeared(id, inNoticeSheet: true)
        #expect(live.screens.visibleThreads(covering: 0) == [id], "the shell's thread still shows it")
        screens.hide(shellThread)
        #expect(live.screens.visibleThreads(covering: 0).isEmpty, "one appearance, one release")
        // The development Recents and the shell's call log: one list, a count each.
        let recents = UUID()
        live.screens.recentsAppeared()
        screens.show(callLog, by: recents)
        live.screens.recentsDisappeared()
        #expect(live.screens.recentsVisible(covering: 0))
        screens.update(ownList, by: recents)
        #expect(live.screens.visibleMissedLists(covering: 0) == [.missedCalls])
        screens.coverShown(UUID())
        #expect(live.screens.visibleMissedLists(covering: 0).isEmpty, "the keypad over it")
        screens.hide(recents)
        #expect(live.screens == ShownScreens(), "nothing left over")
    }

    /// The sample phone notes every report, the newest kept (what it reads: `SampleReadTests`).
    @MainActor @Test func theSamplePhoneNotesTheReports() throws {
        let src = DemoShellSource(nowMs: sampleNow, text: try shellText("en"))
        let screens = ShellReadScreens(sink: src)
        let view = UUID(), recents = UUID()
        let first = src.store.conversations[0].address
        for c in src.store.conversations { screens.show(ShellReadScreens.thread(c.address), by: view) }
        screens.show(callLog, by: recents)
        screens.update(ownList, by: recents)
        screens.hide(view)
        screens.hide(recents)
        #expect(src.readReports.first == shown(ShellReadScreens.thread(first)))
        #expect(src.readReports.last == gone(ownList))
        // Bounded: the newest kept.
        for _ in 0..<(DemoShellSource.maxReadReports + 5) { src.readScreen(callLog, shown: true) }
        #expect(src.readReports.count == DemoShellSource.maxReadReports && src.readReports.last == shown(callLog))
    }
}

// MARK: - The sample phone reads its made-up store (in memory only)

private let sampleNow: UInt64 = 2_000_000_000_000

/// Counts what the sample phone tells the app's views, as the app's observable counter (`DemoStoreChanges`) is told.
@MainActor
private final class StoreChanges: SampleStoreChanges {
    var reads = 0
    var changes = 0
    func read() { reads += 1 }
    func changed() { changes += 1 }
}

@MainActor
private func unread(_ s: ConversationStore, _ id: String) -> Int? { s.conversations.first { $0.id == id }?.unread }

@Suite struct SampleReadTests {
    /// A sample thread on display reads its made-up texts as the live phone's thread does: its row's count, the Unread
    /// filter and the Messages tab's badge drop, the other threads keep theirs, and the views are told to draw again.
    @MainActor @Test func aSampleThreadShownIsReadAndTheCountsDrop() throws {
        let changes = StoreChanges()
        let src = DemoShellSource(nowMs: sampleNow, text: try shellText("en"), changes: changes)
        let store = src.store
        #expect(changes.reads == 1, "a view that reads the store is told of its changes")
        #expect(store.badgeCounts == BadgeCounts(unreadTexts: 3, unseenMissedCalls: 1))
        let lina = try #require(store.conversations.first { $0.unread == 2 })
        let code = try #require(store.conversations.first { $0.unread == 1 })
        let context = src.listContext(region: nil)
        #expect(ThreadListPresenter(filter: .unread).list(store, context: context).rows.count == 2)
        let screens = ShellReadScreens(sink: src)
        let view = UUID(), sheet = UUID()
        // Read only on display: a view that appears under one of the shell's sheets reads nothing until it closes.
        screens.coverShown(sheet)
        screens.show(ShellReadScreens.thread(lina.address), by: view)
        #expect(ThreadListPresenter.unreadCount(store) == 3 && changes.changes == 0)
        // A report of a screen going reads nothing either.
        src.readScreen(ShellReadScreens.thread(code.address), shown: false)
        #expect(unread(store, code.id) == 1 && changes.changes == 0)
        screens.coverHidden(sheet) // on display now
        #expect(unread(store, lina.id) == 0, "the thread shown is read")
        #expect(unread(store, code.id) == 1, "only the thread shown")
        #expect(ThreadListPresenter.unreadCount(store) == 1, "the Messages tab's badge drops")
        #expect(ThreadListPresenter(filter: .unread).list(store, context: context).rows.map(\.id) == [code.id])
        #expect(store.badgeCounts == BadgeCounts(unreadTexts: 1, unseenMissedCalls: 1), "a thread sees no missed call")
        #expect(changes.changes == 1, "the views are drawn again")
        // Gone and shown again, or a second view of it: nothing more to read, nothing to draw again.
        screens.hide(view)
        screens.show(ShellReadScreens.thread(lina.address), by: view)
        screens.show(ShellReadScreens.thread(lina.address), by: UUID())
        #expect(ThreadListPresenter.unreadCount(store) == 1 && changes.changes == 1)
        // The last unread thread: none left.
        screens.show(ShellReadScreens.thread(code.address), by: UUID())
        #expect(ThreadListPresenter.unreadCount(store) == 0 && changes.changes == 2)
        #expect(ThreadListPresenter(filter: .unread).list(store, context: context).rows.isEmpty)
        // Reading changes nothing else: the same conversations and calls.
        let made = src.dataset.makeStore()
        #expect(store.conversations.map(\.id) == made.conversations.map(\.id) && store.recents == made.recents)
    }

    /// The sample phone's Recents (the call log's list: the sample phone always shows it) sees its missed call, as the
    /// live call log's Recents sees the calls its sync listed; the list of their own sees every one (D38 item 3).
    @MainActor @Test func theSampleRecentsSeesItsMissedCall() throws {
        let changes = StoreChanges()
        let src = DemoShellSource(nowMs: sampleNow, text: try shellText("en"), changes: changes)
        let mode = RecentsMode.of(src.featureContext)
        #expect(mode == .callLog)
        #expect(src.dataset.missedCallRefs.count == 1)
        #expect(src.store.readState.unseenCallRefs == src.dataset.missedCallRefs, "not seen yet")
        let screens = ShellReadScreens(sink: src)
        let recents = UUID()
        screens.show(mode.screen, by: recents)
        #expect(src.store.badgeCounts == BadgeCounts(unreadTexts: 3, unseenMissedCalls: 0), "seen; the texts stay unread")
        #expect(src.store.readState.unseenCallRefs.isEmpty && changes.changes == 1)
        // A missed call seen is still a missed call in Recents.
        #expect(RecentsPresenter(filter: .missed).list(src.store, context: src.listContext(region: nil)).rows.count == 1)
        screens.hide(recents)
        screens.show(mode.screen, by: recents)
        #expect(changes.changes == 1, "nothing more to see")
        // The list of their own sees it too.
        let other = DemoShellSource(nowMs: sampleNow, text: try shellText("en"))
        other.readScreen(ownList, shown: true)
        #expect(other.store.badgeCounts == BadgeCounts(unreadTexts: 3, unseenMissedCalls: 0))
        // A list going sees nothing.
        let third = DemoShellSource(nowMs: sampleNow, text: try shellText("en"))
        third.readScreen(callLog, shown: false)
        #expect(third.store.badgeCounts.unseenMissedCalls == 1)
    }

    /// The read state lives as long as the sample phone's source: a new one (switching back to the sample phone, a
    /// relaunch) starts from the made-up unread texts and missed call again; two never share it.
    @MainActor @Test func aNewSamplePhoneStartsUnreadAgain() throws {
        let text = try shellText("en")
        let first = DemoShellSource(nowMs: sampleNow, text: text)
        let unreadAtStart = first.store.conversations.map(\.unread)
        let screens = ShellReadScreens(sink: first)
        for c in first.store.conversations { screens.show(ShellReadScreens.thread(c.address), by: UUID()) }
        screens.show(callLog, by: UUID())
        #expect(first.store.badgeCounts == .zero && ThreadListPresenter.unreadCount(first.store) == 0)
        let second = DemoShellSource(nowMs: sampleNow, text: text)
        #expect(second.store.badgeCounts == BadgeCounts(unreadTexts: 3, unseenMissedCalls: 1))
        #expect(ThreadListPresenter.unreadCount(second.store) == 3)
        #expect(second.store.conversations.map(\.unread) == unreadAtStart)
        #expect(first.store.badgeCounts == .zero, "the first keeps what it read while it lives")
        #expect(first.store !== second.store)
    }

    /// Nothing the sample phone reads reaches a live phone's store (here one with an unread text in a conversation of
    /// the same number and a missed call not seen, as `PhoneCenter.store` would hold them), and its read marks are in
    /// memory only: it has no file, no `PhoneCenter`, no notifier and no app badge to set.
    @MainActor @Test func nothingReachesTheLivePhone() throws {
        let marks = MemoryReadMarksStore()
        let live = ConversationStore(noticeMarks: MemorySmsNoticeMarkStore(), readMarks: marks, nowMs: { sampleNow })
        var ev = SCv1_SmsEvent()
        ev.kind = .received
        ev.eventSeq = 1
        ev.message.id = 9_001
        ev.message.threadID = 4
        ev.message.address = n3
        ev.message.body = "Synthetic test text"
        ev.message.box = .inbox
        ev.message.timestampMs = sampleNow - 60_000
        live.observe(envelope { $0.smsEvent = ev }, authenticated: true)
        live.observe(envelope { $0.missedCall = call(5, n3, at: sampleNow - 120_000) }, authenticated: true)
        live.readState.textsSettled()
        let before = (live.badgeCounts, live.conversations.map(\.unread), marks.saves, marks.marks)
        #expect(before.0 == BadgeCounts(unreadTexts: 1, unseenMissedCalls: 1))

        let src = DemoShellSource(nowMs: sampleNow, text: try shellText("en"))
        #expect(src.store.conversations.contains { $0.id == PhoneFormat.matchKey(n3) }, "the same conversation key")
        let screens = ShellReadScreens(sink: src)
        for c in src.store.conversations { screens.show(ShellReadScreens.thread(c.address), by: UUID()) }
        let recents = UUID()
        screens.show(callLog, by: recents)
        screens.update(ownList, by: recents)
        #expect(src.store.badgeCounts == .zero)
        #expect(live.badgeCounts == before.0 && live.conversations.map(\.unread) == before.1)
        #expect(marks.saves == before.2 && marks.marks == before.3, "the live marks are not written")

        // The sample phone's marks: in memory, never a file.
        let stored = Mirror(reflecting: src.store.readState).children.first { $0.label == "store" }?.value
        let memory = try #require(stored as? MemoryReadMarksStore)
        #expect(memory.marks?.threads.isEmpty == false && memory.marks?.unseenCalls.isEmpty == true)
    }
}

// MARK: - D38 item 3: Recents without a call log

private func envelope(_ fill: (inout SCv1_Envelope) -> Void) -> SCv1_Envelope {
    var e = SCv1_Envelope()
    fill(&e)
    return e
}

private func call(_ ref: UInt8, _ number: String, at t: UInt64, presentation: SCv1_NumberPresentation = .allowed,
                  logID: UInt64 = 0) -> SCv1_MissedCall {
    var m = SCv1_MissedCall()
    m.callRef = Data(repeating: ref, count: 16)
    m.number = presentation == .allowed ? number : ""
    m.presentation = presentation
    m.startedMs = t
    m.callLogID = logID
    return m
}

private func store(_ calls: [SCv1_MissedCall], marks: ReadMarksStore = MemoryReadMarksStore()) -> ConversationStore {
    let s = ConversationStore(noticeMarks: MemorySmsNoticeMarkStore(), readMarks: marks, nowMs: { 2_000_000_000_000 })
    for m in calls { s.observe(envelope { $0.missedCall = m }, authenticated: true) }
    return s
}

private func context(_ s: ConversationStore, features: FeatureContext = .live(linked: true, served: noCallLog))
    -> ListContext {
    ListContext(sample: false, features: features, sims: [], region: nil, name: { s.name(for: $0) })
}

@Suite struct RecentsWithoutCallLogTests {
    @Test func theModeFollowsTheServedCallLog() {
        #expect(RecentsMode.of(.sample) == .callLog)
        #expect(RecentsMode.of(.live(linked: true, served: nil)) == .callLog, "no status yet: as before")
        #expect(RecentsMode.of(.live(linked: false, served: nil)) == .callLog)
        #expect(RecentsMode.of(.live(linked: true, served: everything)) == .callLog)
        #expect(RecentsMode.of(.live(linked: true, served: noCallLog)) == .missedCalls)
        #expect(RecentsMode.of(.live(linked: false, served: noCallLog)) == .missedCalls, "the last status")
        #expect(RecentsMode.of(.live(linked: true, served: [])) == .missedCalls)
        #expect(RecentsMode.callLog.screen == .missedCalls(.callLog))
        #expect(RecentsMode.missedCalls.screen == .missedCalls(.missedCalls))
    }

    @Test func theRowsAreTheMissedCallsNewestFirstUnderAnHonestHeader() {
        let s = store([call(1, n1, at: 300, logID: 41), call(2, n2, at: 500), call(3, n3, at: 300),
                       call(4, "", at: 400, presentation: .restricted)])
        let out = RecentsPresenter().missedList(s, context: context(s))
        #expect(out.rows.map(\.ref) == [2, 4, 3, 1].map { Data(repeating: $0, count: 16) }, "a tie: the later first")
        #expect(out.header.title == .recentsMissedOnlyTitle && out.header.detail == .recentsMissedOnlyDetail)
        #expect(out.allow == .reasonNotSharedAllow)
        #expect(out.earlier == 0 && out.empty == nil && out.note == nil)
        // Drawn as Recents' missed rows: the kind's word, the number, the call-log id when the gateway knew it.
        #expect(out.rows.allSatisfy { $0.row.kind == .missed })
        #expect(out.rows[0].row.number == n2 && out.rows[0].row.startedMs == 500)
        #expect(out.rows[3].row.id == 41 && out.rows[0].row.id == 0)
        #expect(out.rows[1].row.number == nil && !out.rows[1].row.hasDetails, "a withheld caller: nothing to open")
        #expect(out.rows[0].row.callBack == .available)
        // Search matches rows by number.
        let found = RecentsPresenter(query: "0102").missedList(s, context: context(s))
        #expect(found.rows.map(\.row.number) == [n2])
    }

    @Test func theCallsAnEarlierProcessNotedAreOneLineUnderTheRows() {
        let marks = MemoryReadMarksStore(ReadMarks(unseenCalls: [Data(repeating: 8, count: 16),
                                                                 Data(repeating: 9, count: 16)]))
        let s = store([call(1, n1, at: 100)], marks: marks)
        let out = RecentsPresenter().missedList(s, context: context(s))
        #expect(out.rows.count == 1 && out.earlier == 2 && out.empty == nil)
        // The rows and the line together are every missed call not seen: the list sees all of them (NF-3).
        #expect(out.rows.count + out.earlier == s.readState.unseenMissedCalls)
        _ = s.refreshReadState(visible: [], missedLists: [.missedCalls]) // the list on display
        #expect(s.readState.unseenMissedCalls == 0)
        let seen = RecentsPresenter().missedList(s, context: context(s))
        #expect(seen.rows.count == 1 && seen.earlier == 0, "a seen call stays a row; the line goes")
        // While searching the line is not shown (a search matches rows only).
        let only = store([], marks: MemoryReadMarksStore(ReadMarks(unseenCalls: [Data(repeating: 8, count: 16)])))
        #expect(RecentsPresenter().missedList(only, context: context(only)).earlier == 1)
        #expect(RecentsPresenter().missedList(only, context: context(only)).empty == nil)
        let searching = RecentsPresenter(query: "zzz").missedList(only, context: context(only))
        #expect(searching.earlier == 0 && searching.rows.isEmpty && searching.empty?.title == .recentsEmptyMissed)
    }

    @Test func itsEmptyStatesSayWhy() {
        let none = store([])
        #expect(RecentsPresenter().missedList(none, context: context(none)).empty?.title == .recentsEmptyMissed)
        let noEvents = context(none, features: .live(linked: true, served: noCallLog.subtracting([.callEvents])))
        let blocked = RecentsPresenter().missedList(none, context: noEvents)
        #expect(blocked.empty?.title == .pillNotShared && blocked.empty?.detail == .reasonNotSharedDefaultPhoneApp)
        let some = store([call(1, n1, at: 100)])
        let miss = RecentsPresenter(query: "zzz").missedList(some, context: context(some))
        #expect(miss.rows.isEmpty && miss.empty?.title == .searchNoResults)
        // Not linked now: the reason above, the calls held from earlier stay.
        let away = RecentsPresenter().missedList(some, context: context(some, features: .live(linked: false, served: noCallLog)))
        #expect(away.note?.title == .statusNotLinked && away.rows.count == 1 && away.empty == nil)
        #expect(away.rows[0].row.callBack == .unavailable(.reasonNotLinked))
    }
}
