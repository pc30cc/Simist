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

/// Gateway timestamps of the idealised pages: message `id` at `base + id` seconds.
private let base: UInt64 = 1_700_000_000_000
/// The iPhone's clock at the first page of `synced`'s first full sync: after message 10, before message 11.
private let floor0 = base + 10_500
private let day: UInt64 = 86_400_000
/// `PhoneCenter.historyWindowMs`: the first sync of an app run without a cursor asks for 90 days.
private let historyWindow = 90 * day

private func ts(_ id: UInt64) -> UInt64 { base + id * 1_000 }

private func sms(_ id: UInt64, from address: String = senderA, box: SCv1_SmsBox = .inbox, read: Bool = false,
                 at timestamp: UInt64? = nil) -> SCv1_SmsMessage {
    var m = SCv1_SmsMessage()
    m.id = id
    m.address = address
    m.body = "Synthetic text \(id)"
    m.box = box
    m.timestampMs = timestamp ?? ts(id)
    m.read = read
    return m
}

private func notice(_ id: UInt64, from address: String = senderA) -> PhoneNotice {
    .message(id: id, address: address, body: "Synthetic text \(id)")
}

/// The stored mark after a first full sync whose first page arrived at [floor].
private func mark(_ through: UInt64?, floor: UInt64 = floor0, notified: [UInt64] = []) -> SmsNoticeMark {
    SmsNoticeMark(syncedThrough: through, floorMs: through == nil ? 0 : floor,
                  notified: notified.map { SmsNoticeMark.Notified(id: $0, timestampMs: ts($0)) })
}

private final class Clock {
    var now: UInt64
    init(_ now: UInt64) { self.now = now }
}

/// The gateway's SMS paging as `CommandRouter.onSync` does it (Kotlin), in either of the two gateways an Android phone
/// can run; every test names the one it uses. No byte budget: the synthetic pages are small.
///
/// `windowInQuery: false`, a gateway built before merge 6c3e2c2 (main 6ac947b; a phone not rebuilt since still runs
/// it): a cursor request reads `smsAfter(last, size + 1)` (`_id > last ORDER BY _id LIMIT size + 1`) and only then drops
/// rows older than `min_timestamp_ms`; `fill` takes at most `size` and reports `has_more` from the rows left after that
/// filter, so a windowed page can end the sync early. An explicit fetch reads each range with `fetchRanges`
/// (`smsAfter(first - 1, min(last - first + 1, size + 1 - taken))`, ids as signed 64-bit) and then keeps the rows inside
/// any range.
///
/// `windowInQuery: true`, the gateway on main since merge 6c3e2c2 (`ws-t/sync-window-in-query` 2fe5060, b197bef): the
/// window is part of the read, before the limit (`_id > last AND date >= min ORDER BY _id LIMIT size + 1`), so
/// `has_more` and the cursor count only rows inside it; an explicit fetch is not windowed and cuts each range's read to
/// that range before the next range is read.
///
/// Both: the next cursor is the page's last id, or `last` for an empty page; an explicit fetch answers the request's own
/// cursor (empty: 0).
private final class FakeGateway {
    let windowInQuery: Bool
    private(set) var rows: [SCv1_SmsMessage] = []
    private(set) var answered = 0
    /// Explicit fetches of one row (the store's probes for the floor) answered.
    private(set) var probes = 0

    init(windowInQuery: Bool) { self.windowInQuery = windowInQuery }

    func add(_ ms: [SCv1_SmsMessage]) {
        rows = (rows + ms).sorted { $0.id < $1.id }
    }

    private func after(_ id: Int64, _ cap: Int) -> [SCv1_SmsMessage] {
        Array(rows.filter { Int64($0.id) > max(0, id) }.prefix(max(0, cap)))
    }

    func answer(_ request: SCv1_Envelope) -> SCv1_Envelope {
        answered += 1
        let r = request.syncRequest
        let last = Self.decode(r.cursor)
        let size = Int(r.pageSize)
        let fetch = r.fetchIds.map { (Int64(bitPattern: $0.first), Int64(bitPattern: $0.last)) }
        let selected: [SCv1_SmsMessage]
        if !fetch.isEmpty, size == 1 { probes += 1 }
        if !fetch.isEmpty {
            var out: [SCv1_SmsMessage] = []
            for (first, lastID) in fetch {
                let want = max(0, size + 1 - out.count)
                if want == 0 { break }
                let read = after(first - 1, Int(min(lastID - first + 1, Int64(want))))
                out += windowInQuery ? read.filter { Int64($0.id) >= first && Int64($0.id) <= lastID } : read
            }
            selected = out.filter { m in fetch.contains { Int64(m.id) >= $0.0 && Int64(m.id) <= $0.1 } }
        } else if windowInQuery {
            selected = Array(rows.filter { Int64($0.id) > max(0, last) && $0.timestampMs >= r.minTimestampMs }.prefix(size + 1))
        } else {
            selected = after(last, size + 1).filter { $0.timestampMs >= r.minTimestampMs }
        }
        var p = SCv1_SmsPage()
        p.messages = Array(selected.prefix(size))
        p.hasMore_p = selected.count > size
        p.nextCursor = Self.encode(fetch.isEmpty ? (p.messages.last.map { Int64($0.id) } ?? last) : last)
        var e = SCv1_Envelope()
        e.correlationID = request.messageID
        e.smsPage = p
        return e
    }

    static func encode(_ v: Int64) -> Data { Data("FG".utf8) + withUnsafeBytes(of: v.bigEndian) { Data($0) } }

    static func decode(_ c: Data) -> Int64 {
        guard c.count == 10 else { return 0 }
        return c.dropFirst(2).reduce(Int64(0)) { ($0 << 8) | Int64($1) }
    }
}

/// One process of the app: the real command client and a conversation store over a mark store that outlives the
/// process (the file on the iPhone), wired as `PhoneCenter` and `LinkSessionModel` do: the store sees each envelope
/// before the client.
private final class AppRun {
    let client = CommandClient(nowMs: { 1_000 }, random: { n in Data((0..<n).map { _ in UInt8.random(in: 0...255) }) })
    let clock: Clock
    let store: ConversationStore
    var sent: [SCv1_Envelope] = []
    private var eventSeq: UInt64 = 0
    private var pacer = SyncPacer()

    init(marks: SmsNoticeMarkStore, now: UInt64 = floor0) {
        let clock = Clock(now)
        self.clock = clock
        store = ConversationStore(noticeMarks: marks, nowMs: { clock.now })
    }

    /// READY of a new session; [authenticated]: the stored pairing's authenticated session.
    func connect(authenticated: Bool = true, features: [SCv1_CatalogueFeature] = [.smsSync, .smsEvents, .callLogSync]) {
        client.sessionReady(minor: 1, authenticated: authenticated) { [unowned self] fill in
            var e = SCv1_Envelope()
            e.messageID = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
            fill(&e)
            self.sent.append(e)
            return true
        }
        pacer.reset()
        var s = SCv1_DeviceStatus()
        s.revision = 1
        s.features = features
        deliver { $0.deviceStatus = s }
    }

    /// The link drops (events in flight are lost).
    func disconnect() { client.sessionEnded() }

    @discardableResult
    func deliver(correlation: Data = Data(), _ fill: (inout SCv1_Envelope) -> Void) -> [PhoneNotice] {
        var e = SCv1_Envelope()
        e.correlationID = correlation
        fill(&e)
        return deliver(e)
    }

    @discardableResult
    func deliver(_ e: SCv1_Envelope) -> [PhoneNotice] {
        let notices = store.observe(e, client: client)
        client.receive(e)
        return notices
    }

    /// Asks for the next SMS page from the client's cursor and answers it with [messages] (an idealised page).
    func syncPage(_ messages: [SCv1_SmsMessage], more: Bool = false) -> [PhoneNotice] {
        #expect(client.requestSync(.sms))
        let request = sent.last!
        #expect(request.syncRequest.dataset == .sms)
        return answer(request, messages, more: more)
    }

    /// The store's gap fetch request, if it sends one now (a fetch that ends there posts nothing: else `gapStep`).
    func gapRequest() -> SCv1_Envelope? {
        let (request, notices) = gapStep()
        #expect(notices.isEmpty)
        return request
    }

    /// One call of the store's gap fetch, as `PhoneCenter.syncIfDue` makes it: the request it sent, if any, and what it
    /// posted when it could ask nothing more in this session.
    func gapStep() -> (request: SCv1_Envelope?, notices: [PhoneNotice]) {
        let before = sent.count
        let notices = store.fetchGapIfDue(client: client)
        #expect(sent.count <= before + 1)
        return (sent.count > before ? sent.last : nil, notices)
    }

    /// One windowed cursor request (no cursor: the 90-day window from this run's clock) answered by [gateway].
    func firstCursorPage(_ gateway: FakeGateway) -> [PhoneNotice] {
        let since = client.cursors[.sms] == nil && clock.now > historyWindow ? clock.now - historyWindow : 0
        #expect(client.requestSync(.sms, sinceMs: since))
        return deliver(gateway.answer(sent.last!))
    }

    func answer(_ request: SCv1_Envelope, _ messages: [SCv1_SmsMessage], more: Bool = false) -> [PhoneNotice] {
        var p = SCv1_SmsPage()
        p.messages = messages
        p.nextCursor = Data("after-\(messages.map(\.id).max() ?? 0)".utf8)
        p.hasMore_p = more
        return deliver(correlation: request.messageID) { $0.smsPage = p }
    }

    /// The app's SMS sync as `PhoneCenter.syncIfDue` runs it (the store's gap fetch first, then the cursor requests the
    /// `SyncPacer` allows, the 90-day window only without a cursor, `pacer.answered` only for a cursor sync page),
    /// answered by [gateway] in order until nothing more is asked in this session; every notice.
    func runSync(_ gateway: FakeGateway) -> [PhoneNotice] {
        var notices: [PhoneNotice] = []
        for _ in 0..<400 {
            let before = sent.count
            notices += store.fetchGapIfDue(client: client)
            for d in pacer.due(needs: client.needsSync, wanted: [.sms], nowMs: clock.now, serves: { _ in true }) {
                let since = client.cursors[d] == nil && clock.now > historyWindow ? clock.now - historyWindow : 0
                if !client.requestSync(d, sinceMs: since) { pacer.notSent(d) }
            }
            let requests = sent[before...]
            if requests.isEmpty { break }
            for r in requests {
                if client.fetchDataset(answering: r.messageID) == nil { pacer.answered(.sms) }
                notices += deliver(gateway.answer(r))
            }
        }
        return notices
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

/// A process in sync: a first full sync of ids 1...10 (two pages) ran to its end; its first page came at `floor0`.
private func synced(_ marks: SmsNoticeMarkStore) -> AppRun {
    let run = AppRun(marks: marks)
    run.connect()
    #expect(run.syncPage((1...5).map { sms($0) }, more: true).isEmpty)
    #expect(run.syncPage((6...10).map { sms($0) }).isEmpty)
    return run
}

@Suite struct RecoveredNoticeTests {
    @Test func aFirstFullSyncIsSilentAndSetsTheMarkAtItsFirstPage() {
        let marks = MemorySmsNoticeMarkStore()
        let run = AppRun(marks: marks)
        run.connect()
        // Unread received messages of the history (fresh pairing, reinstall, empty store): never notified.
        #expect(run.syncPage((1...5).map { sms($0) }, more: true).isEmpty)
        // Stored at the first page: a relaunch before the sync ends keeps the floor (the cursor is memory only).
        #expect(marks.mark == mark(5, floor: floor0)) // the floor: the iPhone's clock at the first page
        run.clock.now += 60_000
        #expect(run.syncPage((6...10).map { sms($0, from: senderB) }).isEmpty) // history: older than the floor
        #expect(marks.mark == mark(10, floor: floor0)) // the floor does not move
        #expect(run.store.messages.count == 10)
    }

    @Test func aFirstFullSyncThatSpansALinkDropRecoversWhatArrivedMeanwhile() throws {
        // A first full sync longer than a session (the pacer's 20 pages; the fixed gateway honours has_more): the link
        // drops before it ends and message 11 arrives on the Android phone then; its sms_event is lost.
        let marks = MemorySmsNoticeMarkStore()
        let run = AppRun(marks: marks)
        run.connect()
        #expect(run.syncPage((1...5).map { sms($0) }, more: true).isEmpty)
        run.disconnect()
        run.connect()
        // The cursor goes on where it was: the rest of the history (silent), then message 11 (after the floor).
        #expect(run.syncPage((6...10).map { sms($0) }, more: true).isEmpty)
        #expect(run.syncPage([sms(11, from: senderB), sms(12, box: .sent)]) == [notice(11, from: senderB)])
        #expect(marks.mark == mark(12))
        // A relaunch before the first sync ended (the cursor is gone, the mark is kept): the same, by the gap fetch.
        let marks2 = MemorySmsNoticeMarkStore()
        let first = AppRun(marks: marks2)
        first.connect()
        #expect(first.syncPage((1...5).map { sms($0) }, more: true).isEmpty)
        let second = AppRun(marks: marks2, now: floor0 + day)
        second.connect()
        let gap = try #require(second.gapRequest())
        #expect(gap.syncRequest.fetchIds.first?.first == 6)
        #expect(second.answer(gap, (6...10).map { sms($0) } + [sms(11, from: senderB)]) == [notice(11, from: senderB)])
    }

    @Test func aMessageWhoseEventWasLostAtALinkDropIsNotifiedByTheNextSync() {
        let marks = MemorySmsNoticeMarkStore()
        let run = synced(marks)
        run.disconnect() // message 11 arrives on the Android phone now: its sms_event is lost
        run.connect() // READY: the client syncs every dataset from its cursor
        #expect(run.client.needsSync.contains(.sms))
        #expect(run.syncPage([sms(11, from: senderB), sms(12, box: .sent, read: true)]) == [notice(11, from: senderB)])
        #expect(marks.mark == mark(12))
        #expect(run.store.conversations.contains { $0.address == senderB && $0.unread == 1 }) // in the list too
        // Nothing new on the next sync: nothing notified again.
        run.disconnect()
        run.connect()
        #expect(run.syncPage([]).isEmpty)
    }

    @Test func eventThenPageNotifiesOnce() throws {
        let marks = MemorySmsNoticeMarkStore()
        let run = synced(marks)
        #expect(run.event(sms(11)) == [notice(11)])
        #expect(marks.mark == mark(10, notified: [11]))
        #expect(run.syncPage([sms(11)]).isEmpty)
        #expect(marks.mark == mark(11)) // covered by the page: no longer remembered
        // The same through the gap fetch of the next session.
        #expect(run.event(sms(12)) == [notice(12)])
        run.disconnect()
        run.connect()
        let gap = try #require(run.gapRequest())
        #expect(run.answer(gap, [sms(12)]).isEmpty)
    }

    @Test func pageThenEventNotifiesOnce() throws {
        let marks = MemorySmsNoticeMarkStore()
        let run = synced(marks)
        #expect(run.syncPage([sms(11)]) == [notice(11)])
        #expect(run.event(sms(11)).isEmpty)
        // A gap fetch page, then the event.
        run.disconnect()
        run.connect()
        let gap = try #require(run.gapRequest())
        #expect(run.answer(gap, [sms(12)]) == [notice(12)])
        #expect(run.event(sms(12)).isEmpty)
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
        let run = AppRun(marks: MemorySmsNoticeMarkStore(mark(10)))
        run.connect()
        let n = run.syncPage([sms(4), sms(10), sms(11, read: true), sms(12, box: .sent), sms(13, box: .outbox),
                              sms(14, box: .draft), sms(15, box: .failed), sms(16, box: .queued),
                              sms(17, at: floor0 - 1), // above the mark but older than the pairing's first sync
                              sms(18)])
        #expect(n == [notice(18)])
    }

    @Test func aRelaunchWithTheStoredMarkNotifiesTheMessagesOfTheGap() throws {
        let marks = MemorySmsNoticeMarkStore()
        let first = synced(marks)
        #expect(first.event(sms(11)) == [notice(11)]) // notified while the first process ran
        // iOS ends the process; the gateway's next notification relaunches the app as a new process (B7): the store,
        // the cursor and the event that woke it are gone; only the mark is left.
        let second = AppRun(marks: marks, now: floor0 + day)
        #expect(second.store.messages.isEmpty)
        second.connect()
        #expect(second.client.cursors[.sms] == nil) // memory only: the cursor sync starts from the beginning
        // The gap fetch asks for the rows above the mark first, whatever the cursor sync does.
        let gap = try #require(second.gapRequest())
        #expect(gap.syncRequest.fetchIds.map { [$0.first, $0.last] } == [[11, UInt64(Int64.max)]])
        #expect(gap.syncRequest.cursor.isEmpty && gap.syncRequest.minTimestampMs == 0)
        #expect(second.answer(gap, [sms(11), sms(12, from: senderB), sms(13)]) == [notice(12, from: senderB), notice(13)])
        #expect(marks.mark == mark(13))
        #expect(second.gapRequest() == nil) // once per session
        // The cursor sync's pages bring the history and the same messages: nothing again.
        #expect(second.syncPage((1...10).map { sms($0) }, more: true).isEmpty)
        #expect(second.syncPage([sms(11), sms(12, from: senderB), sms(13)]).isEmpty)
        // Without the gap fetch, the cursor sync alone recovers them too.
        let third = AppRun(marks: MemorySmsNoticeMarkStore(mark(10)), now: floor0 + day)
        third.connect()
        #expect(third.syncPage((1...10).map { sms($0) }, more: true).isEmpty)
        #expect(third.syncPage([sms(11), sms(12)]) == [notice(11), notice(12)])
    }

    @Test func noMarkMeansAFirstFullSync() {
        // Empty store and no stored mark (reinstall, fresh pairing): the relaunch's sync is history; no gap fetch.
        let none = AppRun(marks: MemorySmsNoticeMarkStore())
        none.connect()
        #expect(none.gapRequest() == nil)
        #expect(none.syncPage((1...3).map { sms($0) }).isEmpty)
        // A mark with notified ids only (events before any page of the first full sync) is no mark either.
        let marks = MemorySmsNoticeMarkStore(mark(nil, notified: [2]))
        let run = AppRun(marks: marks)
        run.connect()
        #expect(run.gapRequest() == nil)
        #expect(run.syncPage([sms(1), sms(2)], more: true).isEmpty)
        #expect(marks.mark == mark(2)) // set by the first page; the notified id at or below it dropped
        #expect(run.syncPage([sms(3)]).isEmpty) // above the mark, but older than the floor: history
        #expect(marks.mark == mark(3))
    }

    @Test func aCursorInvalidRestartIsAFirstFullSync() throws {
        let marks = MemorySmsNoticeMarkStore()
        let run = synced(marks)
        run.disconnect()
        run.connect()
        let gap = try #require(run.gapRequest()) // in flight when the cursor is refused
        // Another dataset's cursor refused: the SMS mark stays.
        #expect(run.cursorInvalid(.callLog).isEmpty)
        #expect(marks.mark == mark(10))
        // The SMS cursor refused: the client starts again from the beginning; the mark goes.
        #expect(run.cursorInvalid(.sms).isEmpty)
        #expect(marks.mark == nil)
        #expect(run.client.cursors[.sms] == nil && run.client.needsSync.contains(.sms))
        #expect(run.answer(gap, [sms(11)]).isEmpty) // the gap fetch's late answer: shown, never notified
        #expect(run.gapRequest() == nil)
        run.clock.now = floor0 + day
        #expect(run.syncPage((1...10).map { sms($0) }, more: true).isEmpty)
        #expect(run.syncPage([sms(11), sms(12, from: senderB)]).isEmpty) // above the old mark, but history now
        #expect(marks.mark == mark(12, floor: floor0 + day))
        // After it ended, a recovery is notified again.
        run.disconnect()
        run.connect()
        #expect(run.syncPage([sms(13, at: floor0 + day + 1)]) == [notice(13)])
    }

    @Test func aRecoveryIsPostedOnceAtItsEndWithTheNewestEach() {
        let marks = MemorySmsNoticeMarkStore()
        let run = synced(marks)
        run.disconnect()
        run.connect()
        // Fifteen recovered messages over two pages of one sync: nothing until its last page.
        #expect(run.syncPage((11...20).map { sms($0) }, more: true).isEmpty)
        #expect(marks.mark == mark(10)) // the stored mark stays below what is not posted yet
        let posted = run.syncPage((21...25).map { sms($0) })
        // The newest three each (they end on top), the twelve others in one summary named after the lowest id.
        #expect(posted == [.messageSummary(count: 12, anchorID: 11)] + (23...25).map { notice($0) })
        #expect(marks.mark == mark(25))
        // The next sync has its own budget: three fit, no summary.
        run.disconnect()
        run.connect()
        #expect(run.syncPage((26...28).map { sms($0) }) == (26...28).map { notice($0) })
        #expect(ConversationStore.maxRecoveredNotices == 3)
    }

    @Test func theGapFetchPagesOncePerSession() throws {
        let marks = MemorySmsNoticeMarkStore(mark(10))
        let run = AppRun(marks: marks, now: floor0 + day)
        run.connect()
        let first = try #require(run.gapRequest())
        #expect(first.syncRequest.dataset == .sms && first.syncRequest.pageSize == 50)
        #expect(run.gapRequest() == nil) // in flight
        #expect(run.answer(first, [sms(11), sms(12)], more: true).isEmpty) // posted at the end
        let second = try #require(run.gapRequest())
        #expect(second.syncRequest.fetchIds.first?.first == 13)
        #expect(run.answer(second, [sms(13)]) == (11...13).map { notice($0) })
        #expect(run.gapRequest() == nil) // done for this session
        // The cursor sync is not touched by the gap fetch.
        #expect(run.client.cursors[.sms] == nil && run.client.needsSync.contains(.sms))
        // Next session: again from the mark; an unanswered request is asked again after the time-out, and the
        // earlier one still counts when it is answered.
        run.disconnect()
        run.connect()
        let late = try #require(run.gapRequest())
        run.clock.now += ConversationStore.gapFetchTimeoutMs - 1
        #expect(run.gapRequest() == nil)
        run.clock.now += 1
        let again = try #require(run.gapRequest())
        #expect(again.syncRequest.fetchIds.first?.first == 14)
        #expect(run.answer(late, [sms(14)]) == [notice(14)]) // the fetch ends here
        #expect(run.answer(again, [sms(14), sms(15)]) == [notice(15)]) // a late answer still counts, posted at once
        #expect(marks.mark == mark(15))
        // At most `maxGapPagesPerSession` pages in a session; the last one posts what it found.
        run.disconnect()
        run.connect()
        var notices: [PhoneNotice] = []
        for id in UInt64(16)..<UInt64(16 + ConversationStore.maxGapPagesPerSession) {
            notices += run.answer(try #require(run.gapRequest()), [sms(id)], more: true)
        }
        #expect(run.gapRequest() == nil)
        #expect(notices == [.messageSummary(count: 7, anchorID: 16), notice(23), notice(24), notice(25)])
        // Without the gateway's SMS sync feature, or without a mark, nothing is asked.
        let noFeature = AppRun(marks: MemorySmsNoticeMarkStore(mark(10)))
        noFeature.connect(features: [.smsEvents])
        #expect(noFeature.gapRequest() == nil)
    }

    @Test(arguments: [false, true])
    func aGapRequestAskedAgainIsTheOneWaitedFor(windowInQuery: Bool) throws {
        // The first request is never answered; after the time-out it is asked again, and that one is answered at once
        // with more to come: the next page is asked at once, page after page (the lost one is not waited for).
        let gateway = FakeGateway(windowInQuery: windowInQuery)
        gateway.add((1...10).map { sms($0) } + (11...200).map { sms($0, read: true) } + [sms(201)])
        let run = AppRun(marks: MemorySmsNoticeMarkStore(mark(10)), now: floor0 + day)
        run.connect()
        let lost = try #require(run.gapRequest())
        #expect(run.gapRequest() == nil) // in flight
        run.clock.now += ConversationStore.gapFetchTimeoutMs
        var notices: [PhoneNotice] = []
        for _ in 0..<4 {
            notices += run.deliver(gateway.answer(try #require(run.gapRequest())))
        }
        #expect(notices == [notice(201)])
        #expect(run.gapRequest() == nil) // done
        // The lost one's late answer still counts (nothing new in it) and posts nothing again.
        #expect(run.deliver(gateway.answer(lost)).isEmpty)
    }

    @Test func aGapRequestIsAskedAgainWhenTheClockWentBack() throws {
        // The gap request is lost; the cursor sync ends and its recovery waits for the gap fetch. The iPhone's wall clock
        // is then set back an hour: the lost request counts as timed out, so the fetch goes on in this session.
        let marks = MemorySmsNoticeMarkStore(mark(10))
        let run = AppRun(marks: marks, now: floor0 + day)
        run.connect()
        _ = try #require(run.gapRequest()) // never answered
        #expect(run.syncPage([sms(11)]).isEmpty)
        run.clock.now -= 3_600_000
        let again = try #require(run.gapRequest())
        #expect(run.answer(again, [sms(11)]) == [notice(11)])
        #expect(marks.mark == mark(11))
    }

    @Test(arguments: [false, true])
    func aCursorInvalidDoesNotRenewTheSessionsGapAllowance(windowInQuery: Bool) throws {
        // Stored mark 10, then 1 990 read rows: the session's gap fetch uses its 10 pages. Then the SMS cursor is refused:
        // the restarted first full sync sets a new mark (below rows older than its floor) in the same session. The gap
        // fetch does not start again with a new allowance: at most 10 pages and 64 probes in one session.
        let gateway = FakeGateway(windowInQuery: windowInQuery)
        gateway.add((1...10).map { sms($0) } + (11...2_000).map { sms($0, read: true) })
        let marks = MemorySmsNoticeMarkStore(mark(10))
        let run = AppRun(marks: marks, now: floor0 + day)
        run.connect()
        var pages = 0, probes = 0
        for _ in 0..<(ConversationStore.maxGapPagesPerSession + ConversationStore.maxLocateProbesPerSession + 5) {
            guard let r = run.gapRequest() else { break }
            if r.syncRequest.pageSize == 1 { probes += 1 } else { pages += 1 }
            #expect(run.deliver(gateway.answer(r)).isEmpty)
        }
        #expect(pages == ConversationStore.maxGapPagesPerSession && probes == 0)
        #expect(run.cursorInvalid(.sms).isEmpty)
        #expect(run.firstCursorPage(gateway).isEmpty) // the restart's first page: a new mark (50) and floor
        #expect(marks.mark == mark(50, floor: floor0 + day))
        for _ in 0..<(ConversationStore.maxGapPagesPerSession + ConversationStore.maxLocateProbesPerSession + 5) {
            guard let r = run.gapRequest() else { break }
            if r.syncRequest.pageSize == 1 { probes += 1 } else { pages += 1 }
            #expect(run.deliver(gateway.answer(r)).isEmpty)
        }
        #expect(pages <= ConversationStore.maxGapPagesPerSession && probes <= ConversationStore.maxLocateProbesPerSession)
        #expect(pages + probes == ConversationStore.maxGapPagesPerSession) // nothing more after the refusal
        // The next session goes on from the new mark with a new allowance.
        run.disconnect()
        run.connect()
        #expect(run.gapRequest()?.syncRequest.fetchIds.first?.first == 51)
    }

    @Test func aFloorAheadOfTheClockIsPulledBackToIt() throws {
        // The iPhone's clock is a day ahead when the pairing's first full sync runs, so the floor is a day ahead of the
        // gateway's time; then the clock is set right.
        let marks = MemorySmsNoticeMarkStore()
        let run = AppRun(marks: marks, now: floor0 + day)
        run.connect()
        #expect(run.syncPage((1...10).map { sms($0) }).isEmpty)
        #expect(marks.mark == mark(10, floor: floor0 + day))
        run.clock.now = floor0 + 60_000
        run.disconnect()
        run.connect()
        // A cursor page does not show that the mark is at the gateway's newest row: the floor stays.
        #expect(run.syncPage([]).isEmpty)
        #expect(marks.mark == mark(10, floor: floor0 + day))
        // The session's gap fetch does (no row above the mark, no `has_more`): only then the floor is pulled back.
        #expect(run.answer(try #require(run.gapRequest()), []).isEmpty)
        #expect(marks.mark == mark(10, floor: floor0 + 60_000)) // pulled back to the clock, and stored
        // Message 11 arrives later with its gateway time; its sms_event is lost: notified, not silent for a day.
        run.clock.now = floor0 + 180_000
        run.disconnect()
        run.connect()
        #expect(run.syncPage([sms(11, from: senderB, at: floor0 + 120_000)]) == [notice(11, from: senderB)])
        // A floor behind the clock is never moved.
        #expect(marks.mark == mark(11, floor: floor0 + 60_000))
    }

    @Test func anErrorAnsweringTheGapFetchPostsWhatWasFound() throws {
        let run = AppRun(marks: MemorySmsNoticeMarkStore(mark(10)), now: floor0 + day)
        run.connect()
        #expect(run.answer(try #require(run.gapRequest()), [sms(11)], more: true).isEmpty)
        let next = try #require(run.gapRequest())
        var r = SCv1_ErrorReport()
        r.code = .permissionRevoked
        r.category = .permission
        #expect(run.deliver(correlation: next.messageID) { $0.error = r } == [notice(11)])
        #expect(run.gapRequest() == nil)
    }

    @Test(arguments: [false, true])
    func aProcessThatEndsBeforePostingLeavesTheRecoveryToTheNextOne(windowInQuery: Bool) throws {
        let marks = MemorySmsNoticeMarkStore(mark(10))
        let gateway = FakeGateway(windowInQuery: windowInQuery)
        gateway.add((1...10).map { sms($0) } + (11...130).map { sms($0) })
        let first = AppRun(marks: marks, now: floor0 + day)
        first.connect()
        let gap = try #require(first.gapRequest())
        #expect(first.deliver(gateway.answer(gap)).isEmpty) // 11...60, more to come: the process ends now
        #expect(marks.mark == mark(10)) // held back below the recovery
        let second = AppRun(marks: marks, now: floor0 + day)
        second.connect()
        let notices = second.runSync(gateway)
        #expect(notices == [.messageSummary(count: 117, anchorID: 11), notice(128), notice(129), notice(130)])
        #expect(marks.mark == mark(130))
    }

    @Test func aReusedIdIsNotifiedAgain() throws {
        // Message 11 was notified from its event by an earlier process; then deleted on the Android phone (the newest
        // row) and a new message got id 11 again (the SMS table can reuse it). A different timestamp: a new message.
        let marks = MemorySmsNoticeMarkStore(mark(10, notified: [11]))
        let run = AppRun(marks: marks, now: floor0 + day)
        run.connect()
        #expect(run.event(sms(11)).isEmpty) // the same message again
        let reused = sms(11, at: ts(11) + 3_600_000)
        let other = AppRun(marks: MemorySmsNoticeMarkStore(mark(10, notified: [11])), now: floor0 + day)
        other.connect()
        #expect(other.event(reused) == [notice(11)])
        // By the gap fetch as well.
        let third = AppRun(marks: MemorySmsNoticeMarkStore(mark(10, notified: [11])), now: floor0 + day)
        third.connect()
        #expect(third.answer(try #require(third.gapRequest()), [reused]) == [notice(11)])
    }

    @Test func nothingWithoutTheStoredPairingsAuthenticatedSession() {
        let marks = MemorySmsNoticeMarkStore(mark(10))
        let run = AppRun(marks: marks)
        run.connect(authenticated: false)
        #expect(!run.client.connected && !run.client.requestSync(.sms))
        #expect(run.gapRequest() == nil)
        var p = SCv1_SmsPage()
        p.messages = [sms(11)]
        p.nextCursor = Data([1])
        #expect(run.deliver(correlation: Data(repeating: 9, count: 16)) { $0.smsPage = p }.isEmpty)
        #expect(run.event(sms(12)).isEmpty)
        var e = SCv1_Envelope()
        e.smsPage = p
        #expect(run.store.observe(e, authenticated: false, answers: .sms).isEmpty)
        #expect(run.store.messages.isEmpty)
        #expect(marks.mark == mark(10) && marks.saves == 0 && marks.clears == 0)
    }

    @Test func aPageTheClientDidNotAskForIsNeverNotified() {
        let marks = MemorySmsNoticeMarkStore()
        let run = synced(marks)
        var p = SCv1_SmsPage()
        p.messages = [sms(11)]
        p.nextCursor = Data([1])
        #expect(run.deliver(correlation: Data(repeating: 9, count: 16)) { $0.smsPage = p }.isEmpty)
        #expect(run.store.messages[11] != nil) // shown, not notified, and the mark does not move
        #expect(marks.mark == mark(10))
    }

    @Test func unpairOrANewPairingWipesTheMark() throws {
        let marks = MemorySmsNoticeMarkStore()
        let run = synced(marks)
        #expect(run.event(sms(11)) == [notice(11)])
        run.disconnect()
        run.connect()
        let gap = try #require(run.gapRequest())
        #expect(run.syncPage([sms(12)], more: true).isEmpty) // a recovery waiting
        #expect(marks.mark != nil)
        run.store.clear() // PhoneCenter.clear(): unpair, or a new pairing committed
        #expect(marks.mark == nil && marks.clears >= 1)
        #expect(run.answer(gap, [sms(12), sms(13)]).isEmpty) // nothing of the old pairing is posted
        // The next pairing's sync is a first full sync.
        run.disconnect()
        run.connect()
        #expect(run.gapRequest() == nil)
        #expect(run.syncPage([sms(12), sms(13)]).isEmpty)
        #expect(marks.mark == mark(13))
    }

    @Test func theNotifiedIdsAreBounded() {
        let marks = MemorySmsNoticeMarkStore()
        let run = synced(marks)
        for id in UInt64(11)...UInt64(10 + SmsNoticeMark.maxNotified + 5) { #expect(run.event(sms(id)) == [notice(id)]) }
        #expect(marks.mark?.notified.count == SmsNoticeMark.maxNotified)
        #expect(marks.mark?.notified.first?.id == 16) // the oldest went first
    }

    @Test func summaryIdentifiersCarryIdsOnly() {
        let n = PhoneNotice.messageSummary(count: 4, anchorID: 77)
        #expect(n.identifier == "sms-more-77")
        #expect(!n.identifier.contains("555"))
    }
}

/// The same rules against a gateway that pages as `CommandRouter.onSync` does, 90-day window included, both as built
/// before merge 6c3e2c2 (its first windowed page can end the first full sync early: empty, or the few in-window rows
/// among the oldest `size + 1`) and as on main since (the first page holds the window's oldest rows, or none when no SMS
/// is in the window). Either way the id mark can be far below the history; the time floor keeps that history silent.
@Suite struct GatewayPagingNoticeTests {
    private let t0 = base + 500 * day // the iPhone's clock at the fresh pairing

    /// 300 rows from about 400 days ago, then 20 from the last ten days: inbox, every third one unread, every fifth sent.
    private func history() -> [SCv1_SmsMessage] {
        (UInt64(1)...320).map { id in
            let at = id <= 300 ? t0 - 400 * day + id * 60_000 : t0 - 10 * day + id * 60_000
            return sms(id, from: id % 2 == 0 ? senderA : senderB, box: id % 5 == 0 ? .sent : .inbox, read: id % 3 != 0, at: at)
        }
    }

    @Test func anEmptyWindowedFirstPageDoesNotOpenTheHistoryToNotices() {
        // A gateway built before merge 6c3e2c2. The fixed gateway lists the 20 rows inside the window here; for its
        // empty first page see `aFixedGatewayWithNoSmsInTheWindowListsNothing` and
        // `aLowMarkIsRaisedToTheFloorWithoutWalkingTheHistory`.
        let gateway = FakeGateway(windowInQuery: false)
        gateway.add(history())
        let marks = MemorySmsNoticeMarkStore()
        let run = AppRun(marks: marks, now: t0)
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
        // The gateway's windowed first page: rows 1...51 are all older than the window, so it answered nothing and
        // `has_more` false (a gateway paging defect, raised separately): the first full sync's mark is 0. The gap fetch's
        // first page (1...50) is all older than the floor, so it searched for the floor instead: the mark is at the
        // newest row after a few single-row probes, and nothing was notified.
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 320, floorMs: t0))
        #expect(gateway.probes <= 16)
        // Neither the gap fetch's history page (it started the search) nor the probe rows are listed: the list shows
        // only what the windowed cursor sync brought (here nothing, the gateway defect), not the 50 oldest SMS.
        #expect(run.store.messages.isEmpty)
        // Seconds later the link drops and comes back (B3, B5, B6): the cursor (no window now) walks the history for the
        // list; every unread inbox row is at or below the mark and older than the floor.
        run.clock.now = t0 + 60_000
        run.disconnect()
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
        #expect(run.store.messages.count == 320)
        #expect(marks.mark?.syncedThrough == 320)
        // A real new message whose event is lost: notified by the next session, once.
        gateway.add([sms(321, from: senderB, at: t0 + 3_600_000)])
        run.clock.now = t0 + 7_200_000
        run.disconnect()
        run.connect()
        #expect(run.runSync(gateway) == [notice(321, from: senderB)])
        run.disconnect()
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
    }

    @Test(arguments: [false, true])
    func aTruncatedWindowedFirstPageDoesNotOpenTheHistoryToNotices(windowInQuery: Bool) {
        let gateway = FakeGateway(windowInQuery: windowInQuery)
        gateway.add((1...39).map { sms($0, at: t0 - 200 * day + $0) } + (40...51).map { sms($0, at: t0 - 70 * day + $0) }
                    + (52...101).map { sms($0, at: t0 - 60 * day + $0) })
        let marks = MemorySmsNoticeMarkStore()
        let run = AppRun(marks: marks, now: t0)
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
        // Before merge 6c3e2c2 only 40...51 came, then `has_more` false, and the gap fetch brought 52...101; the fixed
        // gateway's cursor sync brings 40...101 in two pages (and the gap fetch, once the first page set the mark,
        // 90...101). All unread, within 90 days, older than the floor: silent, and the mark is at the newest row.
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 101, floorMs: t0))
        // Pull to refresh or a reconnect: the cursor pages the same rows for the list; still silent.
        run.clock.now = t0 + 60_000
        run.disconnect()
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
        #expect(marks.mark?.syncedThrough == 101)
        #expect(run.store.messages.count == 62)
    }

    /// 3 000 rows from about 400 days ago (every third one unread): nothing within 90 days.
    private func oldHistory() -> [SCv1_SmsMessage] {
        (UInt64(1)...3_000).map { id in sms(id, from: id % 2 == 0 ? senderA : senderB, read: id % 3 != 0, at: t0 - 400 * day + id * 60_000) }
    }

    @Test(arguments: [false, true])
    func aLowMarkIsRaisedToTheFloorWithoutWalkingTheHistory(windowInQuery: Bool) throws {
        // Today's gateway, or the fixed one on a phone with no SMS in the last 90 days: the first full sync's windowed
        // page is empty, so its mark is 0. The process ends before its gap fetch could search (B7: one session per
        // process); message 3001 arrives later and its event is lost.
        let gateway = FakeGateway(windowInQuery: windowInQuery)
        gateway.add(oldHistory())
        let marks = MemorySmsNoticeMarkStore()
        let pairing = AppRun(marks: marks, now: t0)
        pairing.connect()
        #expect(pairing.syncPage([]).isEmpty)
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 0, floorMs: t0))
        gateway.add([sms(3_001, from: senderB, at: t0 + 3_600_000)])
        // The relaunched process (empty cursor) notifies it in its first session: the gap fetch's first page is history,
        // so it searches for the floor (single rows) and pages from there, not through 3 000 rows.
        let relaunch = AppRun(marks: marks, now: t0 + 7_200_000)
        relaunch.connect()
        #expect(relaunch.runSync(gateway) == [notice(3_001, from: senderB)])
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 3_001, floorMs: t0))
        #expect(gateway.probes <= 2 * 12 + 2) // about 2·log2(3 000 / 64) + log2(64): far below 60 pages
        #expect(relaunch.store.messages[3_001] != nil)
        // Link drops afterwards: nothing again, and only the rows above the mark are fetched.
        relaunch.disconnect()
        relaunch.connect()
        #expect(relaunch.runSync(gateway).isEmpty)
    }

    @Test(arguments: [false, true])
    func aSearchCutShortGoesOnFromTheRaisedMark(windowInQuery: Bool) throws {
        // The fixed gateway's windowed cursor page (no cursor in the second process) also brings 3001 and ends the
        // search; before merge 6c3e2c2 that page is empty and the search goes on: one notice either way.
        let gateway = FakeGateway(windowInQuery: windowInQuery)
        gateway.add(oldHistory())
        let marks = MemorySmsNoticeMarkStore(SmsNoticeMark(syncedThrough: 0, floorMs: t0))
        let first = AppRun(marks: marks, now: t0 + 60_000)
        first.connect()
        // The gap fetch's first page (history), then three probes; the process ends.
        for _ in 0..<4 { #expect(first.deliver(gateway.answer(try #require(first.gapRequest()))).isEmpty) }
        let raised = try #require(marks.mark?.syncedThrough)
        #expect(raised > 50) // each probe that found history raised the stored mark
        gateway.add([sms(3_001, from: senderB, at: t0 + 120_000)])
        let second = AppRun(marks: marks, now: t0 + 180_000)
        second.connect()
        let gap = try #require(second.gapRequest())
        #expect(gap.syncRequest.fetchIds.first?.first == raised + 1)
        #expect(second.deliver(gateway.answer(gap)).isEmpty)
        #expect(second.runSync(gateway) == [notice(3_001, from: senderB)])
    }

    @Test(arguments: [false, true])
    func probeRowsAfterTheFloorAreStillNotifiedByThePaging(windowInQuery: Bool) {
        // Mark 0 below 100 rows of history; 101...103 arrived after the floor, unread, their events lost. Probes land on
        // some of them while searching: they are neither listed nor notified then, so the paging that follows notifies
        // all three, once.
        let gateway = FakeGateway(windowInQuery: windowInQuery)
        gateway.add((1...100).map { sms($0, at: t0 - day + $0) } + (101...103).map { sms($0, at: t0 + $0 * 1_000) })
        let marks = MemorySmsNoticeMarkStore(SmsNoticeMark(syncedThrough: 0, floorMs: t0))
        let run = AppRun(marks: marks, now: t0 + day)
        run.connect()
        #expect(run.runSync(gateway) == [notice(101), notice(102), notice(103)])
        #expect(gateway.probes > 0)
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 103, floorMs: t0))
    }

    @Test func theFixedGatewaysLongFirstSyncKeepsTheFloorAcrossSessionsAndRelaunches() {
        // The fixed gateway (window inside the query, has_more from the real rows): 1 200 read SMS in the last 80 days,
        // more than the pacer's 20 pages of one session.
        let gateway = FakeGateway(windowInQuery: true)
        gateway.add((UInt64(1)...1_200).map { sms($0, read: true, at: t0 - 80 * day + $0 * 5_000_000) })
        let marks = MemorySmsNoticeMarkStore()
        let run = AppRun(marks: marks, now: t0)
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 1_200, floorMs: t0)) // set at the first page, raised by the search
        // The link drops; 1201 arrives and its event is lost: the next session notifies it once (by the gap fetch; the
        // cursor sync, still in the history, brings it later, silent).
        gateway.add([sms(1_201, from: senderB, at: t0 + 60_000)])
        run.clock.now = t0 + 120_000
        run.disconnect()
        run.connect()
        #expect(run.runSync(gateway) == [notice(1_201, from: senderB)])
        for _ in 0..<3 {
            run.disconnect()
            run.connect()
            #expect(run.runSync(gateway).isEmpty)
        }
        // One session per process (B7): the mark of the first process is kept, so the third one notifies 1202.
        let marks2 = MemorySmsNoticeMarkStore()
        let gateway2 = FakeGateway(windowInQuery: true)
        gateway2.add((UInt64(1)...1_200).map { sms($0, read: true, at: t0 - 80 * day + $0 * 5_000_000) })
        var got: [[PhoneNotice]] = []
        for i in UInt64(0)..<3 {
            if i == 2 { gateway2.add([sms(1_202, from: senderB, at: t0 + 2 * 3_600_000 - 1)]) } // its waking event lost
            let process = AppRun(marks: marks2, now: t0 + i * 3_600_000)
            process.connect()
            got.append(process.runSync(gateway2))
        }
        #expect(got == [[], [], [notice(1_202, from: senderB)]])
    }

    @Test(arguments: [false, true])
    func aRelaunchNotifiesTheGapInTheRelaunchSession(windowInQuery: Bool) {
        // An earlier process set the mark at 320 (first full sync at t0); then iOS ended it.
        let gateway = FakeGateway(windowInQuery: windowInQuery)
        gateway.add(history())
        gateway.add([sms(321, from: senderB, at: t0 + 3_600_000)]) // its event woke the app and was lost (B7)
        let marks = MemorySmsNoticeMarkStore(SmsNoticeMark(syncedThrough: 320, floorMs: t0))
        let run = AppRun(marks: marks, now: t0 + 7_200_000)
        run.connect()
        // The gap fetch brings 321 at once. The windowed cursor sync answers nothing before merge 6c3e2c2 (as above);
        // the fixed gateway's brings 301...321 in the same round, 321 already held then: one notice either way.
        #expect(run.runSync(gateway) == [notice(321, from: senderB)])
        #expect(run.store.messages[321] != nil)
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 321, floorMs: t0))
    }

    /// 200 rows over the last 80 days, every third one unread: more than one page in the window (fixed gateway).
    private func recentHistory() -> [SCv1_SmsMessage] {
        (UInt64(1)...200).map { id in sms(id, read: id % 3 != 0, at: t0 - 80 * day + id * (80 * day / 200) - 1) }
    }

    @Test(arguments: [(false, UInt64(30)), (true, UInt64(30)), (false, UInt64(0)), (true, UInt64(0))])
    func aClockBehindThePairingNeverOpensTheHistory(args: (Bool, UInt64)) throws {
        // The pairing process gets only the first full sync's first page (its mark below the history, floor t0), then
        // ends (B7). The relaunched process reads its clock before the pairing (set back by hand 30 days, or reset to 0).
        // The floor is not pulled back while the mark may be below history: nothing is notified, then or later.
        let (windowInQuery, daysBack) = args
        let gateway = FakeGateway(windowInQuery: windowInQuery)
        gateway.add(windowInQuery ? recentHistory() : history())
        let newest = try #require(gateway.rows.last?.id)
        let marks = MemorySmsNoticeMarkStore()
        let pairing = AppRun(marks: marks, now: t0)
        pairing.connect()
        #expect(pairing.firstCursorPage(gateway).isEmpty)
        #expect(marks.mark?.floorMs == t0 && (marks.mark?.syncedThrough ?? newest) < newest)
        let wrong = AppRun(marks: marks, now: daysBack == 0 ? 0 : t0 - daysBack * day)
        wrong.connect()
        #expect(wrong.runSync(gateway).isEmpty)
        #expect(marks.mark?.syncedThrough == newest)
        // The mark is at the newest row now: the floor follows the (wrong) clock, which opens nothing.
        #expect(marks.mark?.floorMs == wrong.clock.now)
        let right = AppRun(marks: marks, now: t0 + day)
        right.connect()
        #expect(right.runSync(gateway).isEmpty)
        // A message that arrives afterwards and whose event is lost: notified once.
        gateway.add([sms(newest + 1, from: senderB, at: t0 + day + 60_000)])
        right.clock.now = t0 + day + 120_000
        right.disconnect()
        right.connect()
        #expect(right.runSync(gateway) == [notice(newest + 1, from: senderB)])
        right.disconnect()
        right.connect()
        #expect(right.runSync(gateway).isEmpty)
    }

    @Test(arguments: [false, true])
    func aWrongClockReadingIsNotStoredWhileTheMarkIsBelowHistory(windowInQuery: Bool) throws {
        // One gap page read with the clock 30 days before the pairing; the process ends there. The next process has a
        // correct clock: the stored floor is still the pairing's, so the history stays silent. The fixed gateway's first
        // page is empty only without SMS in the window: its history here is the 300 old rows alone.
        let gateway = FakeGateway(windowInQuery: windowInQuery)
        gateway.add(windowInQuery ? Array(history().prefix(300)) : history())
        let newest = try #require(gateway.rows.last?.id)
        let marks = MemorySmsNoticeMarkStore()
        let pairing = AppRun(marks: marks, now: t0)
        pairing.connect()
        #expect(pairing.firstCursorPage(gateway).isEmpty)
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 0, floorMs: t0))
        let wrong = AppRun(marks: marks, now: t0 - 30 * day)
        wrong.connect()
        #expect(wrong.deliver(gateway.answer(try #require(wrong.gapRequest()))).isEmpty)
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 50, floorMs: t0))
        let right = AppRun(marks: marks, now: t0 + day)
        right.connect()
        #expect(right.runSync(gateway).isEmpty)
        #expect(marks.mark == SmsNoticeMark(syncedThrough: newest, floorMs: t0))
    }

    @Test func aFixedGatewayWithNoSmsInTheWindowListsNothing() {
        // The fixed gateway, a fresh pairing, 300 SMS all about 200 days old (every third unread): the windowed first page
        // is empty, the gap fetch's first page is history and starts the search. None of it is listed or notified.
        let gateway = FakeGateway(windowInQuery: true)
        gateway.add((UInt64(1)...300).map { sms($0, read: $0 % 3 != 0, at: t0 - 200 * day + $0 * 60_000) })
        let marks = MemorySmsNoticeMarkStore()
        let run = AppRun(marks: marks, now: t0)
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
        #expect(run.store.messages.isEmpty)
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 300, floorMs: t0))
    }

    @Test func withNoSmsInTheWindowALostMessageIsNotifiedInTheNextSession() {
        // The fixed gateway, every SMS older than the window (WS-C §4b's open iPhone follow-up): the first windowed page
        // is empty and its cursor (0) is stored, so today each later sync of this process asks from id 0 without a window
        // and walks the 3 000 old rows, 20 pages per session. A message whose event is lost meanwhile does not wait
        // for that walk: the next session's gap fetch (first in each round, from the mark the search raised) brings and
        // notifies it once; the walk is silent and does not notify it again.
        let gateway = FakeGateway(windowInQuery: true)
        gateway.add(oldHistory())
        let marks = MemorySmsNoticeMarkStore()
        let run = AppRun(marks: marks, now: t0)
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 3_000, floorMs: t0))
        gateway.add([sms(3_001, from: senderB, at: t0 + 60_000)])
        run.clock.now = t0 + 120_000
        run.disconnect()
        run.connect()
        #expect(run.runSync(gateway) == [notice(3_001, from: senderB)])
        #expect(run.store.messages[3_001] != nil)
        for _ in 0..<4 {
            run.disconnect()
            run.connect()
            #expect(run.runSync(gateway).isEmpty)
        }
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 3_001, floorMs: t0))
    }

    @Test(arguments: [false, true])
    func idsNearTheSigned64BitMaximum(windowInQuery: Bool) {
        // History 1...60 and 2^63 − 21 ... 2^63 − 4, then two unread messages after the floor at the top of the id range;
        // mark 0 (relaunch). On the fixed gateway the windowed cursor page brings both and raises the mark to 2^63 − 1
        // while the gap fetch is under way: the fetch can ask nothing more, so it ends and posts them in this session.
        let top = UInt64(Int64.max)
        let gateway = FakeGateway(windowInQuery: windowInQuery)
        gateway.add((UInt64(1)...60).map { sms($0, at: t0 - 300 * day + $0) }
                    + ((top - 20)...(top - 3)).map { sms($0, at: t0 - 100 * day + ($0 + 30 - top)) }
                    + [sms(top - 1, at: t0 + 10), sms(top, from: senderB, at: t0 + 20)])
        let marks = MemorySmsNoticeMarkStore(SmsNoticeMark(syncedThrough: 0, floorMs: t0))
        let run = AppRun(marks: marks, now: t0 + day)
        run.connect()
        #expect(run.runSync(gateway) == [notice(top - 1), notice(top, from: senderB)])
        #expect(marks.mark == SmsNoticeMark(syncedThrough: top, floorMs: t0))
        #expect(gateway.probes <= ConversationStore.maxLocateProbesPerSession)
        run.disconnect()
        run.connect()
        #expect(run.gapRequest() == nil)
        #expect(run.runSync(gateway).isEmpty)
    }

    @Test(arguments: [false, true])
    func aProbeRowAboveTheSigned64BitRangeDoesNotCrash(windowInQuery: Bool) throws {
        // A paired gateway answers a probe with a row id of 2^64 − 1 (never from Android: its ids are signed 64-bit) once
        // the search has its upper bound. The mark takes it (robustness only: no arithmetic overflow), and the gap fetch
        // ends for the session.
        let gateway = FakeGateway(windowInQuery: windowInQuery)
        gateway.add((UInt64(1)...200).map { sms($0, at: t0 - 400 * day + $0 * 60_000) })
        let marks = MemorySmsNoticeMarkStore(SmsNoticeMark(syncedThrough: 0, floorMs: t0))
        let run = AppRun(marks: marks, now: t0 + day)
        run.connect()
        #expect(run.deliver(gateway.answer(try #require(run.gapRequest()))).isEmpty) // history: the search starts
        var bounded = false
        for _ in 0..<10 where !bounded {
            let answer = gateway.answer(try #require(run.gapRequest()))
            bounded = answer.smsPage.messages.isEmpty
            #expect(run.deliver(answer).isEmpty)
        }
        #expect(bounded)
        let probe = try #require(run.gapRequest())
        #expect(probe.syncRequest.pageSize == 1)
        #expect(run.answer(probe, [sms(UInt64.max, at: t0 - 1)], more: true).isEmpty)
        #expect(marks.mark?.syncedThrough == UInt64.max)
        #expect(run.gapRequest() == nil)
    }

    @Test(arguments: [false, true])
    func aLargeRecoveryIsPostedOnceWithTheNewestEach(windowInQuery: Bool) {
        let gateway = FakeGateway(windowInQuery: windowInQuery)
        gateway.add((1...10).map { sms($0) } + (11...130).map { sms($0) })
        let marks = MemorySmsNoticeMarkStore(mark(10))
        let run = AppRun(marks: marks, now: floor0 + day)
        run.connect()
        let notices = run.runSync(gateway) // the cursor sync and the gap fetch both page through 11...130
        #expect(notices == [.messageSummary(count: 117, anchorID: 11), notice(128), notice(129), notice(130)])
        #expect(Set(notices.map(\.identifier)).count == notices.count)
        #expect(marks.mark == mark(130))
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
        file.save(mark(42, notified: [43, 45]))
        #expect(SmsNoticeMarkFile(directory: d).load() == mark(42, notified: [43, 45]))
        file.save(mark(nil, notified: [7]))
        #expect(file.load() == mark(nil, notified: [7]))
        file.clear()
        #expect(file.load() == nil)
        #expect(!FileManager.default.fileExists(atPath: file.url!.path))
        file.clear() // nothing there: no error
    }

    @Test func theFileHoldsIdsAndTimesOnly() throws {
        let d = directory()
        defer { try? FileManager.default.removeItem(at: d) }
        let file = SmsNoticeMarkFile(directory: d)
        file.save(mark(42, notified: [43]))
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file.url!)) as? [String: Any]
        #expect(Set(json?.keys.map { $0 } ?? []) == ["v", "through", "floor", "notified"])
        let entry = (json?["notified"] as? [[String: Any]])?.first
        #expect(Set(entry?.keys.map { $0 } ?? []) == ["id", "ts"])
        #expect(file.url?.lastPathComponent == "sc-sms-notice-mark-v1")
    }

    @Test func aDamagedOrUnknownFileReadsAsNoMark() throws {
        let d = directory()
        defer { try? FileManager.default.removeItem(at: d) }
        let file = SmsNoticeMarkFile(directory: d)
        let many = (0...SmsNoticeMark.maxNotified).map { #"{"id":\#($0),"ts":1}"# }.joined(separator: ",")
        for text in ["not json", #"{"v":2,"through":5,"floor":1,"notified":[]}"#, #"{"through":5,"floor":1,"notified":[]}"#,
                     #"{"v":1,"through":-1,"floor":1,"notified":[]}"#, #"{"v":1,"through":5,"notified":[]}"#,
                     #"{"v":1,"through":5,"floor":1,"notified":[6]}"#,
                     #"{"v":1,"floor":0,"notified":["# + many + "]}"] {
            try Data(text.utf8).write(to: file.url!)
            #expect(file.load() == nil)
        }
    }

    @Test func withoutADirectoryThereIsNoMark() {
        let file = SmsNoticeMarkFile(directory: nil)
        file.save(mark(1))
        #expect(file.load() == nil)
        file.clear()
    }

    @Test func aRelaunchReadsTheMarkTheEarlierProcessWrote() throws {
        let d = directory()
        defer { try? FileManager.default.removeItem(at: d) }
        let first = AppRun(marks: SmsNoticeMarkFile(directory: d), now: base + 3_500)
        first.connect()
        #expect(first.syncPage((1...3).map { sms($0) }).isEmpty)
        let second = AppRun(marks: SmsNoticeMarkFile(directory: d), now: base + 60_000)
        second.connect()
        #expect(second.answer(try #require(second.gapRequest()), [sms(4, from: senderB)]) == [notice(4, from: senderB)])
        second.store.clear()
        #expect(SmsNoticeMarkFile(directory: d).load() == nil)
    }
}
