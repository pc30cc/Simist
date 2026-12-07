// Host tests of NF-3's pure read state (ReadState.swift): the badge's arithmetic, clearing when a thread or the missed
// list is opened, the Android phone's read flag, a Reply, when the badge is set, Unpair, the marks across a relaunch, a
// file that cannot be read, which notices go, and which screens count as shown. Fictional +1 555 0100 xx numbers,
// invented texts and made-up ids only.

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
        r.noCallLog()
        #expect(r.missedCallsSeen().isEmpty && r.missedCallsSeen().isEmpty)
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
        let s = filledStore()
        s.readState.textsSettled()
        _ = s.refreshReadState(visible: [aliceID], missedListOpened: false) // read through 11
        // Text 9 of the same conversation comes back late (its event was lost): new to this iPhone, so unread.
        s.observe(page([sms(9)]), authenticated: true)
        s.noticed([.message(id: 9, address: alice, body: "Invented text"), .messageSummary(count: 2, anchorID: 3)])
        s.noticed([.message(id: 99, address: alice, body: "Not held")]) // not held: nothing
        #expect(!s.receivedRead(9) && unread(s, aliceID) == 1)
        #expect(s.refreshReadState(visible: [], missedListOpened: false).counts.unreadTexts == 2)
        // Its thread read again.
        let r = s.refreshReadState(visible: [aliceID], missedListOpened: false)
        #expect(r.read == [9] && r.counts.unreadTexts == 1 && s.receivedRead(9))
        // What the sweep of notices asks: read on the Android phone or here; received texts held only.
        #expect(s.receivedRead(13) && s.receivedRead(10) && !s.receivedRead(12) && !s.receivedRead(14) && !s.receivedRead(99))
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
        // No call log served: no list shows them, so the open list sees them all.
        r.noCallLog()
        let all = r.refresh([], visible: [], missedListOpened: true)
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
    }

    @Test func aSyncThatCannotResumeKeepsTheMarks() throws {
        let d = directory()
        defer { try? FileManager.default.removeItem(at: d) }
        let file = ReadMarksFile(directory: d)
        let s = filledStore(file)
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
        // A text that came in late below a mark: replying to it reads it.
        s.observe(page([sms(8)]), authenticated: true)
        s.noticed([.message(id: 8, address: alice, body: "Invented text")])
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
        #expect(ReadNotices.conversation(delivered, token: token, held: [42, 45], through: 45) == ["sms-41", "sms-42"])
        #expect(ReadNotices.conversation(delivered, token: nil, held: [42], through: 45) == ["sms-42"])
        // A token that is not one names no thread (never the shared one).
        #expect(ReadNotices.conversation(delivered, token: "not-a-token", held: [], through: 45) == [])
        #expect(ReadNotices.texts([7, 12]) == ["sms-7", "sms-12"])
    }

    @Test func aNoticeOfATextNotHeldAboveTheMarkStays() {
        let delivered = [
            notice("sms-41", "sms-c-" + token), // not held, below the mark: read by it
            notice("sms-50", "sms-c-" + token), // not held, above the mark: a later text, unread
            notice("sms-60", "sms-c-" + token), // held: read now whatever its id
        ]
        #expect(ReadNotices.conversation(delivered, token: token, held: [60], through: 45) == ["sms-41", "sms-60"])
        #expect(ReadNotices.conversation(delivered, token: token, held: [], through: 0) == [], "no mark: none")
        // Through the store: what its thread is read up to is the lowest mark of its Android conversations.
        let s = ConversationStore()
        s.observe(page([sms(41), sms(45, box: .sent, read: true), sms(30, thread: 8)]), authenticated: true)
        #expect(s.readThrough(conversation: aliceID) == 0)
        _ = s.refreshReadState(visible: [aliceID], missedListOpened: false)
        #expect(s.readThrough(conversation: aliceID) == 30, "the sent row counts in its own conversation")
        s.observe(page([sms(47, thread: 8, box: .sent, read: true)]), authenticated: true)
        _ = s.refreshReadState(visible: [aliceID], missedListOpened: false)
        #expect(s.readThrough(conversation: aliceID) == 45 && s.readThrough(conversation: bobID) == 0)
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
}
