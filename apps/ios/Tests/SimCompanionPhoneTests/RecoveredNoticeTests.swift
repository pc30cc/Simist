// Host tests of the notices for SMS recovered by the cursor sync (MESSAGES.md §5.3, companion behaviour; EV-B04-BG-1
// correction): a message whose `sms_event` was lost at a link drop or while the app was not running is notified once
// when the sync brings it, never for a first full sync. Synthetic data only: numbers in the fictional +1 555-01xx
// range, made-up texts.

import Foundation
import SimCompanionCommands
import SimCompanionPhone
import SimCompanionProtocol
import Testing

private let senderA = "+12025550142"
private let senderB = "+12025550177"

private func sms(_ id: UInt64, from address: String = senderA, box: SCv1_SmsBox = .inbox, read: Bool = false) -> SCv1_SmsMessage {
    var m = SCv1_SmsMessage()
    m.id = id
    m.address = address
    m.body = "Synthetic text \(id)"
    m.box = box
    m.timestampMs = 1_700_000_000_000 + id * 1_000
    m.read = read
    return m
}

private func notice(_ id: UInt64, from address: String = senderA) -> PhoneNotice {
    .message(id: id, address: address, body: "Synthetic text \(id)")
}

/// One process of the app: the real command client and a conversation store over a mark store that outlives the
/// process (the file on the iPhone), wired as `PhoneCenter` and `LinkSessionModel` do: the store sees each envelope
/// before the client.
private final class AppRun {
    let client = CommandClient(nowMs: { 1_000 }, random: { n in Data((0..<n).map { _ in UInt8.random(in: 0...255) }) })
    let store: ConversationStore
    var sent: [SCv1_Envelope] = []
    private var eventSeq: UInt64 = 0

    init(marks: SmsNoticeMarkStore) {
        store = ConversationStore(noticeMarks: marks)
    }

    /// READY of a new session; [authenticated]: the stored pairing's authenticated session.
    func connect(authenticated: Bool = true) {
        client.sessionReady(minor: 1, authenticated: authenticated) { [unowned self] fill in
            var e = SCv1_Envelope()
            e.messageID = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
            fill(&e)
            self.sent.append(e)
            return true
        }
        var s = SCv1_DeviceStatus()
        s.revision = 1
        s.features = [.smsSync, .smsEvents, .callLogSync]
        deliver { $0.deviceStatus = s }
    }

    /// The link drops (events in flight are lost).
    func disconnect() { client.sessionEnded() }

    @discardableResult
    func deliver(correlation: Data = Data(), _ fill: (inout SCv1_Envelope) -> Void) -> [PhoneNotice] {
        var e = SCv1_Envelope()
        e.correlationID = correlation
        fill(&e)
        let notices = store.observe(e, client: client)
        client.receive(e)
        return notices
    }

    /// Asks for the next SMS page from the client's cursor and answers it with [messages].
    func syncPage(_ messages: [SCv1_SmsMessage], more: Bool = false) -> [PhoneNotice] {
        #expect(client.requestSync(.sms))
        let request = sent.last!
        #expect(request.syncRequest.dataset == .sms)
        var p = SCv1_SmsPage()
        p.messages = messages
        p.nextCursor = Data("after-\(messages.map(\.id).max() ?? 0)".utf8)
        p.hasMore_p = more
        return deliver(correlation: request.messageID) { $0.smsPage = p }
    }

    func event(_ m: SCv1_SmsMessage, kind: SCv1_SmsEventKind = .received) -> [PhoneNotice] {
        eventSeq += 1
        var ev = SCv1_SmsEvent()
        ev.kind = kind
        ev.message = m
        ev.eventSeq = eventSeq
        return deliver { $0.smsEvent = ev }
    }

    /// The gateway cannot honour the client's cursor of [dataset].
    func cursorInvalid(_ dataset: SCv1_SyncDataset) -> [PhoneNotice] {
        #expect(client.requestSync(dataset))
        var r = SCv1_ErrorReport()
        r.code = .cursorInvalid
        r.category = .command
        return deliver(correlation: sent.last!.messageID) { $0.error = r }
    }
}

/// A process in sync: a first full sync of ids 1...10 (two pages) ran to its end.
private func synced(_ marks: SmsNoticeMarkStore) -> AppRun {
    let run = AppRun(marks: marks)
    run.connect()
    #expect(run.syncPage((1...5).map { sms($0) }, more: true).isEmpty)
    #expect(run.syncPage((6...10).map { sms($0) }).isEmpty)
    return run
}

@Suite struct RecoveredNoticeTests {
    @Test func aFirstFullSyncIsSilentAndSetsTheMarkAtItsEnd() {
        let marks = MemorySmsNoticeMarkStore()
        let run = AppRun(marks: marks)
        run.connect()
        // Unread received messages of the history (fresh pairing, reinstall, empty store): never notified.
        #expect(run.syncPage((1...5).map { sms($0) }, more: true).isEmpty)
        #expect(marks.mark == nil) // not before the sync's last page
        #expect(run.syncPage((6...10).map { sms($0, from: senderB) }).isEmpty)
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 10))
        #expect(run.store.messages.count == 10)
    }

    @Test func aMessageWhoseEventWasLostAtALinkDropIsNotifiedByTheNextSync() {
        let marks = MemorySmsNoticeMarkStore()
        let run = synced(marks)
        run.disconnect() // message 11 arrives on the Android phone now: its sms_event is lost
        run.connect() // READY: the client syncs every dataset from its cursor
        #expect(run.client.needsSync.contains(.sms))
        #expect(run.syncPage([sms(11, from: senderB), sms(12, box: .sent, read: true)]) == [notice(11, from: senderB)])
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 12))
        #expect(run.store.conversations.contains { $0.address == senderB && $0.unread == 1 }) // in the list too
        // Nothing new on the next sync: nothing notified again.
        run.disconnect()
        run.connect()
        #expect(run.syncPage([]).isEmpty)
    }

    @Test func eventThenPageNotifiesOnce() {
        let marks = MemorySmsNoticeMarkStore()
        let run = synced(marks)
        #expect(run.event(sms(11)) == [notice(11)])
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 10, notified: [11]))
        #expect(run.syncPage([sms(11)]).isEmpty)
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 11)) // covered by the page: no longer remembered
    }

    @Test func pageThenEventNotifiesOnce() {
        let marks = MemorySmsNoticeMarkStore()
        let run = synced(marks)
        #expect(run.syncPage([sms(11)]) == [notice(11)])
        #expect(run.event(sms(11)).isEmpty)
        // The same holds for a message the first full sync brought: an event for it later is not a new message.
        let fresh = AppRun(marks: MemorySmsNoticeMarkStore())
        fresh.connect()
        #expect(fresh.syncPage([sms(1), sms(2)]).isEmpty)
        #expect(fresh.event(sms(2)).isEmpty)
    }

    @Test func aMessageAlreadyHeldIsNotNotifiedByAPage() {
        let run = synced(MemorySmsNoticeMarkStore())
        // Held from events that posted no notice: a message already read, and a change of one not seen before.
        #expect(run.event(sms(11, read: true)).isEmpty)
        #expect(run.event(sms(12), kind: .changed).isEmpty)
        // The page lists them (11 marked unread again on the Android phone): shown before, so not new.
        #expect(run.syncPage([sms(11), sms(12), sms(13)]) == [notice(13)])
    }

    @Test func oldReadSentAndOtherBoxesAreSilent() {
        // A relaunch (empty store, so old messages are not held) with a mark at 10.
        let run = AppRun(marks: MemorySmsNoticeMarkStore(SmsNoticeMark(syncedThrough: 10)))
        run.connect()
        let n = run.syncPage([sms(4), sms(10), sms(11, read: true), sms(12, box: .sent), sms(13, box: .outbox),
                              sms(14, box: .draft), sms(15, box: .failed), sms(16, box: .queued), sms(17)])
        #expect(n == [notice(17)])
    }

    @Test func aRelaunchWithTheStoredMarkNotifiesTheMessagesOfTheGap() {
        let marks = MemorySmsNoticeMarkStore()
        let first = synced(marks)
        #expect(first.event(sms(11)) == [notice(11)]) // notified while the first process ran
        // iOS ends the process; the gateway's next notification relaunches the app as a new process (B7): the store,
        // the cursor and the event that woke it are gone; only the mark is left.
        let second = AppRun(marks: marks)
        #expect(second.store.messages.isEmpty)
        second.connect()
        #expect(second.client.cursors[.sms] == nil) // memory only: the sync starts from the beginning
        #expect(second.syncPage((1...10).map { sms($0) }, more: true).isEmpty) // history the first process knew
        #expect(second.syncPage([sms(11), sms(12, from: senderB), sms(13)]) == [notice(12, from: senderB), notice(13)])
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 13))
    }

    @Test func noMarkOrNoFinishedFirstSyncMeansAFirstFullSync() {
        // Empty store and no stored mark (reinstall, fresh pairing): the relaunch's sync is history.
        let none = AppRun(marks: MemorySmsNoticeMarkStore())
        none.connect()
        #expect(none.syncPage((1...3).map { sms($0) }).isEmpty)
        // A mark with notified ids only (the first full sync never ended before the process did) is no mark either.
        let marks = MemorySmsNoticeMarkStore(SmsNoticeMark(syncedThrough: nil, notified: [2]))
        let run = AppRun(marks: marks)
        run.connect()
        #expect(run.syncPage([sms(1), sms(2)], more: true).isEmpty)
        #expect(marks.mark == SmsNoticeMark(syncedThrough: nil, notified: [2]))
        #expect(run.syncPage([sms(3)]).isEmpty)
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 3))
    }

    @Test func aCursorInvalidRestartIsAFirstFullSync() {
        let marks = MemorySmsNoticeMarkStore()
        let run = synced(marks)
        run.disconnect()
        run.connect()
        // Another dataset's cursor refused: the SMS mark stays.
        #expect(run.cursorInvalid(.callLog).isEmpty)
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 10))
        // The SMS cursor refused: the client starts again from the beginning; the mark goes.
        #expect(run.cursorInvalid(.sms).isEmpty)
        #expect(marks.mark == nil)
        #expect(run.client.cursors[.sms] == nil && run.client.needsSync.contains(.sms))
        #expect(run.syncPage((1...10).map { sms($0) }, more: true).isEmpty)
        #expect(run.syncPage([sms(11), sms(12, from: senderB)]).isEmpty) // above the old mark, but history now
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 12))
        // After it ended, a recovery is notified again.
        run.disconnect()
        run.connect()
        #expect(run.syncPage([sms(13)]) == [notice(13)])
    }

    @Test func theNoticesOfOneSyncAreCapped() {
        let marks = MemorySmsNoticeMarkStore()
        let run = synced(marks)
        run.disconnect()
        run.connect()
        // Ten recovered messages in the first page: the three newest each, the others counted in one summary.
        let first = run.syncPage((11...20).map { sms($0) }, more: true)
        #expect(first == [.messageSummary(count: 7, anchorID: 11)] + (18...20).map { notice($0) })
        // The same sync's next page only updates that summary (same identifier).
        let second = run.syncPage((21...25).map { sms($0) })
        #expect(second == [.messageSummary(count: 12, anchorID: 11)])
        #expect(Set((first + second).map(\.identifier)) == ["sms-more-11", "sms-18", "sms-19", "sms-20"])
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 25))
        // The next sync has its own budget: three fit, no summary.
        run.disconnect()
        run.connect()
        #expect(run.syncPage((26...28).map { sms($0) }) == (26...28).map { notice($0) })
        #expect(ConversationStore.maxRecoveredNotices == 3)
    }

    @Test func nothingWithoutTheStoredPairingsAuthenticatedSession() {
        let marks = MemorySmsNoticeMarkStore(SmsNoticeMark(syncedThrough: 10))
        let run = AppRun(marks: marks)
        run.connect(authenticated: false)
        #expect(!run.client.connected && !run.client.requestSync(.sms))
        var p = SCv1_SmsPage()
        p.messages = [sms(11)]
        p.nextCursor = Data([1])
        #expect(run.deliver(correlation: Data(repeating: 9, count: 16)) { $0.smsPage = p }.isEmpty)
        #expect(run.event(sms(12)).isEmpty)
        var e = SCv1_Envelope()
        e.smsPage = p
        #expect(run.store.observe(e, authenticated: false, answers: .sms).isEmpty)
        #expect(run.store.messages.isEmpty)
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 10) && marks.saves == 0 && marks.clears == 0)
    }

    @Test func aPageTheClientDidNotAskForIsNeverNotified() {
        let marks = MemorySmsNoticeMarkStore()
        let run = synced(marks)
        var p = SCv1_SmsPage()
        p.messages = [sms(11)]
        p.nextCursor = Data([1])
        #expect(run.deliver(correlation: Data(repeating: 9, count: 16)) { $0.smsPage = p }.isEmpty)
        #expect(run.store.messages[11] != nil) // shown, not notified, and the mark does not move
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 10))
    }

    @Test func unpairOrANewPairingWipesTheMark() {
        let marks = MemorySmsNoticeMarkStore()
        let run = synced(marks)
        #expect(run.event(sms(11)) == [notice(11)])
        #expect(marks.mark != nil)
        run.store.clear() // PhoneCenter.clear(): unpair, or a new pairing committed
        #expect(marks.mark == nil && marks.clears >= 1)
        // The next pairing's sync is a first full sync.
        run.disconnect()
        run.connect()
        #expect(run.syncPage([sms(12), sms(13)]).isEmpty)
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 13))
    }

    @Test func theNotifiedIdsAreBounded() {
        let marks = MemorySmsNoticeMarkStore()
        let run = synced(marks)
        for id in UInt64(11)...UInt64(10 + SmsNoticeMark.maxNotified + 5) { #expect(run.event(sms(id)) == [notice(id)]) }
        #expect(marks.mark?.notified.count == SmsNoticeMark.maxNotified)
        #expect(marks.mark?.notified.first == 16) // the oldest went first
    }

    @Test func summaryIdentifiersCarryIdsOnly() {
        let n = PhoneNotice.messageSummary(count: 4, anchorID: 77)
        #expect(n.identifier == "sms-more-77")
        #expect(!n.identifier.contains("555"))
    }
}

@Suite struct SmsNoticeMarkFileTests {
    private func directory() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("sc-notice-mark-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    @Test func savedLoadedAndCleared() {
        let d = directory()
        defer { try? FileManager.default.removeItem(at: d) }
        let file = SmsNoticeMarkFile(directory: d)
        #expect(file.load() == nil)
        file.save(SmsNoticeMark(syncedThrough: 42, notified: [43, 45]))
        #expect(SmsNoticeMarkFile(directory: d).load() == SmsNoticeMark(syncedThrough: 42, notified: [43, 45]))
        file.save(SmsNoticeMark(syncedThrough: nil, notified: [7]))
        #expect(file.load() == SmsNoticeMark(syncedThrough: nil, notified: [7]))
        file.clear()
        #expect(file.load() == nil)
        #expect(!FileManager.default.fileExists(atPath: file.url!.path))
        file.clear() // nothing there: no error
    }

    @Test func theFileHoldsIdsOnly() throws {
        let d = directory()
        defer { try? FileManager.default.removeItem(at: d) }
        let file = SmsNoticeMarkFile(directory: d)
        file.save(SmsNoticeMark(syncedThrough: 42, notified: [43]))
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file.url!)) as? [String: Any]
        #expect(Set(json?.keys.map { $0 } ?? []) == ["v", "through", "notified"])
        #expect(file.url?.lastPathComponent == "sc-sms-notice-mark-v1")
    }

    @Test func aDamagedOrUnknownFileReadsAsNoMark() throws {
        let d = directory()
        defer { try? FileManager.default.removeItem(at: d) }
        let file = SmsNoticeMarkFile(directory: d)
        for text in ["not json", #"{"v":2,"through":5,"notified":[]}"#, #"{"through":5,"notified":[]}"#,
                     #"{"v":1,"through":-1,"notified":[]}"#,
                     #"{"v":1,"notified":["# + (0...SmsNoticeMark.maxNotified).map(String.init).joined(separator: ",") + "]}"] {
            try Data(text.utf8).write(to: file.url!)
            #expect(file.load() == nil)
        }
    }

    @Test func withoutADirectoryThereIsNoMark() {
        let file = SmsNoticeMarkFile(directory: nil)
        file.save(SmsNoticeMark(syncedThrough: 1))
        #expect(file.load() == nil)
        file.clear()
    }

    @Test func aRelaunchReadsTheMarkTheEarlierProcessWrote() {
        let d = directory()
        defer { try? FileManager.default.removeItem(at: d) }
        let first = AppRun(marks: SmsNoticeMarkFile(directory: d))
        first.connect()
        #expect(first.syncPage((1...3).map { sms($0) }).isEmpty)
        let second = AppRun(marks: SmsNoticeMarkFile(directory: d))
        second.connect()
        #expect(second.syncPage((1...3).map { sms($0) }, more: true).isEmpty)
        #expect(second.syncPage([sms(4, from: senderB)]) == [notice(4, from: senderB)])
        second.store.clear()
        #expect(SmsNoticeMarkFile(directory: d).load() == nil)
    }
}
