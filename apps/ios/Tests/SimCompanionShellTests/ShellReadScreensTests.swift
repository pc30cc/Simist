// Host tests of NF-3 in the product shell (owner decision D38; docs/workstreams/WS-NF3.md section 11): the shell's
// screen reports (`ShellReadScreens`: told once per view, released only after told, hidden under the shell's own
// sheets, a change of the list a view shows as the old list going), the same `ShownScreens` counts as the development
// views when the live source passes them on, and the sample phone noting them and changing nothing. Synthetic data
// only; numbers in +1 NPA 555-0100…0199.

import Foundation
import SimCompanionPhone
import SimCompanionProtocol
@testable import SimCompanionShell
import Testing

private let n1 = "+12025550101", n2 = "+12025550102"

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

    /// The sample phone notes the reports and changes nothing: no read state of the live phone, and its own made-up
    /// unread texts and missed calls stay.
    @MainActor @Test func theSamplePhoneNotesTheReportsAndChangesNothing() throws {
        let src = DemoShellSource(nowMs: 2_000_000_000_000, text: try shellText("en"))
        let before = (src.store.badgeCounts, src.store.conversations.map(\.unread), src.store.readState.unseenCallRefs)
        let screens = ShellReadScreens(sink: src)
        let view = UUID(), recents = UUID()
        for c in src.store.conversations { screens.show(ShellReadScreens.thread(c.address), by: view) }
        screens.show(callLog, by: recents)
        screens.update(ownList, by: recents)
        screens.hide(view)
        screens.hide(recents)
        #expect(src.readReports.first == shown(ShellReadScreens.thread(src.store.conversations[0].address)))
        #expect(src.readReports.last == gone(ownList))
        let after = (src.store.badgeCounts, src.store.conversations.map(\.unread), src.store.readState.unseenCallRefs)
        #expect(before.0 == after.0 && before.1 == after.1 && before.2 == after.2)
        #expect(src.store.badgeCounts.unreadTexts > 0, "the made-up unread texts stay")
        // Bounded: the newest kept.
        for _ in 0..<(DemoShellSource.maxReadReports + 5) { src.readScreen(callLog, shown: true) }
        #expect(src.readReports.count == DemoShellSource.maxReadReports && src.readReports.last == shown(callLog))
    }
}
