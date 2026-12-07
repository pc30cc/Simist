// Host tests of NF-3's pure read state (ReadState.swift): the badge's arithmetic, clearing when a thread or the missed
// list is opened, the Android phone's read flag, Unpair, the marks across a relaunch, and a file that cannot be read.
// Fictional +1 555 0100 xx numbers, invented texts and made-up ids only.

import Foundation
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
        #expect(r.missedCallsSeen() == 0 && r.missedCallsSeen() == 0)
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
        // The Android phone's own read flag (what the sweep after a launch removes notices for): received texts only.
        #expect(!s.readOnAndroid(9) && s.readOnAndroid(13) && !s.readOnAndroid(14) && !s.readOnAndroid(99))
    }

    @Test func openingTheMissedListSeesEveryMissedCall() {
        let s = filledStore()
        s.readState.textsSettled()
        _ = s.refreshReadState(visible: [], missedListOpened: false)
        let r = s.refreshReadState(visible: [], missedListOpened: true)
        #expect(r.callsSeen == 2 && r.counts == BadgeCounts(unreadTexts: 3, unseenMissedCalls: 0) && r.badge == 3)
        #expect(s.refreshReadState(visible: [], missedListOpened: true).callsSeen == 0)
        s.observe(missed(3), authenticated: true)
        #expect(s.refreshReadState(visible: [], missedListOpened: false).counts.unseenMissedCalls == 1)
        // The texts are untouched by the missed list.
        #expect(unread(s, aliceID) == 2)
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

    @Test func aSyncThatCannotResumeForgetsTheTextsMarksButNotTheMissedCalls() throws {
        let d = directory()
        defer { try? FileManager.default.removeItem(at: d) }
        let file = ReadMarksFile(directory: d)
        let s = filledStore(file)
        _ = s.refreshReadState(visible: [aliceID], missedListOpened: false)
        var report = SCv1_ErrorReport()
        report.code = .cursorInvalid
        var e = SCv1_Envelope()
        e.error = report
        s.observe(e, authenticated: true, answers: .callLog) // another dataset's cursor: nothing changes
        #expect(unread(s, aliceID) == 0)
        s.observe(e, authenticated: true, answers: .sms)
        #expect(unread(s, aliceID) == 2, "its ids may be another history's: never a new text counted read")
        #expect(file.load() == .marks(ReadMarks(unseenCalls: [callRef(1), callRef(2)])))
        // Before the stored marks could be read (the first unlock), the stored texts' marks go when they are read.
        let memory = MemoryReadMarksStore(ReadMarks(threads: [aliceThread: 11], unseenCalls: [callRef(4)]))
        memory.unreadable = true
        let state = ReadState(store: memory)
        state.textsReset()
        memory.unreadable = false
        #expect(state.counts([sms(10)]) == BadgeCounts(unreadTexts: 1, unseenMissedCalls: 1))
        #expect(memory.marks == ReadMarks(unseenCalls: [callRef(4)]))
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
        func countable(_ connected: Bool = true, _ status: Bool = true, served: Bool = true, pending: Bool = false,
                       capped: Bool = false) -> Bool {
            ReadState.textsCountable(connected: connected, statusKnown: status, smsSyncServed: served,
                                     smsSyncPending: pending, smsSyncCapped: capped)
        }
        #expect(countable())
        #expect(!countable(pending: true), "pages left")
        #expect(countable(pending: true, capped: true), "the session's cap: as complete as this session gets")
        #expect(countable(served: false, pending: true), "not served: nothing more to come")
        #expect(!countable(false) && !countable(true, false))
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
            ReadState.Refresh(counts: .zero, read: [], callsSeen: 0, badge: nil))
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
        #expect(m.threads.count == ReadMarks.maxThreads && m.threads[1] == nil && m.threads[2] == nil, "the lowest marks go")
        let lowered = m.read(thread: 5, through: 3)
        #expect(!lowered && m.threads[5] == 105, "never lowered")
        let noThread = m.read(thread: 0, through: 3)
        #expect(!noThread && m.threads[0] == nil, "no conversation id: no mark")
        for b in 0..<UInt8(ReadMarks.maxUnseenCalls + 1) { m.addUnseenCall(Data([b, 0xEE])) }
        #expect(m.unseenCalls.count == ReadMarks.maxUnseenCalls && m.unseenCalls.first == Data([1, 0xEE]))
        file.save(m)
        #expect(file.load() == .marks(m))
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
        #expect(ReadNotices.conversation(delivered, token: token, held: [42, 45]) == ["sms-41", "sms-42"])
        #expect(ReadNotices.conversation(delivered, token: nil, held: [42]) == ["sms-42"])
        // A token that is not one names no thread (never the shared one).
        #expect(ReadNotices.conversation(delivered, token: "not-a-token", held: []) == [])
        #expect(ReadNotices.texts([7, 12]) == ["sms-7", "sms-12"])
    }

    @Test func openingTheMissedListRemovesTheMissedCallNotices() {
        let delivered = [notice("missed-0101", "missed-calls"), notice("missed-0303", "missed-calls"),
                         notice("sms-5", "messages"), notice("call-incoming-0202", "calls")]
        #expect(ReadNotices.missedCalls(delivered) == ["missed-0101", "missed-0303"])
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
