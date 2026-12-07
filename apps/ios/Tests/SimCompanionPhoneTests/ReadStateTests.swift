// Host tests of NF-3's pure read state (ReadState.swift): the badge's arithmetic, clearing when a thread or the missed
// list is opened, the Android phone's read flag, a Reply, when the badge is set, Unpair, the marks across a relaunch, a
// file that cannot be read, which notices go and which are posted at all, texts that come in late or before the texts
// are known (through the store's real sync and recovery), and which screens count as shown. Fictional +1 555 0100 xx
// numbers, invented texts and made-up ids only.

import Foundation
import SimCompanionCommands
import SimCompanionPhone
import SimCompanionProtocol
import Testing

private let alice = "+15550100042" // fictional
private let bob = "+15550100077" // fictional
/// The Android conversation ids (`thread_id`) of the two conversations.
private let aliceThread: UInt64 = 7
private let bobThread: UInt64 = 9

private func sms(_ id: UInt64, from address: String = alice, thread: UInt64 = aliceThread, box: SCv1_SmsBox = .inbox,
                 read: Bool = false) -> SCv1_SmsMessage {
    var m = SCv1_SmsMessage()
    m.id = id
    m.threadID = thread
    m.address = address
    m.box = box
    m.body = "Invented text \(id)"
    m.timestampMs = 1_000 + id
    m.read = read
    return m
}

private func page(_ ms: [SCv1_SmsMessage]) -> SCv1_Envelope {
    var p = SCv1_SmsPage()
    p.messages = ms
    p.nextCursor = Data([1])
    var e = SCv1_Envelope()
    e.smsPage = p
    return e
}

private func event(_ kind: SCv1_SmsEventKind, _ m: SCv1_SmsMessage, seq: UInt64) -> SCv1_Envelope {
    var ev = SCv1_SmsEvent()
    ev.kind = kind
    ev.message = m
    ev.eventSeq = seq
    var e = SCv1_Envelope()
    e.smsEvent = ev
    return e
}

private func callRef(_ b: UInt8) -> Data { Data(repeating: b, count: 16) }

private func missed(_ b: UInt8) -> SCv1_Envelope {
    var m = SCv1_MissedCall()
    m.callRef = callRef(b)
    m.number = bob
    m.presentation = .allowed
    m.startedMs = 1_700_000_000_000
    var e = SCv1_Envelope()
    e.missedCall = m
    return e
}

private var aliceID: String { PhoneFormat.matchKey(alice) }
private var bobID: String { PhoneFormat.matchKey(bob) }

/// A store holding: two unread texts from Alice (ids 10, 11), one from Bob (12), one from Bob already read on the
/// Android phone (13), one sent to Bob (14); and two missed calls.
private func filledStore(_ marks: ReadMarksStore = MemoryReadMarksStore()) -> ConversationStore {
    let s = ConversationStore(readMarks: marks)
    s.observe(page([sms(10), sms(11), sms(12, from: bob, thread: bobThread), sms(13, from: bob, thread: bobThread, read: true),
                    sms(14, from: bob, thread: bobThread, box: .sent, read: true)]), authenticated: true)
    s.observe(missed(1), authenticated: true)
    s.observe(missed(2), authenticated: true)
    return s
}

private func unread(_ s: ConversationStore, _ id: String) -> Int? { s.conversations.first { $0.id == id }?.unread }

/// Gateway timestamps of `Session`'s texts: after the first full sync's floor.
private let floorMs: UInt64 = 1_700_000_000_000
private let dayMs: UInt64 = 86_400_000

private func dated(_ id: UInt64, at ts: UInt64, read: Bool = false) -> SCv1_SmsMessage {
    var m = sms(id, read: read)
    m.timestampMs = ts
    return m
}

/// The store as the app drives it: a session of `CommandClient` (its SMS cursor sync, its `sms_event`s sorted by
/// `eventClass`), the store's own notice mark (`SmsNoticeMark`) and its recovery, and `post` as `PhoneCenter.post`.
private final class Session {
    final class Clock { var now = floorMs }
    let clock = Clock()
    let client = CommandClient(nowMs: { 1_000 }, random: { n in Data((0..<n).map { _ in UInt8.random(in: 0...255) }) })
    let marks: MemoryReadMarksStore
    let store: ConversationStore
    private var sent: [SCv1_Envelope] = []
    private var seq: UInt64 = 0

    init(_ marks: MemoryReadMarksStore = MemoryReadMarksStore(), noticeMarks: SmsNoticeMarkStore = MemorySmsNoticeMarkStore()) {
        self.marks = marks
        let c = clock
        store = ConversationStore(noticeMarks: noticeMarks, readMarks: marks, nowMs: { c.now })
    }

    /// A session comes up (READY, then the Android phone's status).
    func connect() {
        client.sessionReady(minor: 1, authenticated: true) { [unowned self] fill in
            var e = SCv1_Envelope()
            e.messageID = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
            fill(&e)
            self.sent.append(e)
            return true
        }
        var st = SCv1_DeviceStatus()
        st.revision = 1
        st.features = [.smsSync, .smsEvents, .callLogSync]
        var e = SCv1_Envelope()
        e.deviceStatus = st
        deliver(e)
    }

    @discardableResult
    func deliver(_ e: SCv1_Envelope) -> [PhoneNotice] {
        let n = store.observe(e, client: client)
        client.receive(e)
        return n
    }

    func received(_ m: SCv1_SmsMessage) -> [PhoneNotice] {
        seq += 1
        return deliver(event(.received, m, seq: seq))
    }

    /// One page of the SMS cursor sync, answering the request it sends.
    func syncPage(_ ms: [SCv1_SmsMessage], more: Bool = false) -> [PhoneNotice] {
        _ = client.requestSync(.sms)
        var p = SCv1_SmsPage()
        p.messages = ms
        p.hasMore_p = more
        p.nextCursor = Data([UInt8(truncatingIfNeeded: ms.count)])
        var e = SCv1_Envelope()
        e.correlationID = sent.last!.messageID
        e.smsPage = p
        return deliver(e)
    }

    /// `PhoneCenter.post`: the read state follows the screens first, then what still tells something is posted.
    func post(_ notices: [PhoneNotice], visible: Set<String> = [], recents: Bool = false)
        -> (posted: [String], refresh: ReadState.Refresh) {
        let r = store.refreshReadState(visible: visible, missedListOpened: recents)
        return (notices.filter { store.needsPosting($0) }.map(\.identifier), r)
    }

    /// The first full sync of the pairing ([ids], dated before its floor: history, silent), then its texts are known.
    func paired(_ ids: ClosedRange<UInt64>) {
        connect()
        #expect(syncPage(ids.map { dated($0, at: floorMs - 1_000 + $0) }).isEmpty)
        store.readState.textsSettled()
    }
}

@Suite struct ReadStateTests {
    // MARK: Badge arithmetic

    @Test func theBadgeIsUnreadReceivedTextsPlusUnseenMissedCalls() {
        let s = filledStore()
        #expect(s.badgeCounts == BadgeCounts(unreadTexts: 3, unseenMissedCalls: 2))
        #expect(s.badgeCounts.badge == 5)
        // The in-app counts are the same notion (the conversations list's marks, the UI shell's tab badges later).
        #expect(unread(s, aliceID) == 2 && unread(s, bobID) == 1)
    }

    @Test func theBadgeIsNeverNegative() {
        #expect(BadgeCounts(unreadTexts: -3, unseenMissedCalls: -1).badge == 0)
        #expect(BadgeCounts(unreadTexts: -3, unseenMissedCalls: 2) == BadgeCounts(unreadTexts: 0, unseenMissedCalls: 2))
        #expect(BadgeCounts(unreadTexts: Int.max, unseenMissedCalls: 1).badge == Int.max)
        #expect(BadgeCounts.zero.badge == 0)
        let r = ReadState()
        #expect(r.missedCallsSeen().isEmpty && r.missedCallsSeen(in: Set(MissedCallsList.allCases)).isEmpty)
        r.read(conversation: aliceID, in: [sms(10)])
        r.read(conversation: aliceID, in: [sms(10)])
        #expect(r.counts([sms(10)]) == .zero)
        r.textsSettled()
        #expect(r.refresh([sms(10)], visible: [], missedListOpened: true).badge == 0)
    }

    @Test func duplicatesAreCountedOnce() {
        let s = filledStore()
        // The same text again, by an event and by a page: one text.
        s.observe(event(.received, sms(15), seq: 1), authenticated: true)
        s.observe(page([sms(15)]), authenticated: true)
        // The same missed call reported twice: one call.
        s.observe(missed(2), authenticated: true)
        #expect(s.badgeCounts == BadgeCounts(unreadTexts: 4, unseenMissedCalls: 2))
        let r = ReadState()
        r.noteMissedCall(callRef(3))
        r.noteMissedCall(callRef(3))
        r.noteMissedCall(Data()) // no reference: nothing to count
        #expect(r.counts([sms(20), sms(20), sms(21)]) == BadgeCounts(unreadTexts: 2, unseenMissedCalls: 1))
    }

    // MARK: Clearing on open

    @Test func openingAThreadClearsThatThreadOnly() {
        let s = filledStore()
        s.readState.textsSettled()
        #expect(s.refreshReadState(visible: [], missedListOpened: false).badge == 5)
        let r = s.refreshReadState(visible: [aliceID], missedListOpened: false)
        #expect(r.read == [10, 11], "their notices go")
        #expect(r.counts == BadgeCounts(unreadTexts: 1, unseenMissedCalls: 2) && r.badge == 3)
        #expect(unread(s, aliceID) == 0 && unread(s, bobID) == 1)
        #expect(s.receivedRead(10) && !s.receivedRead(12) && !s.receivedRead(99))
        #expect(s.receivedIDs(conversation: aliceID) == [10, 11] && s.receivedIDs(conversation: bobID) == [12, 13])
        // Closed again: a later text of the conversation is unread; an older row it brings later (a page, "Load
        // older") is covered by the conversation's mark.
        s.observe(event(.received, sms(16), seq: 1), authenticated: true)
        s.observe(page([sms(5)]), authenticated: true)
        let later = s.refreshReadState(visible: [], missedListOpened: false)
        #expect(later.read.isEmpty && later.counts.unreadTexts == 2 && later.badge == 4)
        #expect(unread(s, aliceID) == 1)
    }

    @Test func aThreadOnScreenReadsTextsAsTheyArrive() {
        let s = filledStore()
        s.readState.textsSettled()
        _ = s.refreshReadState(visible: [bobID], missedListOpened: false)
        s.observe(event(.received, sms(17, from: bob, thread: bobThread), seq: 1), authenticated: true)
        #expect(!s.receivedRead(17))
        // The app refreshes after the store took the text and before its notice: it is read then, so not posted.
        let r = s.refreshReadState(visible: [bobID], missedListOpened: false)
        #expect(s.receivedRead(17))
        #expect(r.counts.unreadTexts == 2 && r.read.isEmpty)
        // A text without an Android conversation id is read as a row, in this process.
        s.observe(event(.received, sms(18, from: bob, thread: 0), seq: 2), authenticated: true)
        #expect(!s.receivedRead(18))
        #expect(s.refreshReadState(visible: [bobID], missedListOpened: false).counts.unreadTexts == 2)
        #expect(s.receivedRead(18))
    }

    @Test func aTextThatComesInLateBelowOneReadHereStaysUnreadUntilItsThreadIsReadAgain() {
        let run = Session()
        run.paired(1...10)
        // Text 11's event is lost; 12 comes live and its thread is read: the mark covers 11, never shown.
        run.clock.now = floorMs + 60_000
        #expect(run.post(run.received(dated(12, at: run.clock.now))).posted == ["sms-12"])
        _ = run.post([], visible: [aliceID])
        // The sync recovers 11 (new to this iPhone): it came in late, so unread and posted.
        let recovered = run.syncPage([dated(11, at: floorMs + 30_000)])
        #expect(recovered.map(\.identifier) == ["sms-11"])
        let after = run.post(recovered)
        #expect(after.posted == ["sms-11"] && after.refresh.counts.unreadTexts == 1 && !run.store.receivedRead(11))
        #expect(unread(run.store, aliceID) == 1)
        // A page that brings it again (held now) changes nothing; its thread read again reads it.
        #expect(run.syncPage([dated(11, at: floorMs + 30_000)]).isEmpty && !run.store.receivedRead(11))
        let r = run.post([], visible: [aliceID])
        #expect(r.refresh.read == [11] && r.refresh.counts.unreadTexts == 0 && run.store.receivedRead(11))
        // A text whose event comes after a later text of its conversation was read here is late the same way.
        _ = run.post([], visible: [])
        #expect(run.post(run.received(dated(14, at: run.clock.now))).posted == ["sms-14"])
        _ = run.post([], visible: [aliceID])
        _ = run.post([], visible: [])
        let delayed = run.post(run.received(dated(13, at: run.clock.now)))
        #expect(delayed.posted == ["sms-13"] && delayed.refresh.counts.unreadTexts == 1 && !run.store.receivedRead(13))
        // What the sweep of notices asks: read on the Android phone or here; received texts held only.
        #expect(run.store.receivedRead(12) && !run.store.receivedRead(99))
    }

    /// A text an earlier process of the app knew (at or below the sync mark, or notified by it) is not new to this
    /// iPhone when its event comes again: covered by the mark, it stays read. One new to it below the mark is late.
    @Test func aTextAnEarlierProcessKnewIsNotLateWhenItsEventComesAgain() {
        let marks = MemoryReadMarksStore()
        let notices = MemorySmsNoticeMarkStore()
        let first = Session(marks, noticeMarks: notices)
        first.paired(1...10)
        first.clock.now = floorMs + 60_000
        #expect(first.post(first.received(dated(12, at: first.clock.now))).posted == ["sms-12"])
        _ = first.post([], visible: [aliceID]) // read up to 12: also text 10 (history, unread on the Android phone)
        // A new process: the events of 10 and 12 come again (backlog of its first session).
        let next = Session(marks, noticeMarks: notices)
        next.clock.now = floorMs + dayMs
        next.connect()
        _ = next.received(dated(10, at: floorMs - 1_000 + 10))
        _ = next.received(dated(12, at: floorMs + 60_000))
        #expect(next.store.receivedRead(10), "at or below the sync mark: known before")
        #expect(next.store.receivedRead(12), "notified by the earlier process: known before")
        _ = next.received(dated(11, at: floorMs + 30_000))
        #expect(!next.store.receivedRead(11), "new to this iPhone, below the mark: late")
    }

    /// Review round 2 (b): a backlog event's text is held and shown at once; read in its thread, it is not notified
    /// again nor counted unread when the session's sync recovers it (the store knew it held it: not new to this iPhone).
    @Test func aBacklogTextReadInItsThreadIsNeitherPostedNorUnreadWhenTheSyncRecoversIt() {
        let run = Session()
        run.paired(1...10)
        // A day later, a session whose opening brings texts 11 to 13 as events: backlog (dated before the session).
        run.client.sessionEnded()
        run.clock.now = floorMs + dayMs
        run.connect()
        var events: [PhoneNotice] = []
        for id in UInt64(11)...13 { events += run.received(dated(id, at: floorMs + id * 60_000)) }
        #expect(events.isEmpty, "backlog: held, its notice left to the recovery")
        #expect(run.post([], visible: [aliceID]).refresh.counts.unreadTexts == 0)
        _ = run.post([], visible: [])
        // The sync recovers them: the recovery has its notices, none of which is posted; nothing is unread.
        let recovered = run.syncPage((UInt64(11)...13).map { dated($0, at: floorMs + $0 * 60_000) })
        #expect(recovered.map(\.identifier) == ["sms-11", "sms-12", "sms-13"])
        let after = run.post(recovered)
        #expect(after.posted.isEmpty, "read on this iPhone already")
        #expect(after.refresh.counts == .zero && after.refresh.badge == nil, "0, as set when the thread was read")
        // Read before the texts were known (in memory only), the same.
        let early = Session()
        early.connect()
        #expect(early.syncPage((1...10).map { dated($0, at: floorMs - 1_000 + $0) }).isEmpty)
        early.client.sessionEnded()
        early.clock.now = floorMs + dayMs
        early.connect()
        for id in UInt64(11)...13 { _ = early.received(dated(id, at: floorMs + id * 60_000)) }
        _ = early.post([], visible: [aliceID])
        _ = early.post([], visible: [])
        let again = early.syncPage((UInt64(11)...13).map { dated($0, at: floorMs + $0 * 60_000) })
        early.store.readState.textsSettled()
        let settled = early.post(again)
        #expect(again.count == 3 && settled.posted.isEmpty && settled.refresh.counts.unreadTexts == 0)
    }

    /// Review round 2 (a): texts the recovery counts in its summary (beyond `maxRecoveredNotices`) come in late too.
    @Test func recoveredTextsCountedInTheSummaryComeInLateToo() {
        let run = Session()
        run.paired(1...10)
        // Live; the events of 11 to 19 are lost, 20 comes live and its thread is read (only 20 held).
        run.clock.now = floorMs + 60_000
        #expect(run.post(run.received(dated(20, at: run.clock.now))).posted == ["sms-20"])
        _ = run.post([], visible: [aliceID])
        _ = run.post([], visible: [])
        // The sync brings 11 to 19: three notices and the summary of six; all nine are unread, never shown.
        let recovered = run.syncPage((UInt64(11)...19).map { dated($0, at: floorMs + $0) })
        #expect(recovered.map(\.identifier) == ["sms-more-11", "sms-17", "sms-18", "sms-19"])
        let after = run.post(recovered)
        #expect(after.refresh.counts.unreadTexts == 9 && after.posted == recovered.map(\.identifier))
        #expect((UInt64(11)...19).allSatisfy { !run.store.receivedRead($0) })
        // Read in the thread: all of them.
        #expect(run.post([], visible: [aliceID]).refresh.counts.unreadTexts == 0)
    }

    /// Review round 2 (c): after a relaunch the sync pages up from the window's oldest row, and a tapped notice's row is
    /// fetched alone. Its thread opened then reads the texts it holds only: a text not held keeps its notice and stays
    /// unread when the sync brings it, and the conversation's mark rises once the texts are known, never over it.
    @Test func openingAThreadBeforeTheTextsAreKnownReadsOnlyTheTextsItHolds() {
        let memory = MemoryReadMarksStore()
        let s = ConversationStore(readMarks: memory)
        s.observe(page([sms(600)]), authenticated: true) // the tapped notice's row
        _ = s.refreshReadState(visible: [aliceID], missedListOpened: false) // the notice's sheet shows the thread
        s.readState.replied(to: sms(600)) // and its Reply went out
        #expect(s.receivedRead(600) && memory.saves == 0, "read in memory; no mark yet")
        let token = String(repeating: "ab", count: 16)
        let delivered = [DeliveredNotice(identifier: "sms-300", thread: "sms-c-" + token), // the earlier process's
                         DeliveredNotice(identifier: "sms-600", thread: "sms-c-" + token)]
        #expect(ReadNotices.conversation(delivered, held: s.receivedIDs(conversation: aliceID)) == ["sms-600"])
        // The sync brings text 300 (unread on the Android phone) while the thread is closed: unread.
        _ = s.refreshReadState(visible: [], missedListOpened: false)
        s.observe(page([sms(300), sms(450, box: .sent, read: true)]), authenticated: true)
        #expect(s.refreshReadState(visible: [], missedListOpened: false).counts.unreadTexts == 1 && !s.receivedRead(300))
        // The texts known: the mark does not rise over 300, never shown; 600 stays read.
        s.readState.textsSettled()
        let settled = s.refreshReadState(visible: [], missedListOpened: false)
        #expect(settled.counts.unreadTexts == 1 && !s.receivedRead(300) && s.receivedRead(600))
        #expect(memory.marks == nil)
        // Opened again: read up to the newest held.
        _ = s.refreshReadState(visible: [aliceID], missedListOpened: false)
        #expect(s.receivedRead(300) && memory.marks?.threads[aliceThread] == 600)

        // The texts below the one shown all read (on the Android phone, sent, or shown here): the mark rises over them
        // once the texts are known, and over the texts shown above them. A reply before that reads its text only.
        let t = ConversationStore(readMarks: MemoryReadMarksStore())
        t.observe(page([sms(600)]), authenticated: true)
        _ = t.refreshReadState(visible: [aliceID], missedListOpened: false)
        _ = t.refreshReadState(visible: [], missedListOpened: false)
        t.observe(page([sms(300, read: true), sms(450, box: .sent, read: true), sms(700)]), authenticated: true)
        t.readState.replied(to: sms(700))
        #expect(t.receivedRead(700))
        t.observe(page([sms(800)]), authenticated: true)
        t.readState.textsSettled()
        let folded = t.refreshReadState(visible: [], missedListOpened: false)
        #expect(folded.counts.unreadTexts == 1 && !t.receivedRead(800))
        #expect(t.readState.isReadHere(sms(500)), "the mark rose through 700")
        #expect(!t.readState.isReadHere(sms(750)), "never over 800's place")
    }

    /// The re-review (g): the fold stops below a text never shown; once that text is read (here on the Android phone),
    /// a later refresh folds again, so the text shown above it stays read across a relaunch.
    @Test func aTextShownBeforeTheTextsAreKnownStaysReadOnceTheTextsBelowItAreRead() {
        let memory = MemoryReadMarksStore()
        let s = ConversationStore(readMarks: memory)
        s.observe(page([sms(600)]), authenticated: true) // the tapped notice's row
        _ = s.refreshReadState(visible: [aliceID], missedListOpened: false)
        _ = s.refreshReadState(visible: [], missedListOpened: false)
        s.observe(page([sms(300)]), authenticated: true) // the sync brings 300, never shown
        s.readState.textsSettled()
        _ = s.refreshReadState(visible: [], missedListOpened: false)
        #expect(memory.marks == nil && s.receivedRead(600) && !s.receivedRead(300), "stopped below 300")
        // A relaunch now: 600 is read in memory only (a known edge while 300 is unread).
        let early = ConversationStore(readMarks: MemoryReadMarksStore())
        early.observe(page([sms(300), sms(600)]), authenticated: true)
        early.readState.textsSettled()
        #expect(early.refreshReadState(visible: [], missedListOpened: false).counts.unreadTexts == 2)
        // 300 read on the Android phone (a changed row): the next refresh folds again, over 600.
        s.observe(page([sms(300, read: true)]), authenticated: true)
        let r = s.refreshReadState(visible: [], missedListOpened: false)
        #expect(r.counts.unreadTexts == 0 && memory.marks?.threads[aliceThread] == 600)
        // A later relaunch, its sync ended: the same rows, nothing unread.
        let next = ConversationStore(readMarks: memory)
        next.observe(page([sms(300, read: true), sms(600)]), authenticated: true)
        next.readState.textsSettled()
        #expect(next.refreshReadState(visible: [], missedListOpened: false).counts.unreadTexts == 0 && next.receivedRead(600))
        // Folded: a later text is unread as usual.
        s.observe(page([sms(700)]), authenticated: true)
        #expect(s.refreshReadState(visible: [], missedListOpened: false).counts.unreadTexts == 1 && !s.receivedRead(700))
    }

    /// The re-review (e): a new SMS that reuses the id of a deleted row (the Android SMS table can reuse the id of a
    /// deleted newest row, WS-I §3) while this iPhone is connected: its thread was read through that id and a page took
    /// the sync mark past it. The store notifies it as new, so it is new here too: posted and unread.
    @Test func aNewTextThatReusesADeletedRowsIdIsPostedAndUnread() {
        let run = Session()
        run.paired(1...10) // the sync mark at 10
        _ = run.post([], visible: [aliceID]) // read through 10
        _ = run.post([], visible: [])
        var gone = SCv1_SmsEvent()
        gone.kind = .removed
        gone.removedID = 10
        gone.eventSeq = 50
        var e = SCv1_Envelope()
        e.smsEvent = gone
        run.deliver(e) // the newest row deleted on the Android phone
        run.clock.now = floorMs + 60_000
        let n = run.received(dated(10, at: run.clock.now)) // a new SMS with id 10, another timestamp, live
        let after = run.post(n)
        #expect(after.posted == ["sms-10"] && after.refresh.counts.unreadTexts == 1 && !run.store.receivedRead(10))
        // Its thread read again: read.
        #expect(run.post([], visible: [aliceID]).refresh.counts.unreadTexts == 0 && run.store.receivedRead(10))
    }

    /// Owner decision D38 item 3 (NF-3 design 6, revisited): with no call log served, the call log's list shows no
    /// missed call and sees none, whichever Recents shows it (the development one, or the shell's while it is hidden
    /// behind the other mode); the shell's list of their own shows every one not seen and sees it while on display,
    /// also one that comes in meanwhile (seen in the refresh before its notice is posted: no notice, as a text in an
    /// open thread; review round 2 (d)).
    @Test func withNoCallLogOnlyTheListOfTheirOwnSeesTheMissedCalls() {
        let s = ConversationStore()
        s.readState.textsSettled()
        let notices = s.observe(missed(7), authenticated: true)
        #expect(notices.map(\.identifier) == ["missed-070707070707"])
        #expect(s.needsPosting(notices[0]), "not seen yet")
        // The call log's list on display: no sync lists the call, so it shows nothing and sees nothing.
        let callLog = s.refreshReadState(visible: [], missedLists: [.callLog])
        #expect(callLog.callsSeen.isEmpty && callLog.counts.unseenMissedCalls == 1 && s.needsPosting(notices[0]))
        #expect(s.refreshReadState(visible: [], missedListOpened: true).callsSeen.isEmpty)
        // The list of their own on display: it shows the call, so it is seen (before its notice was posted).
        let own = s.refreshReadState(visible: [], missedLists: [.missedCalls])
        #expect(own.callsSeen == [callRef(7)] && own.counts.unseenMissedCalls == 0)
        #expect(!s.needsPosting(notices[0]), "seen before it was posted")
        // A call while it stays shown: on it at once, seen, no notice.
        let next = s.observe(missed(8), authenticated: true)
        #expect(s.needsPosting(next[0]), "not seen until the refresh")
        let shown = s.refreshReadState(visible: [], missedLists: [.missedCalls])
        #expect(shown.callsSeen == [callRef(8)] && shown.counts.unseenMissedCalls == 0)
        #expect(!next.contains { s.needsPosting($0) })
        // Covered, gone, or the app not in front (`ShownScreens.visibleMissedLists` empty): counted, posted.
        let later = s.observe(missed(9), authenticated: true)
        let hidden = s.refreshReadState(visible: [], missedLists: [])
        #expect(hidden.callsSeen.isEmpty && hidden.counts.unseenMissedCalls == 1 && s.needsPosting(later[0]))
        // Both lists at once (two views while the root switches): the list of their own sees it.
        #expect(s.refreshReadState(visible: [], missedLists: [.callLog, .missedCalls]).callsSeen == [callRef(9)])
        // A missed call without a reference cannot be seen: always posted.
        #expect(s.needsPosting(.missedCall(ref: Data(), number: "")))
    }

    /// The list of their own shows the unseen calls an earlier process noted (the store holds its own calls only, in
    /// memory) as one line, and sees them with the rest: no badge is left that no list shows.
    @Test func theListOfTheirOwnSeesTheCallsOfAnEarlierProcessToo() {
        let marks = MemoryReadMarksStore(ReadMarks(unseenCalls: [callRef(5), callRef(6)]))
        let s = ConversationStore(readMarks: marks)
        s.readState.textsSettled()
        #expect(s.missedCalls.isEmpty && s.unseenMissedCallsNotHeld == 2)
        _ = s.observe(missed(7), authenticated: true)
        #expect(s.missedCalls.count == 1 && s.unseenMissedCallsNotHeld == 2, "the held one is a row, not the line")
        #expect(s.readState.unseenCallRefs == [callRef(5), callRef(6), callRef(7)])
        let r = s.refreshReadState(visible: [], missedLists: [.missedCalls])
        #expect(r.callsSeen == [callRef(5), callRef(6), callRef(7)] && r.counts.unseenMissedCalls == 0)
        #expect(s.unseenMissedCallsNotHeld == 0 && s.missedCalls.count == 1, "seen, the row stays")
        #expect(marks.marks == nil && marks.clears == 1, "written: nothing left to keep")
    }

    /// The summary of recovered texts tells nothing once no text is unread (all read as they came in).
    @Test func theSummaryIsNotPostedOnceNoTextIsUnread() {
        let s = filledStore()
        let summary = PhoneNotice.messageSummary(count: 4, anchorID: 10)
        #expect(s.needsPosting(summary), "not countable yet: posted")
        s.readState.textsSettled()
        _ = s.refreshReadState(visible: [aliceID], missedListOpened: false)
        #expect(s.needsPosting(summary), "Bob's text is unread")
        _ = s.refreshReadState(visible: [bobID], missedListOpened: false)
        #expect(!s.needsPosting(summary))
        #expect(!s.needsPosting(.message(id: 10, address: alice, body: "Invented text")))
        #expect(s.needsPosting(.message(id: 99, address: alice, body: "Not held")), "not held: posted")
    }

    @Test func anOrderOnlyChangeIsWrittenWhenTheMarksAreMerged() {
        var stored = ReadMarks()
        stored.read(thread: 1, through: 10)
        stored.read(thread: 2, through: 20)
        let memory = MemoryReadMarksStore(stored)
        memory.unreadable = true // before the first unlock
        let state = ReadState(store: memory)
        state.textsSettled()
        state.read(conversation: aliceID, in: [sms(5, thread: 1)]) // read last now, its mark unchanged
        memory.unreadable = false
        state.prepare()
        #expect(memory.saves == 1 && memory.marks?.order == [2, 1], "the order decides which goes at the bound")
    }

    @Test func openingTheMissedListSeesTheMissedCallsItShows() {
        let s = filledStore()
        s.readState.textsSettled()
        _ = s.refreshReadState(visible: [], missedListOpened: false)
        // The call log's sync has not read their rows yet (after a relaunch its list is empty): they wait.
        var r = s.refreshReadState(visible: [], missedListOpened: true)
        #expect(r.callsSeen.isEmpty && r.counts.unseenMissedCalls == 2 && r.badge == nil)
        // The gateway's dataset_changed of the call log (after the rows are written), then its sync reads them.
        s.readState.callLogChanged()
        s.readState.callLogRequested()
        #expect(s.refreshReadState(visible: [], missedListOpened: true).callsSeen.isEmpty, "not until its last page")
        s.readState.callLogSynced()
        r = s.refreshReadState(visible: [], missedListOpened: true)
        #expect(r.callsSeen == [callRef(1), callRef(2)])
        #expect(r.counts == BadgeCounts(unreadTexts: 3, unseenMissedCalls: 0) && r.badge == 3)
        #expect(s.refreshReadState(visible: [], missedListOpened: true).callsSeen.isEmpty)
        // Seen only while the list is open; the texts are untouched by it.
        s.observe(missed(3), authenticated: true)
        s.readState.callLogChanged()
        s.readState.callLogRequested()
        s.readState.callLogSynced()
        #expect(s.refreshReadState(visible: [], missedListOpened: false).counts.unseenMissedCalls == 1)
        #expect(unread(s, aliceID) == 2)
        #expect(s.refreshReadState(visible: [], missedListOpened: true).callsSeen == [callRef(3)])
    }

    @Test func aMissedCallWhoseRowMayNotBeWrittenWaitsForTheNextSync() {
        let r = ReadState()
        r.textsSettled()
        r.noteMissedCall(callRef(1)) // a call of this process, before the call log said it changed
        r.callLogRequested() // a sync under way for something else: its row may not be written yet
        r.callLogSynced()
        #expect(r.refresh([], visible: [], missedListOpened: true).callsSeen.isEmpty)
        r.callLogChanged() // the row is written now
        r.noteMissedCall(callRef(2)) // noted after that change: may not be written
        r.callLogRequested()
        r.noteMissedCall(callRef(3)) // noted after the request went out
        r.callLogChanged()
        r.callLogSynced()
        #expect(r.refresh([], visible: [], missedListOpened: true).callsSeen == [callRef(1)])
        // A later page request of a sync under way reads what was written before it; its last page lists them.
        r.callLogRequested()
        #expect(r.refresh([], visible: [], missedListOpened: true).callsSeen.isEmpty)
        r.callLogSynced()
        #expect(r.refresh([], visible: [], missedListOpened: true).callsSeen == [callRef(2), callRef(3)])
        // A sync that ended without its last page (a refusal, a lost session) lists them when it ends later.
        r.noteMissedCall(callRef(4))
        r.callLogChanged()
        r.callLogRequested()
        r.noteMissedCall(callRef(5))
        r.callLogChanged()
        r.callLogSynced()
        #expect(r.refresh([], visible: [], missedListOpened: true).callsSeen == [callRef(4)])
        // No call log served (D38 item 3): the shell's list of their own shows every one, so it sees this one too.
        let all = r.refresh([], visible: [], missedLists: [.missedCalls])
        #expect(all.callsSeen == [callRef(5)] && all.counts.unseenMissedCalls == 0)
        // Its dataset_changed lost with the session that ended: the next session counts it written.
        r.noteMissedCall(callRef(7))
        r.callLogRequested()
        r.callLogSynced()
        #expect(r.refresh([], visible: [], missedListOpened: true).callsSeen.isEmpty)
        r.sessionStarted()
        r.callLogRequested()
        r.callLogSynced()
        #expect(r.refresh([], visible: [], missedListOpened: true).callsSeen == [callRef(7)])
        // After a relaunch the stored calls are written long ago: the first sync lists them.
        let next = ReadState(store: MemoryReadMarksStore(ReadMarks(unseenCalls: [callRef(6)])))
        next.callLogRequested()
        next.callLogSynced()
        #expect(next.refresh([], visible: [], missedListOpened: true).callsSeen == [callRef(6)])
    }

    // MARK: The Android phone's read flag

    @Test func aTextReadOnTheAndroidPhoneClearsTheSameWay() {
        let s = filledStore()
        s.readState.textsSettled()
        #expect(s.refreshReadState(visible: [], missedListOpened: false).counts.unreadTexts == 3)
        // The read flag in a sync page.
        s.observe(page([sms(11, read: true)]), authenticated: true)
        var r = s.refreshReadState(visible: [], missedListOpened: false)
        #expect(r.read == [11] && r.counts.unreadTexts == 2 && r.badge == 4)
        #expect(unread(s, aliceID) == 1 && s.receivedRead(11))
        // And in a CHANGED event.
        s.observe(event(.changed, sms(12, from: bob, thread: bobThread, read: true), seq: 1), authenticated: true)
        r = s.refreshReadState(visible: [], missedListOpened: false)
        #expect(r.read == [12] && r.counts.unreadTexts == 1 && r.badge == 3)
        // Reported once.
        #expect(s.refreshReadState(visible: [], missedListOpened: false).read.isEmpty)
        // What the sweep of notices asks: received texts held only, read on the Android phone or here; never a sent
        // text (read on the Android phone too), nor one not held.
        #expect(s.receivedRead(13) && s.receivedRead(12) && !s.receivedRead(10))
        #expect(!s.receivedRead(14) && !s.receivedRead(99))
    }

    @Test func aSyncThatCannotResumeKeepsTheMarks() throws {
        let d = directory()
        defer { try? FileManager.default.removeItem(at: d) }
        let file = ReadMarksFile(directory: d)
        let s = filledStore(file)
        s.readState.textsSettled()
        _ = s.refreshReadState(visible: [aliceID], missedListOpened: false)
        var report = SCv1_ErrorReport()
        report.code = .cursorInvalid
        var e = SCv1_Envelope()
        e.error = report
        // The gateway sends it only for a cursor it cannot read (another epoch, or damaged); its SMS ids stay the
        // Android phone's, so what was read here stays read, and the missed calls stay unseen.
        s.observe(e, authenticated: true, answers: .sms)
        s.observe(e, authenticated: true, answers: .callLog)
        #expect(unread(s, aliceID) == 0 && unread(s, bobID) == 1)
        #expect(file.load() == .marks(ReadMarks(threads: [aliceThread: 11], unseenCalls: [callRef(1), callRef(2)])))
        s.observe(page([sms(10), sms(11)]), authenticated: true) // the sync from the start brings them again
        #expect(unread(s, aliceID) == 0 && s.badgeCounts == BadgeCounts(unreadTexts: 1, unseenMissedCalls: 2))
    }

    // MARK: A Reply

    @Test func aReplyReadsItsConversationUpToTheTextRepliedTo() {
        let s = filledStore()
        s.readState.textsSettled()
        _ = s.refreshReadState(visible: [], missedListOpened: false)
        s.observe(event(.received, sms(20), seq: 1), authenticated: true)
        s.readState.replied(to: sms(11)) // the reply to text 11 went out
        let r = s.refreshReadState(visible: [], missedListOpened: false)
        #expect(r.read == [10, 11] && unread(s, aliceID) == 1 && !s.receivedRead(20), "a later text stays unread")
        #expect(r.counts.unreadTexts == 2 && r.badge == 4)
        // A sent text, or a text without an Android conversation id (read as a row in this process).
        s.readState.replied(to: sms(14, from: bob, thread: bobThread, box: .sent, read: true))
        #expect(unread(s, bobID) == 1)
        s.observe(event(.received, sms(21, from: bob, thread: 0), seq: 2), authenticated: true)
        s.readState.replied(to: sms(21, from: bob, thread: 0))
        #expect(s.receivedRead(21) && !s.receivedRead(12))
        // A text that came in late below a mark (its event came after the mark was raised over it): replying reads it.
        s.observe(event(.received, sms(8), seq: 3), authenticated: true)
        #expect(!s.receivedRead(8))
        s.readState.replied(to: sms(8))
        #expect(s.receivedRead(8))
    }

    // MARK: When the badge is set

    @Test func theBadgeWaitsUntilTheTextsCanBeCountedAndIsSetOnlyWhenItChanges() {
        let s = filledStore()
        #expect(s.refreshReadState(visible: [], missedListOpened: false).badge == nil, "not countable yet: left as it is")
        s.readState.textsSettled()
        #expect(s.refreshReadState(visible: [], missedListOpened: false).badge == 5)
        #expect(s.refreshReadState(visible: [], missedListOpened: false).badge == nil, "unchanged: not set again")
        s.observe(event(.received, sms(19), seq: 1), authenticated: true)
        #expect(s.refreshReadState(visible: [], missedListOpened: false).badge == 6)
    }

    @Test func theTextsCanBeCountedOnceTheSessionsSmsSyncHasEnded() {
        func countable(_ connected: Bool = true, _ status: Bool = true, served: Bool = true, pending: Bool = false) -> Bool {
            ReadState.textsCountable(connected: connected, statusKnown: status, smsSyncServed: served,
                                     smsSyncPending: pending)
        }
        #expect(countable())
        #expect(!countable(pending: true), "pages left")
        #expect(countable(served: false, pending: true), "not served: nothing more to come")
        #expect(!countable(false) && !countable(true, false))
    }

    @Test func neverAtThePageCapNorAfterARefusalOnlyAfterTheLastPage() throws {
        let client = CommandClient(nowMs: { 1_000 }, random: { n in Data((0..<n).map { _ in UInt8.random(in: 0...255) }) })
        var sent: [SCv1_Envelope] = []
        func deliver(_ fill: (inout SCv1_Envelope) -> Void) {
            var e = SCv1_Envelope()
            fill(&e)
            _ = client.receive(e)
        }
        func answerLast(more: Bool) {
            deliver { e in
                e.correlationID = sent.last!.messageID
                var p = SCv1_SmsPage()
                p.messages = [sms(UInt64(sent.count))]
                p.nextCursor = Data([UInt8(sent.count)])
                p.hasMore_p = more
                e.smsPage = p
            }
        }
        #expect(!ReadState.textsCountable(client), "no session")
        client.sessionReady(minor: 1, authenticated: true) { fill in
            var e = SCv1_Envelope()
            e.messageID = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
            fill(&e)
            sent.append(e)
            return true
        }
        #expect(!ReadState.textsCountable(client), "no status yet")
        deliver { e in
            var st = SCv1_DeviceStatus()
            st.revision = 1
            st.features = [.smsSync, .smsEvents, .callLogSync]
            e.deviceStatus = st
        }
        #expect(!ReadState.textsCountable(client), "the session's SMS sync has not run")
        // A refusal: the sync is asked again; never counted from.
        #expect(client.requestSync(.sms))
        deliver { e in
            e.correlationID = sent.last!.messageID
            var r = SCv1_ErrorReport()
            r.code = .permissionRevoked
            e.error = r
        }
        #expect(!ReadState.textsCountable(client))
        // Pages with more to come, as many as the session's cap (`SyncPacer`) allows and more: the newest rows are
        // not held yet, so never counted from.
        for _ in 0..<(SyncPacer().maxPagesPerSession + 2) {
            #expect(client.requestSync(.sms))
            answerLast(more: true)
        }
        #expect(!ReadState.textsCountable(client))
        // The last page: the session's view is complete.
        #expect(client.requestSync(.sms))
        answerLast(more: false)
        #expect(ReadState.textsCountable(client))
        // Not served at all: nothing more to come.
        let other = CommandClient(nowMs: { 1_000 }, random: { n in Data(repeating: 1, count: n) })
        other.sessionReady(minor: 1, authenticated: true) { _ in true }
        var st = SCv1_DeviceStatus()
        st.revision = 1
        st.features = [.smsEvents]
        var e = SCv1_Envelope()
        e.deviceStatus = st
        _ = other.receive(e)
        #expect(ReadState.textsCountable(other))
    }

    @Test func aBadgeNotShownIsSetAgain() {
        let r = ReadState()
        r.noteMissedCall(callRef(1))
        r.textsSettled()
        #expect(r.refresh([], visible: [], missedListOpened: false).badge == 1)
        #expect(r.refresh([], visible: [], missedListOpened: false).badge == nil)
        r.badgeNotShown() // setBadgeCount failed, or badges were just allowed
        #expect(r.refresh([], visible: [], missedListOpened: false).badge == 1)
        #expect(r.refresh([], visible: [], missedListOpened: false).badge == nil)
    }

    // MARK: Unpair

    @Test func unpairClearsTheMarksAndTheBadgeIsZero() throws {
        let d = directory()
        defer { try? FileManager.default.removeItem(at: d) }
        let file = ReadMarksFile(directory: d)
        let s = filledStore(file)
        s.readState.textsSettled()
        _ = s.refreshReadState(visible: [aliceID], missedListOpened: false)
        #expect(FileManager.default.fileExists(atPath: file.url!.path))
        s.clear() // `PhoneCenter.clear()`: Unpair, or a new pairing committed
        #expect(!FileManager.default.fileExists(atPath: file.url!.path), "the marks go with the pairing")
        #expect(file.load() == .none)
        #expect(s.badgeCounts == .zero)
        #expect(!s.readState.textsKnown)
        // The new pairing's texts: a text read under the old pairing's mark is unread now; no badge until countable.
        s.observe(page([sms(10)]), authenticated: true)
        #expect(s.refreshReadState(visible: [], missedListOpened: false).badge == nil)
        s.readState.textsSettled()
        #expect(s.refreshReadState(visible: [], missedListOpened: false).badge == 1)
        // The app sets 0 at once (`clear` says so); with nothing unread afterwards it is not set again.
        let other = ReadState()
        other.noteMissedCall(callRef(5))
        other.textsSettled()
        #expect(other.refresh([], visible: [], missedListOpened: false).badge == 1)
        #expect(other.clear() == 0)
        other.textsSettled()
        #expect(other.refresh([], visible: [], missedListOpened: false) ==
            ReadState.Refresh(counts: .zero, read: [], callsSeen: [], badge: nil))
    }

    // MARK: Across a relaunch

    @Test func theMarksSurviveARelaunch() throws {
        let d = directory()
        defer { try? FileManager.default.removeItem(at: d) }
        let first = filledStore(ReadMarksFile(directory: d))
        first.readState.textsSettled()
        _ = first.refreshReadState(visible: [aliceID], missedListOpened: false)
        first.observe(missed(3), authenticated: true)
        // A new process: the store is empty until the sync brings the texts back (unread on the Android phone still).
        let next = ConversationStore(readMarks: ReadMarksFile(directory: d))
        #expect(next.badgeCounts == BadgeCounts(unreadTexts: 0, unseenMissedCalls: 3))
        next.observe(page([sms(10), sms(11), sms(12, from: bob, thread: bobThread)]), authenticated: true)
        #expect(next.badgeCounts == BadgeCounts(unreadTexts: 1, unseenMissedCalls: 3))
        #expect(unread(next, aliceID) == 0)
        // What is stored: gateway ids only (conversation id, row id, call reference), no number and no text.
        let stored = try String(decoding: Data(contentsOf: ReadMarksFile(directory: d).url!), as: UTF8.self)
        #expect(!stored.contains("5550100") && !stored.contains("Invented"))
        #expect(ReadMarksFile(directory: d).load() == .marks(ReadMarks(threads: [aliceThread: 11],
                                                                       unseenCalls: [callRef(1), callRef(2), callRef(3)])))
    }

    @Test func theFileRoundTripsWithinItsBounds() throws {
        let d = directory()
        defer { try? FileManager.default.removeItem(at: d) }
        let file = ReadMarksFile(directory: d)
        #expect(file.load() == .none)
        var m = ReadMarks()
        for t in 1...UInt64(ReadMarks.maxThreads + 2) { m.read(thread: t, through: 100 + t) }
        #expect(m.threads.count == ReadMarks.maxThreads && m.threads[1] == nil && m.threads[2] == nil, "read longest ago")
        m.read(thread: 5, through: 3)
        #expect(m.threads[5] == 105, "never lowered")
        let noThread = m.read(thread: 0, through: 3)
        #expect(!noThread && m.threads[0] == nil, "no conversation id: no mark")
        for b in 0..<UInt8(ReadMarks.maxUnseenCalls + 1) { m.addUnseenCall(Data([b, 0xEE])) }
        #expect(m.unseenCalls.count == ReadMarks.maxUnseenCalls && m.unseenCalls.first == Data([1, 0xEE]))
        file.save(m)
        #expect(file.load() == .marks(m))
        guard case .marks(let loaded) = file.load() else { Issue.record("not loaded"); return }
        #expect(loaded.order == m.order, "the file keeps the order")
        file.save(ReadMarks())
        #expect(!FileManager.default.fileExists(atPath: file.url!.path), "nothing to keep: no file")
        // A damaged file or another version is no marks (the next write replaces it).
        try Data("not json".utf8).write(to: file.url!)
        #expect(file.load() == .none)
        try Data(#"{"v":2,"threads":[],"calls":[]}"#.utf8).write(to: file.url!)
        #expect(file.load() == .none)
        try Data(#"{"v":1,"threads":[{"t":4,"to":9}],"calls":["zz"]}"#.utf8).write(to: file.url!)
        #expect(file.load() == .none)
        // Beyond its bounds: not this app's file as it writes it.
        let threads = (1...UInt64(ReadMarks.maxThreads + 1)).map { #"{"t":\#($0),"to":5}"# }.joined(separator: ",")
        try Data((#"{"v":1,"threads":["# + threads + #"],"calls":[]}"#).utf8).write(to: file.url!)
        #expect(file.load() == .none)
        let within = (1...UInt64(ReadMarks.maxThreads)).map { #"{"t":\#($0),"to":5}"# }.joined(separator: ",")
        try Data((#"{"v":1,"threads":["# + within + #"],"calls":[]}"#).utf8).write(to: file.url!)
        guard case .marks(let full) = file.load() else { Issue.record("at the bound: loaded"); return }
        #expect(full.threads.count == ReadMarks.maxThreads)
        let calls = Array(repeating: #""aa""#, count: ReadMarks.maxUnseenCalls + 1).joined(separator: ",")
        try Data((#"{"v":1,"threads":[],"calls":["# + calls + "]}").utf8).write(to: file.url!)
        #expect(file.load() == .none)
        #expect(ReadMarksFile(directory: nil).load() == .none)
    }

    @Test func aFileThatCannotBeReadIsNeverReplaced() throws {
        let d = directory()
        defer { try? FileManager.default.removeItem(at: d) }
        let file = ReadMarksFile(directory: d)
        // A directory in its place stands for a file that cannot be read now (before the first unlock).
        try FileManager.default.createDirectory(at: file.url!, withIntermediateDirectories: true)
        #expect(file.load() == .unreadable)
        let s = filledStore(file)
        s.readState.textsSettled()
        let r = s.refreshReadState(visible: [aliceID], missedListOpened: false)
        #expect(r.badge == nil, "no badge while the marks are not known")
        #expect(!s.readState.marksKnown)
        var isDir: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: file.url!.path, isDirectory: &isDir) && isDir.boolValue)
        // Readable again (the first unlock): the stored marks and the ones made meanwhile are merged and written.
        try FileManager.default.removeItem(at: file.url!)
        file.save(ReadMarks(threads: [bobThread: 12], unseenCalls: [callRef(9)]))
        #expect(s.readState.marksKnown)
        #expect(file.load() == .marks(ReadMarks(threads: [bobThread: 12, aliceThread: 11],
                                                unseenCalls: [callRef(9), callRef(1), callRef(2)])))
        #expect(s.refreshReadState(visible: [], missedListOpened: false).badge == 3)

        // The same with the memory store: nothing is written while it cannot be read.
        let memory = MemoryReadMarksStore(ReadMarks(threads: [bobThread: 12]))
        memory.unreadable = true
        let state = ReadState(store: memory)
        state.textsSettled()
        state.noteMissedCall(callRef(4))
        state.read(conversation: aliceID, in: [sms(10)])
        #expect(memory.saves == 0 && memory.clears == 0)
        memory.unreadable = false
        state.prepare()
        #expect(memory.marks == ReadMarks(threads: [bobThread: 12, aliceThread: 10], unseenCalls: [callRef(4)]))
    }

    @Test func atTheBoundTheConversationReadLongestAgoGoesNeverTheOneJustRead() throws {
        var m = ReadMarks()
        // Conversation 1 was read first, at a high mark; then the bound fills with others at lower marks.
        m.read(thread: 1, through: 5_000)
        for t in 2...UInt64(ReadMarks.maxThreads) { m.read(thread: t, through: t) }
        #expect(m.threads.count == ReadMarks.maxThreads)
        // Conversation 1 read again (nothing new: its mark stays): read last now.
        #expect(m.read(thread: 1, through: 5_000) && m.order.last == 1)
        let again = m.read(thread: 1, through: 5_000)
        #expect(!again, "already the one read last: nothing to write")
        // A new conversation at the lowest mark of all is kept; the one read longest ago (2) goes, never 1.
        m.read(thread: 9_999, through: 1)
        #expect(m.threads[9_999] == 1 && m.threads[2] == nil && m.threads[1] == 5_000 && m.threads[3] == 3)
        #expect(m.threads.count == ReadMarks.maxThreads && m.order.count == ReadMarks.maxThreads)
        // The order survives a relaunch: the next one to go is still the one read longest ago.
        let d = directory()
        defer { try? FileManager.default.removeItem(at: d) }
        let file = ReadMarksFile(directory: d)
        file.save(m)
        guard case .marks(var loaded) = file.load() else { Issue.record("not loaded"); return }
        #expect(loaded.order == m.order)
        loaded.read(thread: 10_000, through: 1)
        #expect(loaded.threads[10_000] == 1 && loaded.threads[3] == nil && loaded.threads[9_999] == 1)
        // Through the read state: the conversation on screen is never the one that goes, also at the lowest mark.
        let memory = MemoryReadMarksStore(m)
        let state = ReadState(store: memory)
        state.textsSettled()
        state.read(conversation: aliceID, in: [sms(1, thread: 20_000)])
        #expect(state.isReadHere(sms(1, thread: 20_000)) && !state.isReadHere(sms(2, thread: 20_000)))
        #expect(memory.marks?.threads[20_000] == 1 && memory.marks?.threads[3] == nil)
    }

    private func directory() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("sc-read-marks-\(UUID().uuidString)",
                                                                             isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
}

@Suite struct ReadNoticesTests {
    private let token = String(repeating: "ab", count: 16)
    private let other = String(repeating: "cd", count: 16)

    private func notice(_ id: String, _ thread: String) -> DeliveredNotice { DeliveredNotice(identifier: id, thread: thread) }

    @Test func openingAThreadRemovesItsTextNoticesOnly() {
        let delivered = [
            notice("sms-41", "sms-c-" + token), // its thread, text not held (iOS ended the app since)
            notice("sms-42", "messages"), // held, posted without a key in the shared thread
            notice("sms-43", "sms-c-" + other), // another conversation
            notice("sms-44", "messages"), // shared thread, not held: unknown conversation
            notice("sms-reply-41-0a0b0c0d", "sms-c-" + token), // a draft: NF-2 keeps it
            notice("sms-more-30", "messages"), // the summary
            notice("missed-0101", "missed-calls"),
            notice("call-incoming-0202", "calls"),
        ]
        #expect(ReadNotices.conversation(delivered, held: [42, 45]) == ["sms-42"])
        #expect(ReadNotices.conversation(delivered, held: [41, 42, 43, 30]) == ["sms-41", "sms-42", "sms-43"],
                "held: its notice goes in whatever thread; never the summary, a draft or a call")
        #expect(ReadNotices.conversation(delivered, held: []) == [])
        #expect(ReadNotices.texts([7, 12]) == ["sms-7", "sms-12"])
    }

    @Test func aNoticeOfATextNotHeldStaysAlsoWhenOpeningTheThreadRaisesTheMarkOverIt() {
        // The earlier process posted 41 and 50; this one holds 45 (sent) and 60 so far.
        let delivered = [notice("sms-41", "sms-c-" + token), notice("sms-50", "sms-c-" + token),
                         notice("sms-60", "sms-c-" + token)]
        let s = ConversationStore()
        s.readState.textsSettled()
        s.observe(page([sms(45, box: .sent, read: true), sms(60)]), authenticated: true)
        _ = s.refreshReadState(visible: [aliceID], missedListOpened: false)
        #expect(s.readState.isReadHere(sms(50)), "the open raised the mark over 50")
        #expect(ReadNotices.conversation(delivered, held: s.receivedIDs(conversation: aliceID)) == ["sms-60"],
                "not held: whether it is read is not known here (another Android conversation, or not synced yet)")
        // Once held and read, the sweep takes it.
        s.observe(page([sms(50, thread: 8)]), authenticated: true)
        #expect(ReadNotices.sweep(delivered, isRead: { s.receivedRead($0) }, noneUnread: false) == ["sms-60"])
        _ = s.refreshReadState(visible: [aliceID], missedListOpened: false)
        #expect(ReadNotices.sweep(delivered, isRead: { s.receivedRead($0) }, noneUnread: false) == ["sms-50", "sms-60"])
    }

    @Test func seenMissedCallsRemoveExactlyTheirNotices() {
        #expect(ReadNotices.missedCalls([Data([1, 1, 1, 1, 1, 1, 9]), Data(repeating: 3, count: 16)]) ==
            ["missed-010101010101", "missed-030303030303"])
        #expect(ReadNotices.missedCalls([]) == [])
        // The same identifier as the posted notice's.
        #expect(ReadNotices.missedCalls([callRef(4)]) == [PhoneNotice.missedCall(ref: callRef(4), number: bob).identifier])
    }

    @Test func theSweepRemovesNoticesOfTextsReadAndTheSummaryWhenNoneIsUnread() {
        let delivered = [notice("sms-5", "sms-c-" + token), notice("sms-6", "messages"),
                         notice("sms-reply-5-00000001", "sms-c-" + token), notice("sms-more-5", "messages"),
                         notice("missed-0101", "missed-calls")]
        #expect(ReadNotices.sweep(delivered, isRead: { $0 == 5 }, noneUnread: false) == ["sms-5"])
        #expect(ReadNotices.sweep(delivered, isRead: { _ in true }, noneUnread: true) == ["sms-5", "sms-6", "sms-more-5"])
        #expect(ReadNotices.sweep(delivered, isRead: { _ in false }, noneUnread: false) == [])
    }
}

@Suite struct ShownScreensTests {
    @Test func aThreadCountsOnlyWhileNothingCoversIt() {
        var s = ShownScreens()
        #expect(s.visibleThreads(covering: 0).isEmpty && !s.recentsVisible(covering: 0))
        s.threadAppeared("a", inNoticeSheet: false)
        #expect(s.visibleThreads(covering: 0) == ["a"])
        // A composer, the USSD sheet, the call screen, the scanner, or a Phone-app call's SIM choice over it.
        #expect(s.visibleThreads(covering: 1).isEmpty && s.visibleThreads(covering: 2).isEmpty)
        // A tapped notice's sheet with another conversation (the sheet itself is one presentation).
        s.threadAppeared("b", inNoticeSheet: true)
        #expect(s.visibleThreads(covering: 1) == ["b"] && s.visibleThreads(covering: 0) == ["b"])
        #expect(s.visibleThreads(covering: 2).isEmpty, "the call screen over the sheet")
        s.threadDisappeared("b", inNoticeSheet: true)
        #expect(s.visibleThreads(covering: 0) == ["a"] && s.visibleThreads(covering: 1).isEmpty)
        // A count each: shown twice, gone once, still shown.
        s.threadAppeared("a", inNoticeSheet: false)
        s.threadDisappeared("a", inNoticeSheet: false)
        #expect(s.visibleThreads(covering: 0) == ["a"])
        s.threadDisappeared("a", inNoticeSheet: false)
        s.threadDisappeared("a", inNoticeSheet: false) // one too many: nothing
        #expect(s.visibleThreads(covering: 0).isEmpty)
    }

    @Test func theRecentsListCountsOnlyWhileNothingCoversIt() {
        var s = ShownScreens()
        s.recentsAppeared()
        #expect(s.recentsVisible(covering: 0) && !s.recentsVisible(covering: 1))
        s.threadAppeared("b", inNoticeSheet: true) // a tapped notice's sheet over it
        #expect(!s.recentsVisible(covering: 0) && !s.recentsVisible(covering: 1))
        s.threadDisappeared("b", inNoticeSheet: true)
        s.recentsAppeared()
        s.recentsDisappeared()
        #expect(s.recentsVisible(covering: 0))
        s.recentsDisappeared()
        s.recentsDisappeared()
        #expect(!s.recentsVisible(covering: 0))
        s.recentsAppeared()
        #expect(s.recentsVisible(covering: 0), "never below zero")
    }

    /// Each list of missed calls is counted on its own (D38 item 3), and covered as the Recents list is.
    @Test func eachMissedCallsListCountsOnItsOwn() {
        var s = ShownScreens()
        #expect(s.visibleMissedLists(covering: 0).isEmpty)
        s.appeared(.missedCalls(.missedCalls))
        #expect(s.visibleMissedLists(covering: 0) == [.missedCalls] && !s.recentsVisible(covering: 0))
        #expect(s.visibleMissedLists(covering: 1).isEmpty, "a sheet over it")
        s.threadAppeared("b", inNoticeSheet: true) // a tapped notice's sheet over it
        #expect(s.visibleMissedLists(covering: 0).isEmpty && s.visibleMissedLists(covering: 1).isEmpty)
        s.threadDisappeared("b", inNoticeSheet: true)
        // The development Recents and the shell's call log are one list, one count each.
        s.recentsAppeared()
        s.appeared(.missedCalls(.callLog))
        #expect(s.visibleMissedLists(covering: 0) == [.callLog, .missedCalls] && s.recentsVisible(covering: 0))
        s.disappeared(.missedCalls(.callLog))
        #expect(s.recentsVisible(covering: 0), "the other view still shows it")
        s.recentsDisappeared()
        #expect(s.visibleMissedLists(covering: 0) == [.missedCalls])
        s.disappeared(.missedCalls(.missedCalls))
        s.disappeared(.missedCalls(.missedCalls)) // one too many: nothing
        #expect(s.visibleMissedLists(covering: 0).isEmpty)
        s.appeared(.missedCalls(.missedCalls))
        #expect(s.visibleMissedLists(covering: 0) == [.missedCalls], "never below zero")
    }

    /// A thread reported by screen is the same count as by the development calls: the shell's thread and the
    /// development one of the same conversation are counted together, the notice sheet's apart.
    @Test func aThreadByScreenIsTheSameCount() {
        var s = ShownScreens()
        s.appeared(.thread("a", inNoticeSheet: false)) // the shell's thread
        s.threadAppeared("a", inNoticeSheet: false) // the development one
        s.threadAppeared("a", inNoticeSheet: true) // a tapped notice's sheet
        #expect(s.visibleThreads(covering: 1) == ["a"])
        s.disappeared(.thread("a", inNoticeSheet: true))
        s.threadDisappeared("a", inNoticeSheet: false)
        #expect(s.visibleThreads(covering: 0) == ["a"], "the shell's still shows it")
        s.disappeared(.thread("a", inNoticeSheet: false))
        #expect(s.visibleThreads(covering: 0).isEmpty)
        #expect(s == ShownScreens(), "nothing left over")
    }
}
