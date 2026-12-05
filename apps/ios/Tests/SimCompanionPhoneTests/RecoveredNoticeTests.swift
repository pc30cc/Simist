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
/// `SyncWindow.historyMs`: the SMS cursor sync asks for 90 days until a page brings a row (WS-I §8.11).
private let historyWindow = SyncWindow.historyMs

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
/// cursor (empty: 0). A cursor this gateway issued in another [epoch] (another pairing: `beginPairing` starts a new
/// one, and `SyncCursor.decode` rejects the cursor) is answered with `CURSOR_INVALID`; a cursor it did not issue reads as
/// the start, as before.
private final class FakeGateway {
    let windowInQuery: Bool
    let epoch: UInt8
    private(set) var rows: [SCv1_SmsMessage] = []
    private(set) var answered = 0
    /// Explicit fetches of one row (the store's probes for the floor) answered.
    private(set) var probes = 0

    init(windowInQuery: Bool, epoch: UInt8 = 0) {
        self.windowInQuery = windowInQuery
        self.epoch = epoch
    }

    func delete(_ ids: Set<UInt64>) { rows.removeAll { ids.contains($0.id) } }

    func add(_ ms: [SCv1_SmsMessage]) {
        rows = (rows + ms).sorted { $0.id < $1.id }
    }

    private func after(_ id: Int64, _ cap: Int) -> [SCv1_SmsMessage] {
        Array(rows.filter { Int64($0.id) > max(0, id) }.prefix(max(0, cap)))
    }

    func answer(_ request: SCv1_Envelope) -> SCv1_Envelope {
        answered += 1
        let r = request.syncRequest
        guard let last = Self.decode(r.cursor, epoch: epoch) else {
            var invalid = SCv1_Envelope()
            invalid.correlationID = request.messageID
            var report = SCv1_ErrorReport()
            report.code = .cursorInvalid
            report.category = .command
            invalid.error = report
            return invalid
        }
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
        p.nextCursor = Self.encode(fetch.isEmpty ? (p.messages.last.map { Int64($0.id) } ?? last) : last, epoch: epoch)
        var e = SCv1_Envelope()
        e.correlationID = request.messageID
        e.smsPage = p
        return e
    }

    static func encode(_ v: Int64, epoch: UInt8) -> Data {
        Data("FG".utf8) + [epoch] + withUnsafeBytes(of: v.bigEndian) { Data($0) }
    }

    /// The cursor's last id; nil for one issued in another epoch.
    static func decode(_ c: Data, epoch: UInt8) -> Int64? {
        let b = [UInt8](c)
        guard b.count == 11, b[0] == UInt8(ascii: "F"), b[1] == UInt8(ascii: "G") else { return 0 }
        guard b[2] == epoch else { return nil }
        return b.dropFirst(3).reduce(Int64(0)) { ($0 << 8) | Int64($1) }
    }
}

/// One process of the app: the real command client and a conversation store over a mark store that outlives the
/// process (the file on the iPhone), wired as `PhoneCenter` and `LinkSessionModel` do: the sync window, the pacer and
/// the store see each envelope before the client (`deliver`), and `runSync` runs `PhoneCenter.syncIfDue` after READY and
/// after every envelope the client applies (`syncStep`, as the client's `onChange` → `commandsChanged` does).
private final class AppRun {
    let client = CommandClient(nowMs: { 1_000 }, random: { n in Data((0..<n).map { _ in UInt8.random(in: 0...255) }) })
    let clock: Clock
    let store: ConversationStore
    /// The cursor sync's window (`PhoneCenter.window`): memory only, so a new `AppRun` (a relaunch) starts afresh.
    var window = SyncWindow()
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

    /// `PhoneCenter.observe`, then the client: the window, the pacer (a page of a cursor sync request, or its
    /// `CURSOR_INVALID`, answers it), the store, then `CommandClient.receive`.
    @discardableResult
    func deliver(_ e: SCv1_Envelope) -> [PhoneNotice] {
        window.observe(e, client: client)
        switch e.body {
        case .smsPage? where client.fetchDataset(answering: e.correlationID) == nil: pacer.answered(.sms)
        case .error(let r)? where r.code == .cursorInvalid:
            if let d = client.syncDataset(answering: e.correlationID) { pacer.answered(d) }
        default: break
        }
        let notices = store.observe(e, client: client)
        client.receive(e)
        return notices
    }

    /// Unpair, or a new pairing committed (`PhoneCenter.clear()`): the store and the sync window start afresh, and the
    /// command client (one per process, in `LinkSessionModel`) forgets its operations, recent messages, missed calls,
    /// sync cursors and last status (`forgetPairing`).
    func clear() {
        store.clear()
        window = SyncWindow()
        client.forgetPairing()
    }

    /// "Load older messages" tapped as `PhoneCenter.loadMore(.sms)` does it (the store's request; at the cursor sync's
    /// session cap the cap is lifted too), then the app's sync answered by [gateway] until it is quiet (`runSync`).
    func loadMore(_ gateway: FakeGateway) -> [PhoneNotice] {
        let from = sent.count
        store.loadOlder(client: client)
        if pacer.reachedCap(.sms) { pacer.allowMore(.sms) }
        return runSync(gateway, from: from)
    }

    /// The messages list offers the "Load older messages" tap (`MessagesView`: `OlderMessages.offersTap` with
    /// `PhoneCenter.reachedHistoryCap(.sms)`).
    var offersLoadOlder: Bool { store.olderMessages(client: client).offersTap(syncCapped: pacer.reachedCap(.sms)) }

    /// The cursor `sync_request`s of [dataset] sent from index [from] on (explicit fetches left out).
    func cursorRequests(from: Int, _ dataset: SCv1_SyncDataset = .sms) -> [SCv1_SyncRequest] {
        sent[from...].compactMap { e in
            guard case .syncRequest(let r)? = e.body, r.dataset == dataset, r.fetchIds.isEmpty else { return nil }
            return r
        }
    }

    /// One cursor request of [dataset] sent as `PhoneCenter.syncIfDue` sends it now (through the window; not answered).
    func windowedRequest(_ dataset: SCv1_SyncDataset) -> SCv1_Envelope {
        let sentNow = window.request(dataset, client: client, wallMs: clock.now)
        #expect(sentNow)
        return sent.last!
    }

    /// "Load older messages" tapped (`PhoneCenter.loadMore(.sms)`): the store's request, and each wider one it asks
    /// after an empty answer (`fetchOlderIfDue`, as `syncIfDue` calls it), answered by [gateway] in order.
    func tapLoadOlder(_ gateway: FakeGateway) -> (requests: [SCv1_SyncRequest], notices: [PhoneNotice]) {
        var requests: [SCv1_SyncRequest] = []
        var notices: [PhoneNotice] = []
        var before = sent.count
        store.loadOlder(client: client)
        for _ in 0..<(ConversationStore.maxOlderWidenings + 5) {
            let new = sent[before...]
            if new.isEmpty { break }
            before = sent.count
            for r in new {
                requests.append(r.syncRequest)
                notices += deliver(gateway.answer(r))
            }
            store.fetchOlderIfDue(client: client)
        }
        return (requests, notices)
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
        #expect(client.cursors[.sms] == nil)
        let request = windowedRequest(.sms)
        #expect(request.syncRequest.minTimestampMs == clock.now - historyWindow)
        return deliver(gateway.answer(request))
    }

    func answer(_ request: SCv1_Envelope, _ messages: [SCv1_SmsMessage], more: Bool = false) -> [PhoneNotice] {
        var p = SCv1_SmsPage()
        p.messages = messages
        p.nextCursor = Data("after-\(messages.map(\.id).max() ?? 0)".utf8)
        p.hasMore_p = more
        return deliver(correlation: request.messageID) { $0.smsPage = p }
    }

    /// `PhoneCenter.syncIfDue`: the store's gap fetch first (what it posts when it ends), a "Load older" tap's next
    /// range, then the cursor requests the `SyncPacer` allows for the client's `needsSync` and the window's `due`, sent
    /// through the window.
    func syncStep() -> [PhoneNotice] {
        guard client.connected else { return [] }
        let notices = store.fetchGapIfDue(client: client)
        store.fetchOlderIfDue(client: client)
        for d in pacer.due(needs: client.needsSync.union(window.due), wanted: [.sms], nowMs: clock.now, serves: { _ in true }) {
            if !window.request(d, client: client, wallMs: clock.now) { pacer.notSent(d) }
        }
        return notices
    }

    /// The app's SMS sync: `syncStep` (as after READY), then [gateway] answers the requests sent from [from] (default:
    /// now) one at a time in the order sent, and `syncStep` runs after each answer the client applies, until nothing
    /// is left to answer; every notice.
    func runSync(_ gateway: FakeGateway, from: Int? = nil) -> [PhoneNotice] {
        var next = from ?? sent.count
        var notices = syncStep()
        for _ in 0..<4_000 {
            guard next < sent.count else { break }
            let r = sent[next]
            next += 1
            notices += deliver(gateway.answer(r))
            notices += syncStep()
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

/// Taps "Load older" until it can ask nothing more (at most [taps] times); the ranges asked, tap by tap.
private func tapUntilDone(_ run: AppRun, _ gateway: FakeGateway, taps: Int = 60) -> [[[UInt64]]] {
    var asked: [[[UInt64]]] = []
    for _ in 0..<taps where run.store.olderMessages(client: run.client) == .available {
        let tap = run.tapLoadOlder(gateway)
        #expect(tap.notices.isEmpty)
        asked += tap.requests.map { r in r.fetchIds.map { [$0.first, $0.last] } }
    }
    return asked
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
        // Received now, during the session (a live event: one dated before the session is backlog, RG18).
        let reused = sms(11, at: floor0 + day)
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
        // Seconds later the link drops and comes back (B3, B5, B6). The cursor sync keeps the window until a page brings
        // a row (WS-I §8.11); this gateway's windowed page is empty again although probe row 320, inside the window, was
        // seen: the window is dropped and the sync asked again at once, so the cursor walks the history for the list as
        // before; every unread inbox row is at or below the mark and older than the floor.
        run.clock.now = t0 + 60_000
        run.disconnect()
        run.connect()
        let before = run.sent.count
        #expect(run.runSync(gateway).isEmpty)
        let cursor = run.cursorRequests(from: before)
        #expect(cursor.first?.minTimestampMs == t0 + 60_000 - historyWindow)
        #expect(cursor.count > 1 && cursor.dropFirst().allSatisfy { $0.minTimestampMs == 0 })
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
        // The fixed gateway, every SMS older than the window (WS-C §4b's iPhone follow-up (a)): the first windowed page is
        // empty and the cursor stays at 0. A message whose event is lost meanwhile is brought and notified once by the next
        // session's gap fetch (first in each round, from the mark the search raised). The cursor sync keeps the window
        // (WS-I §8.11), so its windowed page brings the same message (silent) instead of the 3 000 old rows from id 1
        // (before §8.11 every later sync of the process walked them, 20 pages per session); after that row the cursor
        // goes on from it without the window, and the list holds that message only.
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
        let before = run.sent.count
        #expect(run.runSync(gateway) == [notice(3_001, from: senderB)])
        #expect(run.cursorRequests(from: before).map(\.minTimestampMs) == [t0 + 120_000 - historyWindow])
        #expect(run.store.messages[3_001] != nil)
        for _ in 0..<4 {
            run.disconnect()
            run.connect()
            let from = run.sent.count
            #expect(run.runSync(gateway).isEmpty)
            // One request from the cursor the page with 3001 left, without the window: nothing from id 1.
            #expect(run.cursorRequests(from: from).map(\.minTimestampMs) == [0])
        }
        #expect(run.store.messages.keys.sorted() == [3_001])
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 3_001, floorMs: t0))
    }

    @Test(arguments: [false, true])
    func anAllOldSmsHistoryIsNotWalkedAtEverySync(windowInQuery: Bool) {
        // WS-C §4b's iPhone follow-up (a), WS-I §8.11: every SMS is older than the window, so the first windowed page is
        // empty and the cursor stays at 0. Each later sync keeps the window and costs one empty page; before §8.11 it
        // asked from that cursor without the window and paged the old history from id 1, 20 pages per session.
        let gateway = FakeGateway(windowInQuery: windowInQuery)
        gateway.add(oldHistory())
        let marks = MemorySmsNoticeMarkStore()
        let run = AppRun(marks: marks, now: t0)
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 3_000, floorMs: t0))
        for i in UInt64(1)...3 {
            run.clock.now = t0 + i * 60_000
            run.disconnect()
            run.connect()
            let before = run.sent.count
            let answered = gateway.answered
            #expect(run.runSync(gateway).isEmpty)
            #expect(run.cursorRequests(from: before).map(\.minTimestampMs) == [run.clock.now - historyWindow])
            #expect(gateway.answered - answered == 2) // that page and the gap fetch's empty page above the mark
            #expect(run.store.messages.isEmpty) // nothing outside the window listed ("Load older" brings it)
        }
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 3_000, floorMs: t0))
    }

    @Test(arguments: [false, true])
    func anSmsSeenInsideTheWindowTellsTheTwoGatewaysApart(windowInQuery: Bool) {
        // Every SMS older than the window, then a new one arrives while the link is up (its event notified). In the next
        // session the cursor sync still carries the window (no page has brought a row). The fixed gateway answers with
        // the new row: the cursor moves past it and the window is no longer sent. A gateway built before merge 6c3e2c2
        // reads only rows 1...51 and answers nothing although that row is inside the window: the window is dropped and
        // the sync asked again at once from id 1 without it (as before WS-I §8.11), silent; nothing is notified twice.
        let gateway = FakeGateway(windowInQuery: windowInQuery)
        gateway.add(oldHistory())
        let marks = MemorySmsNoticeMarkStore()
        let run = AppRun(marks: marks, now: t0)
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
        let new = sms(3_001, from: senderB, at: t0 + 60_000)
        gateway.add([new])
        #expect(run.event(new) == [notice(3_001, from: senderB)])
        run.clock.now = t0 + 120_000
        run.disconnect()
        run.connect()
        let before = run.sent.count
        #expect(run.runSync(gateway).isEmpty)
        let cursor = run.cursorRequests(from: before)
        #expect(cursor.first?.minTimestampMs == t0 + 120_000 - historyWindow)
        if windowInQuery {
            #expect(cursor.count == 1)
            #expect(run.store.messages.keys.sorted() == [3_001])
            run.disconnect()
            run.connect()
            let from = run.sent.count
            #expect(run.runSync(gateway).isEmpty)
            #expect(run.cursorRequests(from: from).map(\.minTimestampMs) == [0])
            #expect(run.store.messages.keys.sorted() == [3_001])
        } else {
            #expect(cursor.count == SyncPacer().maxPagesPerSession) // the window's page, then the walk up to the cap
            #expect(cursor.dropFirst().allSatisfy { $0.minTimestampMs == 0 })
            #expect(run.store.messages.count > 900)
        }
        #expect(marks.mark?.syncedThrough == 3_001)
    }

    @Test func theSmsWindowStaysUntilACursorPageBringsARow() throws {
        // `SyncWindow` against the real client, with idealised answers.
        let run = AppRun(marks: MemorySmsNoticeMarkStore(), now: t0)
        run.connect()
        let window = t0 - historyWindow
        var r = run.windowedRequest(.sms)
        #expect(r.syncRequest.minTimestampMs == window && r.syncRequest.cursor.isEmpty) // no cursor yet
        #expect(run.answer(r, []).isEmpty) // empty: the client stores the cursor it got back (still at the start)
        #expect(run.client.cursors[.sms] != nil)
        r = run.windowedRequest(.sms)
        #expect(r.syncRequest.minTimestampMs == window) // kept: no page has brought a row
        #expect(run.answer(r, [sms(1, read: true, at: t0 - day)]).isEmpty)
        #expect(run.windowedRequest(.sms).syncRequest.minTimestampMs == 0) // the cursor moved past a row
        // CURSOR_INVALID: the client starts again from an empty cursor, with the window again.
        #expect(run.cursorInvalid(.sms).isEmpty)
        #expect(run.windowedRequest(.sms).syncRequest.minTimestampMs == window)
        // A relaunch (the window and the cursor are memory only): windowed.
        let relaunch = AppRun(marks: MemorySmsNoticeMarkStore(), now: t0)
        relaunch.connect()
        #expect(relaunch.windowedRequest(.sms).syncRequest.minTimestampMs == window)
        // An empty windowed page after an SMS inside the window was seen (here an event): the window is not applied in
        // the gateway's read; asked again at once without it. One seen outside the window (or none) changes nothing.
        let seen = AppRun(marks: MemorySmsNoticeMarkStore(), now: t0)
        seen.connect()
        #expect(seen.event(sms(7, read: true, at: window - 1)).isEmpty) // read, and outside the window
        #expect(seen.answer(seen.windowedRequest(.sms), []).isEmpty)
        #expect(seen.window.due.isEmpty)
        // Dated inside the window, long before this session, but it arrives after the session's first answer (its opening
        // is over): doubtful (RG18: a live SMS dated by a gateway clock behind, or the rest of a large backlog), notified at
        // once within `maxDoubtfulEventNotices`; listed.
        #expect(seen.event(sms(8, at: window + 1)) == [notice(8)])
        #expect(seen.store.messages[8] != nil)
        let armed = seen.windowedRequest(.sms)
        #expect(armed.syncRequest.minTimestampMs == window)
        #expect(seen.answer(armed, []).isEmpty)
        #expect(seen.window.due == [.sms])
        #expect(seen.windowedRequest(.sms).syncRequest.minTimestampMs == 0)
        #expect(seen.window.due.isEmpty)
        // A wall clock before 1970 + 90 days sends no window.
        let early = AppRun(marks: MemorySmsNoticeMarkStore(), now: historyWindow)
        early.connect()
        #expect(early.windowedRequest(.sms).syncRequest.minTimestampMs == 0)
    }

    @Test func theCallLogAndContactsKeepTheirWindowRule() throws {
        // Call log (checked against the gateway after merge 6c3e2c2, c13eb90): an empty cursor, or one that never moved, is
        // the recent-calls read, one page with has_more false and the cursor then at the call log's highest id, so an
        // all-old call log is never walked (`anAllOldCallLogGivesAnEmptyRecentPageAndKeepsTheCursor`, router test). Its
        // rule is therefore unchanged: the window only without a stored cursor, none after "Load older calls".
        let run = AppRun(marks: MemorySmsNoticeMarkStore(), now: t0)
        run.connect(features: [.smsSync, .smsEvents, .callLogSync, .contactsSync])
        let window = t0 - historyWindow
        let r = run.windowedRequest(.callLog)
        #expect(r.syncRequest.minTimestampMs == window)
        var p = SCv1_CallLogPage()
        p.nextCursor = Data("call-0".utf8)
        run.deliver(correlation: r.messageID) { $0.callLogPage = p }
        #expect(run.client.cursors[.callLog] == Data("call-0".utf8))
        #expect(run.windowedRequest(.callLog).syncRequest.minTimestampMs == 0)
        let everything = AppRun(marks: MemorySmsNoticeMarkStore(), now: t0)
        everything.connect(features: [.callLogSync, .contactsSync])
        everything.window.askEverything(.callLog)
        #expect(everything.windowedRequest(.callLog).syncRequest.minTimestampMs == 0)
        #expect(everything.windowedRequest(.contacts).syncRequest.minTimestampMs == 0)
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

    @Test(arguments: [false, true])
    func aRelaunchStillListsTheSmsInsideTheWindow(windowInQuery: Bool) {
        // 300 SMS about 400 days old and 20 from the last 10 days, a fresh pairing (silent: the mark ends at 320), then a
        // relaunch. The relaunched process has seen no SMS and its gap fetch finds nothing above the mark, so it asks for
        // the row at the mark once (one id, page size 1): never listed or notified, its date tells the sync window that
        // the newest row is inside it. A gateway built before merge 6c3e2c2 reads only the oldest rows for a windowed
        // request: its first one is not armed (sent before that row came back), the next session's is, comes back empty,
        // and the sync then pages from id 1 without the window: the recent SMS are listed by the second session, as before
        // WS-I §8.11. The fixed gateway lists them from the first windowed page, and no row is asked for alone.
        let gateway = FakeGateway(windowInQuery: windowInQuery)
        gateway.add((UInt64(1)...300).map { sms($0, read: true, at: t0 - 400 * day + $0 * 60_000) }
                    + (UInt64(301)...320).map { sms($0, read: $0 % 2 == 0, at: t0 - 10 * day + ($0 - 300) * 60_000) })
        let marks = MemorySmsNoticeMarkStore()
        let run = AppRun(marks: marks, now: t0)
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 320, floorMs: t0))
        let relaunch = AppRun(marks: marks, now: t0 + 60_000)
        var listedBy: Int?
        for session in 1...4 {
            relaunch.clock.now += 60_000
            relaunch.connect()
            #expect(relaunch.runSync(gateway).isEmpty)
            relaunch.disconnect()
            if listedBy == nil, (UInt64(301)...320).allSatisfy({ relaunch.store.messages[$0] != nil }) { listedBy = session }
        }
        #expect(listedBy == (windowInQuery ? 1 : 2))
        let alone = relaunch.sent.filter { $0.syncRequest.fetchIds.map { [$0.first, $0.last] } == [[320, 320]] }
        #expect(alone.count == (windowInQuery ? 0 : 1))
        #expect(alone.allSatisfy { $0.syncRequest.pageSize == 1 })
        #expect(relaunch.store.messages.count == (windowInQuery ? 20 : 320))
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 320, floorMs: t0))
    }

    @Test func aDeletedRowAtTheMarkIsFollowedByTheIdsJustBelowIt() {
        // Every SMS older than the window, paired (mark 300); the row at the mark is then deleted on the Android phone.
        // After a relaunch its one-id request comes back empty, so the same session asks the 50 ids up to the mark
        // (page size 50): rows 251...299, whose dates reach the sync window. Never listed or notified; once a row is seen
        // nothing more is asked. "Load older" still starts above the mark. With the 50 ids up to the mark all deleted
        // too, that range is asked once per session, never more (WS-I §8.13).
        let old = (UInt64(1)...300).map { sms($0, read: true, at: t0 - 200 * day + $0 * 60_000) }
        let gateway = FakeGateway(windowInQuery: true)
        gateway.add(old)
        let marks = MemorySmsNoticeMarkStore()
        let run = AppRun(marks: marks, now: t0)
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
        gateway.delete([300])
        let relaunch = AppRun(marks: marks, now: t0 + day)
        func asked(_ from: Int) -> [[[UInt64]]] {
            relaunch.sent[from...].filter { !$0.syncRequest.fetchIds.isEmpty && $0.syncRequest.fetchIds[0].last == 300 }
                .map { r in r.syncRequest.fetchIds.map { [$0.first, $0.last, UInt64(r.syncRequest.pageSize)] } }
        }
        for session in 1...3 {
            let from = relaunch.sent.count
            relaunch.connect()
            #expect(relaunch.runSync(gateway).isEmpty)
            // The gap fetch's page [301, 2^63 - 1] and the "Load older" ranges are not counted here.
            #expect(asked(from) == (session == 1 ? [[[300, 300, 1]], [[251, 300, 50]]] : []))
            relaunch.disconnect()
        }
        #expect(relaunch.store.messages.isEmpty)
        relaunch.connect()
        #expect(relaunch.runSync(gateway).isEmpty)
        let tap = relaunch.tapLoadOlder(gateway)
        #expect(tap.requests.map { $0.fetchIds.map { [$0.first, $0.last] } } == [[[251, 300]]])
        #expect(relaunch.store.messages.keys.sorted() == Array(251...299))
        // The 50 ids up to the mark all deleted: one request of them per session, never more.
        gateway.delete(Set(251...299))
        let bare = AppRun(marks: marks, now: t0 + 2 * day)
        for session in 1...3 {
            let from = bare.sent.count
            bare.connect()
            #expect(bare.runSync(gateway).isEmpty)
            let rows = bare.sent[from...].filter { !$0.syncRequest.fetchIds.isEmpty && $0.syncRequest.fetchIds[0].last == 300 }
                .map { $0.syncRequest.fetchIds.map { [$0.first, $0.last] } }
            #expect(rows == (session == 1 ? [[[300, 300]], [[251, 300]]] : [[[251, 300]]]))
            bare.disconnect()
        }
        #expect(bare.store.messages.isEmpty)
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 300, floorMs: t0))
    }

    @Test(arguments: [false, true])
    func aDeletedRowAtTheMarkStillLetsARelaunchListTheSmsInsideTheWindow(windowInQuery: Bool) {
        // 300 SMS about 400 days old and 20 from the last 10 days, paired (mark 320); then row 320 is deleted on the
        // Android phone and the iPhone app relaunched. On a gateway built before merge 6c3e2c2 the row at the mark comes
        // back empty, so the rows just below it are asked (never listed): their dates arm the next session's windowed
        // request and the recent SMS are listed by the second session, as when the row is there (before WS-I §8.13: in no
        // session, until a new SMS or a "Load older" tap). The fixed gateway lists them from its first windowed page and
        // asks nothing alone.
        let gateway = FakeGateway(windowInQuery: windowInQuery)
        gateway.add((UInt64(1)...300).map { sms($0, read: true, at: t0 - 400 * day + $0 * 60_000) }
                    + (UInt64(301)...320).map { sms($0, read: true, at: t0 - 10 * day + ($0 - 300) * 60_000) })
        let marks = MemorySmsNoticeMarkStore()
        let run = AppRun(marks: marks, now: t0)
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 320, floorMs: t0))
        gateway.delete([320])
        let relaunch = AppRun(marks: marks, now: t0 + 60_000)
        var listedBy: Int?
        for session in 1...8 {
            relaunch.clock.now += 60_000
            relaunch.connect()
            #expect(relaunch.runSync(gateway).isEmpty)
            relaunch.disconnect()
            if listedBy == nil, (UInt64(301)...319).allSatisfy({ relaunch.store.messages[$0] != nil }) { listedBy = session }
        }
        #expect(listedBy == (windowInQuery ? 1 : 2))
        let alone = relaunch.sent.filter { !$0.syncRequest.fetchIds.isEmpty && $0.syncRequest.fetchIds[0].last == 320 }
        #expect(alone.map { $0.syncRequest.fetchIds.map { [$0.first, $0.last] } } == (windowInQuery ? [] : [[[320, 320]], [[271, 320]]]))
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 320, floorMs: t0))
    }

    @Test(arguments: [false, true])
    func aNewPairingInTheSameProcessStartsAFreshSyncWindow(windowInQuery: Bool) {
        // Phone A holds 20 SMS from the last 5 days: paired and synced, listed. Then unpaired and, in the same process,
        // phone B paired, whose 3 000 SMS are all older than the window. The client forgot A's cursor with the pairing
        // (`forgetPairing`, PRIVACY_DATA_MAP RC3): none of B's requests carries it. B's sync runs as in a fresh process:
        // windowed requests only and none of B's old history listed (WS-I §8.11 (a)). Before WS-I §8.13 the window kept
        // A's dates: the first windowed request to B was armed by them, B's empty answer dropped the window and the sync
        // walked B's history. (Before the RC3 repair the client still sent A's cursor, which B refused.)
        let a = FakeGateway(windowInQuery: windowInQuery, epoch: 1)
        a.add((UInt64(1)...20).map { sms($0, read: true, at: t0 - 5 * day + $0 * 60_000) })
        let marks = MemorySmsNoticeMarkStore()
        let run = AppRun(marks: marks, now: t0)
        run.connect()
        #expect(run.runSync(a).isEmpty)
        #expect(run.store.messages.count == 20)
        run.disconnect()
        run.clear()
        #expect(marks.mark == nil)
        let b = FakeGateway(windowInQuery: windowInQuery, epoch: 2)
        b.add(oldHistory())
        let before = run.sent.count
        for i in UInt64(1)...3 {
            run.clock.now = t0 + i * 60_000
            run.connect()
            #expect(run.runSync(b).isEmpty)
            run.disconnect()
        }
        let cursor = run.cursorRequests(from: before)
        #expect(cursor.first?.cursor.isEmpty == true) // nothing of A's gateway reaches B
        #expect(cursor.allSatisfy { !$0.cursor.starts(with: Data("FG".utf8) + [1]) })
        #expect(cursor.count >= 3) // one windowed page per session
        #expect(cursor.allSatisfy { $0.minTimestampMs > 0 }) // no walk from id 1 without the window
        #expect(run.store.messages.isEmpty)
        #expect(marks.mark?.syncedThrough == 3_000)
    }

    @Test func aCursorInvalidIsAskedAgainAtOnce() {
        // The client's SMS cursor is refused (MESSAGES.md §5.3: the gateway cannot resume it, here a new epoch at the
        // gateway under the same pairing on this iPhone; a new pairing no longer sends the earlier cursor, RC3). The client
        // forgets it and the pacer is told the request was answered, so the sync is asked again at once from the start
        // (`PhoneCenter.observe`), in the same session: on a quiet link no later change of the client would come to send
        // it after the pacer's 15 s time-out (WS-I §8.13).
        let rows = (UInt64(1)...500).map { sms($0, read: true, at: t0 - 30 * day + $0 * 60_000) }
        let first = FakeGateway(windowInQuery: true, epoch: 1)
        first.add(rows)
        let run = AppRun(marks: MemorySmsNoticeMarkStore(), now: t0)
        run.connect()
        #expect(run.runSync(first).isEmpty)
        #expect(run.store.messages.count == 500)
        run.disconnect()
        let again = FakeGateway(windowInQuery: true, epoch: 2)
        again.add(rows)
        run.connect()
        let before = run.sent.count
        #expect(run.runSync(again).isEmpty)
        #expect(run.cursorRequests(from: before).count == 11) // the refused one, then 10 pages from the start
        #expect(run.store.messages.count == 500)
    }

    @Test(arguments: [false, true])
    func aGapPageAnsweredTwiceListsNoHistory(windowInQuery: Bool) throws {
        // Every SMS older than the window (300, about 200 days old). The gap fetch's first request goes unanswered for its
        // time-out and is asked again; both answers arrive (the first starts the search for the floor, the second comes
        // while the search runs, or after the gap fetch has ended). Neither lists that history (WS-I §8.13; before, the
        // other answer listed rows 1...50 and "Load older" started below them: "nothing older" with 51...300 never
        // listed). "Load older" starts at the mark and reaches every row, "nothing older" only at id 1.
        for lateAfterTheEnd in [false, true] {
            let gateway = FakeGateway(windowInQuery: windowInQuery)
            gateway.add((UInt64(1)...300).map { sms($0, read: $0 % 3 != 0, at: t0 - 200 * day + $0 * 60_000) })
            let marks = MemorySmsNoticeMarkStore()
            let run = AppRun(marks: marks, now: t0)
            run.connect()
            #expect(run.firstCursorPage(gateway).isEmpty) // empty: the mark is 0
            let p1 = try #require(run.gapRequest())
            run.clock.now += ConversationStore.gapFetchTimeoutMs
            let p2 = try #require(run.gapRequest())
            #expect(p2.messageID != p1.messageID && p2.syncRequest.fetchIds == p1.syncRequest.fetchIds)
            let (first, second) = lateAfterTheEnd ? (p2, p1) : (p1, p2)
            #expect(run.deliver(gateway.answer(first)).isEmpty) // history with more: the search starts
            if lateAfterTheEnd { #expect(run.runSync(gateway).isEmpty) } // the search and the gap fetch end
            #expect(run.deliver(gateway.answer(second)).isEmpty)
            #expect(run.store.messages.isEmpty)
            #expect(run.runSync(gateway).isEmpty)
            #expect(marks.mark == SmsNoticeMark(syncedThrough: 300, floorMs: t0))
            #expect(run.store.messages.isEmpty)
            let asked = tapUntilDone(run, gateway)
            #expect(asked.first == [[251, 300]] && asked.last == [[1, 50]])
            #expect(run.store.messages.count == 300)
            #expect(run.store.olderMessages(client: run.client) == .nothingOlder)
        }
    }

    @Test(arguments: [false, true])
    func aSecondAnswerAboveALowMarkListsNoHistory(windowInQuery: Bool) throws {
        // A relaunch with a stored mark (100) below 2 900 rows of history (a search cut short), and the gap page asked
        // twice: its second answer comes while the search runs. Nothing is listed; once the search has topped the
        // history "Load older" reaches all 3 000 rows (before WS-I §8.13: 101...150 listed, taps loaded 1...100, then
        // "nothing older" with 151...3000 never listed).
        let gateway = FakeGateway(windowInQuery: windowInQuery)
        gateway.add(oldHistory())
        let marks = MemorySmsNoticeMarkStore(SmsNoticeMark(syncedThrough: 100, floorMs: t0))
        let run = AppRun(marks: marks, now: t0 + day)
        run.connect()
        let p1 = try #require(run.gapRequest())
        run.clock.now += ConversationStore.gapFetchTimeoutMs
        let p2 = try #require(run.gapRequest())
        #expect(run.deliver(gateway.answer(p1)).isEmpty)
        #expect(run.deliver(gateway.answer(p2)).isEmpty)
        #expect(run.runSync(gateway).isEmpty)
        #expect(marks.mark?.syncedThrough == 3_000)
        #expect(run.store.messages.isEmpty)
        let asked = tapUntilDone(run, gateway, taps: 70)
        #expect(asked.first == [[2_951, 3_000]] && asked.count == 60)
        #expect(run.store.messages.count == 3_000)
        #expect(run.store.olderMessages(client: run.client) == .nothingOlder)
    }

    @Test(arguments: [(false, false), (true, false), (false, true), (true, true)])
    func aNewMessageDatedBelowTheFloorIsListedByTheGapFetchThatBringsIt(args: (Bool, Bool)) {
        // 3 000 read SMS about 400 days old and 20 from the last 10 days, a fresh pairing (silent, mark 3 020). The link
        // drops and an SMS arrives after the pairing, its event lost, dated below the floor: the Android clock 2 min
        // behind the iPhone's (it arrives 1 min after the pairing), or the iPhone's clock 1 h ahead at the pairing and set
        // right since (it arrives 10 min after). Silent by design (WS-I §8.2.1), and listed by the next session's gap
        // fetch: its last page (no `has_more`) lists its rows inside the window too, since no row lies above it (WS-I
        // §8.14). Before, on a gateway built before merge 6c3e2c2 it was listed only when the walk from id 1 reached it,
        // sessions later; the fixed gateway's cursor page lists it in that session either way.
        let (windowInQuery, iPhoneAhead) = args
        let gateway = FakeGateway(windowInQuery: windowInQuery)
        gateway.add((UInt64(1)...3_000).map { sms($0, read: true, at: t0 - 400 * day + $0 * 60_000) }
                    + (UInt64(3_001)...3_020).map { sms($0, read: true, at: t0 - 10 * day + ($0 - 3_000) * 60_000) })
        let marks = MemorySmsNoticeMarkStore()
        let pairedAt = iPhoneAhead ? t0 + 3_600_000 : t0
        let run = AppRun(marks: marks, now: pairedAt)
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 3_020, floorMs: pairedAt))
        run.disconnect()
        gateway.add([sms(3_021, from: senderB, at: iPhoneAhead ? t0 + 600_000 : t0 + 60_000 - 120_000)])
        run.clock.now = t0 + 900_000
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
        #expect(run.store.messages[3_021] != nil)
        // The floor ahead of the clock is pulled back at the end of that gap fetch; one behind it stays.
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 3_021, floorMs: iPhoneAhead ? t0 + 900_000 : t0))
        for _ in 0..<3 {
            run.disconnect()
            run.clock.now += 60_000
            run.connect()
            #expect(run.runSync(gateway).isEmpty)
        }
        #expect(run.store.messages[3_021] != nil)
    }

    @Test(arguments: [false, true])
    func aGapPageListsHistoryOnlyInsideTheWindowAndOnlyFromItsLastPage(windowInQuery: Bool) throws {
        // (1) 30 SMS about 200 days old: the windowed first page is empty (mark 0) and the gap fetch's only page (no
        // `has_more`) is history outside the window: not listed; "Load older" lists it from the mark down.
        let small = FakeGateway(windowInQuery: windowInQuery)
        small.add((UInt64(1)...30).map { sms($0, read: $0 % 3 != 0, at: t0 - 200 * day + $0 * 60_000) })
        let marks = MemorySmsNoticeMarkStore()
        let run = AppRun(marks: marks, now: t0)
        run.connect()
        #expect(run.runSync(small).isEmpty)
        #expect(run.store.messages.isEmpty)
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 30, floorMs: t0))
        #expect(tapUntilDone(run, small) == [[[1, 30]]])
        #expect(run.store.messages.count == 30)
        // (2) A relaunch with a stored mark (20) below 180 rows of history inside the window (a search cut short): the gap
        // page with more above it starts the search and lists none of its rows (WS-I §8.13 R3); the cursor sync lists
        // that history from the window's start, in order.
        let recent = FakeGateway(windowInQuery: windowInQuery)
        recent.add((UInt64(1)...200).map { sms($0, read: true, at: t0 - 30 * day + $0 * 60_000) })
        let lowMarks = MemorySmsNoticeMarkStore(SmsNoticeMark(syncedThrough: 20, floorMs: t0))
        let relaunch = AppRun(marks: lowMarks, now: t0 + day)
        relaunch.connect()
        let page = recent.answer(try #require(relaunch.gapRequest()))
        #expect(page.smsPage.hasMore_p && page.smsPage.messages.first?.id == 21)
        #expect(relaunch.deliver(page).isEmpty)
        #expect(relaunch.store.messages.isEmpty)
        #expect(relaunch.runSync(recent).isEmpty)
        #expect(relaunch.store.messages.keys.sorted() == Array(1...200))
        #expect(lowMarks.mark == SmsNoticeMark(syncedThrough: 200, floorMs: t0))
    }

    @Test(arguments: [false, true])
    func withEverySmsInsideTheWindowTheTapIsStillOfferedAtTheCap(windowInQuery: Bool) {
        // 2 520 SMS, all from the last 60 days: the cursor sync lists ids 1...1000 and stops at its session cap, and no row
        // is older than the oldest held ("nothing older"). The list still offers the tap at the cap (`offersTap`, as
        // `MessagesView` shows it), since it also lets the cursor sync go on (WS-I §8.13 R7, §8.14); before, the row read
        // "nothing older" without a button, and the newest 1 520 waited for the next session or a pull to refresh. The
        // same in the pairing process and after a relaunch; once the sync is through, no tap is offered.
        let gateway = FakeGateway(windowInQuery: windowInQuery)
        gateway.add((UInt64(1)...2_520).map { sms($0, read: true, at: t0 - 60 * day + $0 * 60_000) })
        let marks = MemorySmsNoticeMarkStore()
        for run in [AppRun(marks: marks, now: t0), AppRun(marks: marks, now: t0 + day)] {
            run.connect()
            #expect(run.runSync(gateway).isEmpty)
            #expect(run.store.messages.keys.sorted() == Array(1...1_000))
            #expect(run.store.olderMessages(client: run.client) == .nothingOlder)
            #expect(run.offersLoadOlder)
            #expect(run.loadMore(gateway).isEmpty)
            #expect(run.store.messages.keys.sorted() == Array(1...2_000))
            #expect(run.offersLoadOlder)
            #expect(run.loadMore(gateway).isEmpty)
            #expect(run.store.messages.count == 2_520)
            #expect(run.store.olderMessages(client: run.client) == .nothingOlder)
            #expect(!run.offersLoadOlder)
            run.disconnect()
        }
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 2_520, floorMs: t0))
    }

    @Test(arguments: [false, true])
    func aGapRequestInFlightAcrossACursorInvalidIsIgnored(refused: Bool) throws {
        // Pairing a phone whose 3 000 SMS are all older than the window: the gap fetch's first page is history and the
        // search for the floor starts. An SMS CURSOR_INVALID arrives while a probe is in flight: the mark is forgotten and
        // the probe's answer is ignored: its row (from the middle of that history) is not listed, and an error answering
        // it does not end the new gap fetch (WS-I §8.13; before, the row was listed and "Load older" later started below
        // it). The new first full sync and its gap fetch top the history again in this session, and "Load older" reaches
        // every row from the mark down to id 1.
        let gateway = FakeGateway(windowInQuery: true)
        gateway.add(oldHistory())
        let marks = MemorySmsNoticeMarkStore()
        let run = AppRun(marks: marks, now: t0)
        run.connect()
        #expect(run.firstCursorPage(gateway).isEmpty)
        #expect(run.deliver(gateway.answer(try #require(run.gapRequest()))).isEmpty) // history: the search starts
        let probe = try #require(run.gapRequest())
        #expect(probe.syncRequest.pageSize == 1)
        #expect(run.cursorInvalid(.sms).isEmpty)
        #expect(marks.mark == nil)
        if refused {
            var r = SCv1_ErrorReport()
            r.code = .storeUnavailable
            r.category = .command
            #expect(run.deliver(correlation: probe.messageID) { $0.error = r }.isEmpty)
        } else {
            let answer = gateway.answer(probe)
            #expect(answer.smsPage.messages.count == 1)
            #expect(run.deliver(answer).isEmpty)
        }
        #expect(run.store.messages.isEmpty)
        #expect(run.runSync(gateway).isEmpty)
        #expect(marks.mark?.syncedThrough == 3_000)
        #expect(run.store.messages.isEmpty)
        let asked = tapUntilDone(run, gateway, taps: 70)
        #expect(asked.first == [[2_951, 3_000]] && asked.count == 60)
        #expect(run.store.messages.count == 3_000)
        #expect(run.store.olderMessages(client: run.client) == .nothingOlder)
    }

    @Test func atTheCursorSyncsCapLoadOlderAlsoCarriesItOn() {
        // The fixed gateway, 500 SMS older than the window and 1 500 from the last 60 days. The cursor sync stops at the
        // session cap (20 pages: rows 501...1500), in the pairing process and again after each relaunch (it starts at the
        // window's oldest row), so the newest 500 are missing. A "Load older messages" tap also lifts that cap
        // (`PhoneCenter.loadMore`, as the button did before WS-I §8.11): the newer rows come with it, and the page below.
        let gateway = FakeGateway(windowInQuery: true)
        gateway.add((UInt64(1)...500).map { sms($0, read: true, at: t0 - 200 * day + $0 * 60_000) }
                    + (UInt64(501)...2_000).map { sms($0, read: true, at: t0 - 60 * day + ($0 - 500) * 60_000) })
        let marks = MemorySmsNoticeMarkStore()
        let run = AppRun(marks: marks, now: t0)
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
        #expect(run.store.messages.keys.sorted() == Array(501...1_500))
        #expect(run.loadMore(gateway).isEmpty)
        #expect(run.store.messages.keys.sorted() == Array(451...2_000))
        let relaunch = AppRun(marks: marks, now: t0 + day)
        relaunch.connect()
        #expect(relaunch.runSync(gateway).isEmpty)
        #expect(relaunch.store.messages.keys.sorted() == Array(501...1_500))
        #expect(relaunch.loadMore(gateway).isEmpty)
        #expect(relaunch.store.messages.keys.sorted() == Array(451...2_000))
        // Below the cap a tap only loads the page below.
        let from = relaunch.sent.count
        #expect(relaunch.loadMore(gateway).isEmpty)
        #expect(relaunch.cursorRequests(from: from).isEmpty)
        #expect(relaunch.store.messages.keys.sorted() == Array(401...2_000))
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 2_000, floorMs: t0))
    }

    @Test func anEarlierRequestsEmptyAnswerIsNotTakenForTheArmedOnes() throws {
        // The fixed gateway, 3 000 SMS older than the window, paired. In the next session a windowed request R1 is sent
        // before any SMS inside the window was seen (not armed) and read by the gateway before a new SMS arrives; the new
        // SMS's event is notified; the pacer's time-out sends R2, windowed and armed. R1's empty answer then arrives: it
        // is not R2's, so it proves nothing about the gateway's read (the window stays and nothing is asked again). The
        // link drops before R2's answer: the next session's windowed request brings the new row, not the old history.
        let gateway = FakeGateway(windowInQuery: true)
        gateway.add(oldHistory())
        let marks = MemorySmsNoticeMarkStore()
        let run = AppRun(marks: marks, now: t0)
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
        run.disconnect()
        run.clock.now = t0 + 60_000
        run.connect()
        #expect(run.deliver(gateway.answer(try #require(run.gapRequest()))).isEmpty) // nothing above the mark
        let r1 = run.windowedRequest(.sms)
        let r1Answer = gateway.answer(r1) // read before the new SMS
        let new = sms(3_001, from: senderB, at: t0 + 61_000)
        gateway.add([new])
        #expect(run.event(new) == [notice(3_001, from: senderB)])
        run.clock.now += 16_000
        let r2 = run.windowedRequest(.sms)
        #expect(r2.syncRequest.minTimestampMs == run.clock.now - historyWindow)
        #expect(r1Answer.smsPage.messages.isEmpty)
        #expect(run.deliver(r1Answer).isEmpty)
        #expect(run.window.due.isEmpty)
        run.disconnect() // R2's answer is lost
        run.connect()
        let before = run.sent.count
        #expect(run.runSync(gateway).isEmpty)
        #expect(run.cursorRequests(from: before).map(\.minTimestampMs) == [run.clock.now - historyWindow])
        #expect(run.store.messages.keys.sorted() == [3_001])
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 3_001, floorMs: t0))
    }
}

/// "Load older messages" (WS-C §4b's iPhone follow-up (b), WS-I §8.11): SMS older than the oldest one held, by explicit
/// fetch of an id range just below it, one page per tap; history, never notified; the cursor and the notice mark stay.
@Suite struct LoadOlderTests {
    private func ranges(_ r: SCv1_SyncRequest) -> [[UInt64]] { r.fetchIds.map { [$0.first, $0.last] } }

    /// A process whose cursor sync listed rows 301...400 (one sender, every third unread) at `floor0` (its first page:
    /// the mark at 400); the gateway holds 1...400.
    private func synced300(_ gateway: FakeGateway, marks: MemorySmsNoticeMarkStore) -> AppRun {
        gateway.add((UInt64(1)...400).map { sms($0, read: $0 % 3 != 0, at: floor0 - 1_000_000 + $0) })
        let run = AppRun(marks: marks, now: floor0)
        run.connect()
        #expect(run.syncPage(gateway.rows.filter { $0.id > 300 }).isEmpty)
        return run
    }

    @Test(arguments: [false, true])
    func eachTapListsThePageJustBelowTheOldestHeld(windowInQuery: Bool) throws {
        let gateway = FakeGateway(windowInQuery: windowInQuery)
        let marks = MemorySmsNoticeMarkStore()
        let run = synced300(gateway, marks: marks)
        let markBefore = try #require(marks.mark)
        #expect(markBefore.syncedThrough == 400)
        let cursor = run.client.cursors[.sms]
        #expect(run.store.olderMessages(client: run.client) == .available)
        let first = run.tapLoadOlder(gateway)
        #expect(first.requests.map(ranges) == [[[251, 300]]]) // one page per tap
        let r = try #require(first.requests.first)
        #expect(r.pageSize == 50 && r.cursor.isEmpty && r.minTimestampMs == 0 && r.dataset == .sms)
        #expect(first.notices.isEmpty) // history: unread ones too
        #expect(run.store.messages.keys.sorted() == Array(251...400))
        // Neither the cursor sync nor the notice mark moved.
        #expect(run.client.cursors[.sms] == cursor && !run.client.needsSync.contains(.sms))
        #expect(marks.mark == markBefore)
        var asked: [[[UInt64]]] = []
        for _ in 0..<5 {
            let tap = run.tapLoadOlder(gateway)
            #expect(tap.notices.isEmpty)
            asked += tap.requests.map(ranges)
        }
        #expect(asked == [[[201, 250]], [[151, 200]], [[101, 150]], [[51, 100]], [[1, 50]]])
        // Listed in order: the thread holds 1...400, oldest first.
        let thread = run.store.thread(PhoneFormat.matchKey(senderA))
        #expect(thread.map(\.id) == (UInt64(1)...400).map { "m\($0)" })
        // The oldest held is id 1: nothing older, and a tap asks nothing.
        #expect(run.store.olderMessages(client: run.client) == .nothingOlder)
        #expect(run.tapLoadOlder(gateway).requests.isEmpty)
        #expect(marks.mark == markBefore && run.client.cursors[.sms] == cursor)
    }

    @Test(arguments: [false, true])
    func anEmptyRangeWidensBelowItselfAndOnlyIdOneEndsTheSearch(windowInQuery: Bool) throws {
        // Held: 30000...30049. On the gateway also 1...20; everything between was deleted. One tap: four empty ranges,
        // each 8 times wider and just below the last, then one down to id 1 that brings 1...20.
        let gateway = FakeGateway(windowInQuery: windowInQuery)
        let held = (UInt64(30_000)...30_049).map { sms($0, read: true, at: floor0 - 100_000 + ($0 - 30_000)) }
        gateway.add((UInt64(1)...20).map { sms($0, read: true, at: floor0 - 400 * day + $0) } + held)
        let run = AppRun(marks: MemorySmsNoticeMarkStore(), now: floor0)
        run.connect()
        #expect(run.syncPage(held).isEmpty)
        let tap = run.tapLoadOlder(gateway)
        #expect(tap.requests.map(ranges) == [[[29_950, 29_999]], [[29_550, 29_949]], [[26_350, 29_549]], [[750, 26_349]],
                                             [[1, 749]]])
        #expect(tap.notices.isEmpty)
        #expect(run.store.messages.keys.sorted() == Array(1...20) + Array(30_000...30_049))
        #expect(run.store.olderMessages(client: run.client) == .nothingOlder)
        // Nothing below at all: at most `maxOlderWidenings` wider ranges, the last down to id 1, then nothing older.
        let far = FakeGateway(windowInQuery: windowInQuery)
        let top = (UInt64(10_000_000)...10_000_049).map { sms($0, read: true, at: floor0 - 1_000 + $0 % 1_000) }
        far.add(top)
        let alone = AppRun(marks: MemorySmsNoticeMarkStore(), now: floor0)
        alone.connect()
        #expect(alone.syncPage(top).isEmpty)
        let none = alone.tapLoadOlder(far)
        #expect(none.requests.count == ConversationStore.maxOlderWidenings + 1)
        #expect(none.requests.last.map(ranges)?.first?.first == 1)
        #expect(zip(none.requests, none.requests.dropFirst()).allSatisfy { $1.fetchIds[0].last + 1 == $0.fetchIds[0].first })
        #expect(alone.store.olderMessages(client: alone.client) == .nothingOlder)
        #expect(alone.tapLoadOlder(far).requests.isEmpty)
        // A CURSOR_INVALID of the SMS sync drops what was learnt about the gateway's ids: a tap asks again.
        #expect(alone.cursorInvalid(.sms).isEmpty)
        #expect(alone.store.olderMessages(client: alone.client) == .available)
        #expect(alone.tapLoadOlder(far).requests.first.map(ranges) == [[9_999_950, 9_999_999]])
    }

    @Test func aRangeTheGatewayCutShortIsFinishedByTheNextTap() throws {
        // The gateway stops a page before its byte budget (`has_more`): the rows up to the last one sent are listed and
        // the next tap asks the rest of that range first, so no row between is skipped.
        let run = AppRun(marks: MemorySmsNoticeMarkStore(), now: floor0)
        run.connect()
        #expect(run.syncPage((UInt64(101)...150).map { sms($0, read: true) }).isEmpty)
        let before = run.sent.count
        run.store.loadOlder(client: run.client)
        let cut = try #require(run.sent.last)
        #expect(run.sent.count == before + 1 && ranges(cut.syncRequest) == [[51, 100]])
        #expect(run.store.olderMessages(client: run.client) == .loading)
        #expect(run.answer(cut, (UInt64(51)...80).map { sms($0, read: true) }, more: true).isEmpty)
        #expect(run.store.olderMessages(client: run.client) == .available)
        run.store.fetchOlderIfDue(client: run.client)
        #expect(run.sent.count == before + 1) // one page per tap
        run.store.loadOlder(client: run.client)
        let rest = try #require(run.sent.last)
        #expect(ranges(rest.syncRequest) == [[81, 100]])
        #expect(run.answer(rest, (UInt64(81)...100).map { sms($0, read: true) }).isEmpty)
        run.store.loadOlder(client: run.client)
        #expect(ranges(try #require(run.sent.last).syncRequest) == [[1, 50]])
        #expect(run.store.messages.keys.sorted() == Array(51...150))
    }

    @Test func aMessageAboveTheMarkIsLeftForTheSyncToNotify() throws {
        // A relaunch: stored mark 100 (floor `floor0`). Messages 101...104 arrived after the floor, unread; their events
        // were lost. 105's event was delivered and notified: the only message held. "Load older" from 105 asks
        // [55, 104]: 55...100 (at or below the mark: history, unread ones too) are listed, never notified; 101...104 are
        // left for the gap fetch, which brings and notifies them, once. 105 arrived during this session (a live event).
        let gateway = FakeGateway(windowInQuery: true)
        let live = sms(105, at: floor0 + day)
        gateway.add((UInt64(1)...104).map { sms($0) } + [live])
        let marks = MemorySmsNoticeMarkStore(mark(100))
        let run = AppRun(marks: marks, now: floor0 + day)
        run.connect()
        #expect(run.event(live) == [notice(105)])
        let tap = run.tapLoadOlder(gateway)
        #expect(tap.requests.map(ranges) == [[[55, 104]]])
        #expect(tap.notices.isEmpty)
        #expect(run.store.messages.keys.sorted() == Array(55...100) + [105])
        #expect(marks.mark == SmsNoticeMark(syncedThrough: 100, floorMs: floor0,
                                            notified: [SmsNoticeMark.Notified(id: 105, timestampMs: floor0 + day)]))
        #expect(run.runSync(gateway) == [.messageSummary(count: 1, anchorID: 101), notice(102), notice(103), notice(104)])
        #expect(run.runSync(gateway).isEmpty)
        #expect(marks.mark?.syncedThrough == 105)
    }

    @Test func withoutAHeldSmsATapSaysSoAndAsksNothing() {
        // A relaunch with a stored mark, before its gap fetch has answered: the mark may be below history a search cut
        // short never reached, so it is no start for "Load older" yet (`anAllOldPhoneLoadsOlderMessagesFromTheMark`).
        let run = AppRun(marks: MemorySmsNoticeMarkStore(mark(10)), now: floor0 + day)
        run.connect()
        #expect(run.store.olderMessages(client: run.client) == .unknownOldest)
        let before = run.sent.count
        #expect(run.store.loadOlder(client: run.client) == .unknownOldest)
        run.store.fetchOlderIfDue(client: run.client)
        #expect(run.sent.count == before)
        // Not connected: nothing is asked either.
        #expect(run.syncPage([sms(11, read: true)]).isEmpty)
        run.disconnect()
        run.store.loadOlder(client: run.client)
        #expect(run.sent.count == before + 1) // the cursor page above only
    }

    @Test func aRequestWithoutAnswerEndsItsTapAndOnlyOneAnswerMovesWhatIsKnown() throws {
        // Held 1000...1049; the gateway also holds 1...20 (21...999 deleted). The first request gets no answer within the
        // time-out: the tap ends; a new tap asks the same range again. The late answer of the first (empty) widens that
        // tap; the second answer of the same range, arriving while the wider request is under way, is listed only.
        let gateway = FakeGateway(windowInQuery: true)
        let held = (UInt64(1_000)...1_049).map { sms($0, read: true) }
        gateway.add((UInt64(1)...20).map { sms($0, read: true) } + held)
        let run = AppRun(marks: MemorySmsNoticeMarkStore(), now: floor0)
        run.connect()
        #expect(run.syncPage(held).isEmpty)
        run.store.loadOlder(client: run.client)
        let lost = try #require(run.sent.last)
        #expect(ranges(lost.syncRequest) == [[950, 999]])
        #expect(run.store.olderMessages(client: run.client) == .loading)
        run.clock.now += ConversationStore.gapFetchTimeoutMs
        run.store.fetchOlderIfDue(client: run.client) // the tap ends
        #expect(run.store.olderMessages(client: run.client) == .available)
        run.store.loadOlder(client: run.client)
        let again = try #require(run.sent.last)
        #expect(again.messageID != lost.messageID && ranges(again.syncRequest) == [[950, 999]])
        #expect(run.deliver(gateway.answer(lost)).isEmpty) // empty: the tap widens
        run.store.fetchOlderIfDue(client: run.client)
        let wider = try #require(run.sent.last)
        #expect(ranges(wider.syncRequest) == [[550, 949]])
        let count = run.sent.count
        #expect(run.deliver(gateway.answer(again)).isEmpty) // the same range again: listed only
        run.store.fetchOlderIfDue(client: run.client)
        #expect(run.sent.count == count) // still waiting for the wider one, nothing asked twice
        #expect(run.store.olderMessages(client: run.client) == .loading)
        #expect(run.deliver(gateway.answer(wider)).isEmpty) // empty too
        run.store.fetchOlderIfDue(client: run.client)
        let last = try #require(run.sent.last)
        #expect(ranges(last.syncRequest) == [[1, 549]])
        #expect(run.deliver(gateway.answer(last)).isEmpty)
        #expect(run.store.messages.keys.sorted() == Array(1...20) + Array(1_000...1_049))
        // A request under way when the link drops dies with the session: a tap in the next session asks at once.
        let next = AppRun(marks: MemorySmsNoticeMarkStore(), now: floor0)
        next.connect()
        #expect(next.syncPage(held).isEmpty)
        next.store.loadOlder(client: next.client)
        let dropped = try #require(next.sent.last)
        next.disconnect()
        next.connect()
        let before = next.sent.count
        next.store.loadOlder(client: next.client)
        let resent = try #require(next.sent.last)
        #expect(next.sent.count == before + 1 && ranges(resent.syncRequest) == ranges(dropped.syncRequest))
    }

    @Test func unansweredRequestsAreBoundedPerSession() throws {
        // A gateway that does not answer: each tap times out and the next tap asks again, until `maxOlderUnanswered`
        // requests of the session wait for an answer; then a tap asks nothing until one is answered (or the session ends).
        let gateway = FakeGateway(windowInQuery: true)
        let held = (UInt64(1_000)...1_049).map { sms($0, read: true) }
        gateway.add(held)
        let run = AppRun(marks: MemorySmsNoticeMarkStore(), now: floor0)
        run.connect()
        #expect(run.syncPage(held).isEmpty)
        var waiting: [SCv1_Envelope] = []
        for _ in 0..<ConversationStore.maxOlderUnanswered {
            let before = run.sent.count
            #expect(run.store.loadOlder(client: run.client) == .loading)
            #expect(run.sent.count == before + 1)
            waiting.append(try #require(run.sent.last))
            run.clock.now += ConversationStore.gapFetchTimeoutMs
            run.store.fetchOlderIfDue(client: run.client) // the tap ends
        }
        #expect(waiting.allSatisfy { ranges($0.syncRequest) == [[950, 999]] })
        let before = run.sent.count
        #expect(run.store.olderMessages(client: run.client) == .loading)
        #expect(run.store.loadOlder(client: run.client) == .loading)
        run.store.fetchOlderIfDue(client: run.client)
        #expect(run.sent.count == before)
        // One answer (empty: nothing below 1000 on this gateway) frees a slot; the next tap asks just below that range.
        #expect(run.deliver(gateway.answer(waiting[0])).isEmpty)
        #expect(run.store.olderMessages(client: run.client) == .available)
        run.store.loadOlder(client: run.client)
        #expect(run.sent.count == before + 1)
        let next = try #require(run.sent.last)
        #expect(ranges(next.syncRequest) == [[900, 949]])
    }

    @Test func aRefusedRequestEndsItsTapAndTeachesNothing() throws {
        // The gateway answers a "Load older" request with an ErrorReport: the tap ends at once, nothing is learnt about
        // the ids below, and the next tap asks the same range again.
        let run = AppRun(marks: MemorySmsNoticeMarkStore(), now: floor0)
        run.connect()
        #expect(run.syncPage((UInt64(101)...150).map { sms($0, read: true) }).isEmpty)
        run.store.loadOlder(client: run.client)
        let refused = try #require(run.sent.last)
        #expect(ranges(refused.syncRequest) == [[51, 100]])
        #expect(run.store.olderMessages(client: run.client) == .loading)
        var r = SCv1_ErrorReport()
        r.code = .storeUnavailable
        r.category = .command
        #expect(run.deliver(correlation: refused.messageID) { $0.error = r }.isEmpty)
        #expect(run.store.olderMessages(client: run.client) == .available)
        let before = run.sent.count
        run.store.fetchOlderIfDue(client: run.client)
        #expect(run.sent.count == before) // the tap is over: nothing wider is asked
        run.store.loadOlder(client: run.client)
        let again = try #require(run.sent.last)
        #expect(again.messageID != refused.messageID)
        #expect(ranges(again.syncRequest) == [[51, 100]])
    }

    @Test func aFullListAsksNoOlderRow() throws {
        // The list keeps `maxMessages` at most (the oldest dropped first): an older row would be dropped again at once.
        let run = AppRun(marks: MemorySmsNoticeMarkStore(), now: floor0)
        run.connect()
        let n = UInt64(ConversationStore.maxMessages)
        #expect(run.syncPage((10_001...(10_000 + n - 1)).map { sms($0, read: true) }).isEmpty)
        // Room for one: the tap asks for one row, just below.
        run.store.loadOlder(client: run.client)
        let one = try #require(run.sent.last)
        #expect(one.syncRequest.pageSize == 1 && ranges(one.syncRequest) == [[10_000, 10_000]])
        #expect(run.answer(one, [sms(10_000, read: true)]).isEmpty)
        #expect(run.store.messages.count == ConversationStore.maxMessages)
        #expect(run.store.olderMessages(client: run.client) == .full)
        let before = run.sent.count
        #expect(run.store.loadOlder(client: run.client) == .full)
        #expect(run.sent.count == before)
    }

    @Test(arguments: [false, true])
    func anAllOldPhoneLoadsOlderMessagesFromTheMark(windowInQuery: Bool) throws {
        // Every SMS older than the window (300, about 200 days old, every third unread): the sync lists none of them (WS-I
        // §8.11 (a)) and no SMS is held. Once the gap fetch has shown the notice mark at the gateway's newest row, "Load
        // older" starts just above it: a page per tap, history, never notified; the mark and the cursor stay. The same
        // after a relaunch, once that process's gap fetch has found nothing above the mark.
        let t0 = base + 500 * day
        let gateway = FakeGateway(windowInQuery: windowInQuery)
        gateway.add((UInt64(1)...300).map { sms($0, read: $0 % 3 != 0, at: t0 - 200 * day + $0 * 60_000) })
        let marks = MemorySmsNoticeMarkStore()
        let run = AppRun(marks: marks, now: t0)
        run.connect()
        #expect(run.store.olderMessages(client: run.client) == .unknownOldest) // no first page yet
        #expect(run.runSync(gateway).isEmpty)
        #expect(run.store.messages.isEmpty)
        let markAfter = try #require(marks.mark)
        #expect(markAfter == SmsNoticeMark(syncedThrough: 300, floorMs: t0))
        let cursor = run.client.cursors[.sms]
        #expect(run.store.olderMessages(client: run.client) == .available)
        let first = run.tapLoadOlder(gateway)
        #expect(first.requests.map(ranges) == [[[251, 300]]])
        #expect(first.notices.isEmpty)
        #expect(run.store.messages.keys.sorted() == Array(251...300))
        #expect(tapUntilDone(run, gateway) == [[[201, 250]], [[151, 200]], [[101, 150]], [[51, 100]], [[1, 50]]])
        #expect(run.store.messages.count == 300)
        #expect(run.store.olderMessages(client: run.client) == .nothingOlder)
        #expect(marks.mark == markAfter && run.client.cursors[.sms] == cursor)
        let relaunch = AppRun(marks: marks, now: t0 + day)
        relaunch.connect()
        #expect(relaunch.store.olderMessages(client: relaunch.client) == .unknownOldest) // the gap fetch has not answered
        #expect(relaunch.runSync(gateway).isEmpty)
        #expect(relaunch.store.messages.isEmpty)
        #expect(relaunch.store.olderMessages(client: relaunch.client) == .available)
        let again = relaunch.tapLoadOlder(gateway)
        #expect(again.requests.map(ranges) == [[[251, 300]]] && again.notices.isEmpty)
        #expect(relaunch.store.messages.keys.sorted() == Array(251...300))
        #expect(marks.mark == markAfter)
    }

    @Test func aMarkBelowHistoryIsNoStartForLoadOlder() throws {
        // A relaunch after a search for the floor was cut short: the stored mark (100) is below 2 900 rows of history
        // older than the window. No SMS is held. Until the gap fetch's search has raised the mark to the newest row,
        // "Load older" cannot start from the mark (the rows above it would never be asked) and asks nothing.
        let t0 = base + 500 * day
        let gateway = FakeGateway(windowInQuery: true)
        gateway.add((UInt64(1)...3_000).map { sms($0, read: true, at: t0 - 400 * day + $0 * 60_000) })
        let marks = MemorySmsNoticeMarkStore(SmsNoticeMark(syncedThrough: 100, floorMs: t0))
        let run = AppRun(marks: marks, now: t0 + day)
        run.connect()
        #expect(run.deliver(gateway.answer(try #require(run.gapRequest()))).isEmpty) // history with more: the search
        #expect(run.store.olderMessages(client: run.client) == .unknownOldest)
        let before = run.sent.count
        #expect(run.store.loadOlder(client: run.client) == .unknownOldest)
        #expect(run.sent.count == before)
        #expect(run.runSync(gateway).isEmpty)
        #expect(marks.mark?.syncedThrough == 3_000)
        #expect(run.store.olderMessages(client: run.client) == .available)
        #expect(run.tapLoadOlder(gateway).requests.map(ranges) == [[[2_951, 3_000]]])
    }

    @Test func aGatewayWithoutSmsHasNothingOlder() {
        // No SMS on the gateway at all: the first page and the gap fetch from id 1 come back empty, so nothing is older.
        let gateway = FakeGateway(windowInQuery: true)
        let run = AppRun(marks: MemorySmsNoticeMarkStore(), now: floor0)
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
        #expect(run.store.olderMessages(client: run.client) == .nothingOlder)
        #expect(run.tapLoadOlder(gateway).requests.isEmpty)
    }

    @Test func aLateAnswerOfACutWiderRangeLeavesNoRowUnasked() throws {
        // Held 1000...1049; the gateway also holds 100...899 (900...999 deleted). A tap: [950, 999] is empty, the tap
        // widens to [550, 949] and that request goes unanswered for the time-out, which ends the tap. The next tap asks
        // [900, 949]. Then the late answer of [550, 949] arrives: 550...599 with `has_more`, the rest of that range unknown.
        // Its rows are not listed (they would put the oldest held below 600...899, never asked); the taps that follow
        // ask every row down to id 1, and no row is left out.
        let gateway = FakeGateway(windowInQuery: true)
        let held = (UInt64(1_000)...1_049).map { sms($0, read: true) }
        gateway.add((UInt64(100)...899).map { sms($0, read: true) } + held)
        let run = AppRun(marks: MemorySmsNoticeMarkStore(), now: floor0)
        run.connect()
        #expect(run.syncPage(held).isEmpty)
        run.store.loadOlder(client: run.client)
        let empty = try #require(run.sent.last)
        #expect(ranges(empty.syncRequest) == [[950, 999]])
        #expect(run.deliver(gateway.answer(empty)).isEmpty)
        run.store.fetchOlderIfDue(client: run.client)
        let wide = try #require(run.sent.last)
        #expect(ranges(wide.syncRequest) == [[550, 949]])
        run.clock.now += ConversationStore.gapFetchTimeoutMs
        run.store.fetchOlderIfDue(client: run.client) // the tap ends
        run.store.loadOlder(client: run.client)
        let next = try #require(run.sent.last)
        #expect(ranges(next.syncRequest) == [[900, 949]])
        let late = gateway.answer(wide)
        #expect(late.smsPage.hasMore_p && late.smsPage.messages.map(\.id) == Array(550...599))
        #expect(run.deliver(late).isEmpty)
        #expect(run.deliver(gateway.answer(next)).isEmpty)
        run.store.fetchOlderIfDue(client: run.client)
        let below = try #require(run.sent.last)
        #expect(run.deliver(gateway.answer(below)).isEmpty)
        _ = tapUntilDone(run, gateway)
        #expect(run.store.olderMessages(client: run.client) == .nothingOlder)
        #expect(run.store.messages.keys.sorted() == Array(100...899) + Array(1_000...1_049))
    }

    @Test func aCursorInvalidKeepsTheRestOfACutRange() throws {
        // Held 101...150; the gateway holds 1...150. A tap asks [51, 100] and the gateway stops at 80 with `has_more`. An
        // SMS CURSOR_INVALID then drops what was learnt about the ids below, but not the rest of that range: the next tap
        // asks [81, 100] first, and no row is left out.
        let run = AppRun(marks: MemorySmsNoticeMarkStore(), now: floor0)
        run.connect()
        let gateway = FakeGateway(windowInQuery: true)
        gateway.add((UInt64(1)...150).map { sms($0, read: true) })
        #expect(run.syncPage(gateway.rows.filter { $0.id > 100 }).isEmpty)
        run.store.loadOlder(client: run.client)
        let cut = try #require(run.sent.last)
        #expect(ranges(cut.syncRequest) == [[51, 100]])
        #expect(run.answer(cut, (UInt64(51)...80).map { sms($0, read: true) }, more: true).isEmpty)
        #expect(run.cursorInvalid(.sms).isEmpty)
        #expect(tapUntilDone(run, gateway) == [[[81, 100]], [[1, 50]]])
        #expect(run.store.messages.keys.sorted() == Array(1...150))
        #expect(run.store.olderMessages(client: run.client) == .nothingOlder)
        // Unpair or a new pairing (`clear()`) drops it with everything else: nothing is asked.
        let other = AppRun(marks: MemorySmsNoticeMarkStore(), now: floor0)
        other.connect()
        #expect(other.syncPage(gateway.rows.filter { $0.id > 100 }).isEmpty)
        other.store.loadOlder(client: other.client)
        #expect(other.answer(try #require(other.sent.last), (UInt64(51)...80).map { sms($0, read: true) }, more: true).isEmpty)
        other.store.clear()
        #expect(other.store.olderMessages(client: other.client) == .unknownOldest)
        #expect(other.tapLoadOlder(gateway).requests.isEmpty)
    }

    @Test func aCursorInvalidForgetsWhereHistoryEnds() {
        // Every SMS older than the window, paired: "Load older" can start above the mark. An SMS CURSOR_INVALID forgets the
        // mark; the new first full sync's empty first page sets a new one at 0, below that history. Until the new gap
        // fetch has found where history ends, nothing is asked (it is not "nothing older"); then it starts above the mark.
        let t0 = base + 500 * day
        let gateway = FakeGateway(windowInQuery: true)
        gateway.add((UInt64(1)...300).map { sms($0, read: true, at: t0 - 200 * day + $0 * 60_000) })
        let run = AppRun(marks: MemorySmsNoticeMarkStore(), now: t0)
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
        #expect(run.store.olderMessages(client: run.client) == .available)
        #expect(run.cursorInvalid(.sms).isEmpty)
        #expect(run.store.olderMessages(client: run.client) == .unknownOldest)
        #expect(run.firstCursorPage(gateway).isEmpty) // empty: the new mark is 0
        #expect(run.store.olderMessages(client: run.client) == .unknownOldest)
        #expect(run.runSync(gateway).isEmpty)
        #expect(run.store.olderMessages(client: run.client) == .available)
        #expect(run.tapLoadOlder(gateway).requests.map(ranges) == [[[251, 300]]])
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

/// RG18 (PRIVACY_DATA_MAP): when a session becomes active the gateway pushes every SMS its observer has not reported
/// yet as `sms_event` RECEIVED; after a long time out of range or at a new pairing that is a backlog of messages
/// received while no session ran. An event that arrives in the session's opening (before its first sync answer) dated
/// before its live floor (`liveEventGraceMs` before the session's start, never before the pairing), and every event in
/// the pairing session's opening, is listed but not notified by itself: the sync's recovery decides, as for a message
/// whose event was lost (above the mark, unread, at or after the floor; the newest three each and one summary per
/// session). After the opening an event dated at or after the floor is live. Where arrival and date disagree (clock
/// skew, a short link drop, the rest of a large backlog) the event is notified at once, at most three per session.
@Suite struct BacklogEventNoticeTests {
    @Test(arguments: [false, true])
    func aNewPairingsFirstSessionNotifiesNoneOfTheGatewaysBacklog(windowInQuery: Bool) {
        // The RG18 example: the gateway was unpaired for a week and received 150 SMS (unread, inbox), then is paired to
        // this iPhone. Its first authorized session pushes all 150 as events.
        let t0 = base + 30 * day // the pairing session
        let gateway = FakeGateway(windowInQuery: windowInQuery)
        let backlog = (UInt64(1)...150).map { sms($0, at: t0 - 7 * day + $0 * 60_000) }
        gateway.add(backlog)
        let run = AppRun(marks: MemorySmsNoticeMarkStore(), now: t0)
        run.connect()
        var notices: [PhoneNotice] = []
        for m in backlog { notices += run.event(m) }
        #expect(notices.isEmpty)
        #expect(run.store.messages.count == 150) // listed
        // The first full sync and the gap fetch: history, older than the floor.
        #expect(run.runSync(gateway).isEmpty)
        // A live SMS of this session still gets its notice at once, and only once.
        run.clock.now += 1_000
        let live = sms(151, from: senderB, at: run.clock.now)
        gateway.add([live])
        #expect(run.event(live) == [notice(151, from: senderB)])
        #expect(run.runSync(gateway).isEmpty)
    }

    @Test(arguments: [false, true])
    func aLongAbsencesBacklogIsOneRecoveryAndALiveSmsIsNotifiedAtOnce(windowInQuery: Bool) {
        // A pairing in sync (mark 10, floor `floor0`), then out of range for a day while 150 SMS arrive (after the floor,
        // unread). At the next session the gateway pushes them all as events, before the sync's answers.
        let gateway = FakeGateway(windowInQuery: windowInQuery)
        gateway.add((1...10).map { sms($0) })
        let marks = MemorySmsNoticeMarkStore()
        let run = AppRun(marks: marks)
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
        #expect(marks.mark == mark(10))
        run.disconnect()
        let absent = (UInt64(11)...160).map { sms($0, at: floor0 + $0 * 60_000) }
        gateway.add(absent)
        run.clock.now = floor0 + day
        run.connect()
        var notices: [PhoneNotice] = []
        for m in absent.prefix(100) { notices += run.event(m) }
        #expect(notices.isEmpty)
        // A live SMS in the middle of the burst: notified at once.
        let live = sms(161, from: senderB, at: run.clock.now)
        gateway.add([live])
        #expect(run.event(live) == [notice(161, from: senderB)])
        for m in absent.dropFirst(100) { notices += run.event(m) }
        #expect(notices.isEmpty)
        #expect(run.store.messages.count == 161) // all listed
        // The session's sync brings them back: one recovery, the newest three each and one summary; 161 not again.
        #expect(run.runSync(gateway) == [.messageSummary(count: 147, anchorID: 11), notice(158), notice(159), notice(160)])
        #expect(run.runSync(gateway).isEmpty)
        #expect(marks.mark == mark(161))
        // A relaunch notifies none of them again.
        let relaunch = AppRun(marks: marks, now: floor0 + day + 60_000)
        relaunch.connect()
        #expect(relaunch.runSync(gateway).isEmpty)
    }

    @Test func anEventJustBeforeTheSessionIsNotifiedButNothingInThePairingSessionsOpeningIs() {
        // A link drop of a few seconds (B3, B5, B6): an SMS received meanwhile comes as an event at the next session's
        // start (its opening). Dated within `liveEventGraceMs` of that start it is notified at once (doubtful: within
        // `maxDoubtfulEventNotices`); earlier, it is backlog.
        let marks = MemorySmsNoticeMarkStore()
        let run = synced(marks)
        run.disconnect()
        run.clock.now = floor0 + day
        run.connect()
        let start = run.clock.now
        let justBefore = sms(11, at: start - ConversationStore.liveEventGraceMs)
        let earlier = sms(12, at: start - ConversationStore.liveEventGraceMs - 1)
        let readMeanwhile = sms(13, at: start - ConversationStore.liveEventGraceMs - 1)
        #expect(run.event(justBefore) == [notice(11)])
        #expect(run.event(earlier).isEmpty)
        #expect(run.event(readMeanwhile).isEmpty)
        // The page brings them back: 12 recovered, 11 not again, 13 read on the Android phone meanwhile: silent.
        var read = readMeanwhile
        read.read = true
        #expect(run.syncPage([justBefore, earlier, read]) == [notice(12)])
        #expect(marks.mark == mark(13))
        // The pairing session (no mark from before it): what the gateway pushes in the session's opening is what it held
        // before the pairing, whatever the date (a gateway clock ahead dates it at or after the start): listed, never
        // notified, by its event or by the first full sync.
        let fresh = AppRun(marks: MemorySmsNoticeMarkStore(), now: floor0)
        fresh.connect()
        #expect(fresh.event(sms(1, at: floor0 - 1)).isEmpty)
        #expect(fresh.event(sms(2, at: floor0)).isEmpty)
        #expect(fresh.syncPage([sms(1, at: floor0 - 1), sms(2, at: floor0)]).isEmpty) // its first full sync: silent
        // After that first answer an event was received during the session: dated at or after its start, live; dated
        // before it (a gateway clock behind this iPhone's), doubtful: notified at once too. The sync adds nothing.
        fresh.clock.now += 1_000
        #expect(fresh.event(sms(3, at: floor0 + 1_000)) == [notice(3)])
        #expect(fresh.event(sms(4, at: floor0 - 60_000)) == [notice(4)])
        #expect(fresh.syncPage([sms(3, at: floor0 + 1_000), sms(4, at: floor0 - 60_000)]).isEmpty)
        // A session a minute after the pairing's: the grace never reaches before the pairing (its floor). In the opening,
        // an SMS dated just before the pairing is its history: backlog, and the recovery keeps it silent; one received
        // during the link drop, after the pairing, is notified at once.
        fresh.disconnect()
        fresh.clock.now = floor0 + 60_000
        fresh.connect()
        #expect(fresh.event(sms(5, at: floor0 - 10_000)).isEmpty)
        #expect(fresh.event(sms(6, at: floor0 + 40_000)) == [notice(6)])
        #expect(fresh.syncPage([sms(5, at: floor0 - 10_000), sms(6, at: floor0 + 40_000)]).isEmpty)
    }

    @Test func aBacklogEventIsNotifiedOnceByTheNextProcessWhenNoPageCameFirst() throws {
        let marks = MemorySmsNoticeMarkStore()
        let run = synced(marks)
        run.disconnect()
        run.clock.now = floor0 + day
        run.connect()
        #expect(run.event(sms(11)).isEmpty) // backlog: listed
        #expect(run.store.messages[11] != nil)
        #expect(marks.mark == mark(10)) // not remembered as notified
        // iOS ends the process before any page; the next process's gap fetch brings it: notified once.
        let second = AppRun(marks: marks, now: floor0 + day + 60_000)
        second.connect()
        let gap = try #require(second.gapRequest())
        #expect(second.answer(gap, [sms(11)]) == [notice(11)])
        #expect(second.event(sms(11)).isEmpty)
        #expect(marks.mark == mark(11))
    }

    // Wall clocks are never assumed in sync (MESSAGES.md): the gateway dates an SMS by its own clock. Which events are
    // backlog is decided by when they arrive on this iPhone too (the session's opening: before its first sync answer),
    // so a skew of more than `liveEventGraceMs` neither holds back a live SMS nor lets a backlog through one by one.

    @Test(arguments: [false, true])
    func aLiveSmsIsNotifiedAtOnceWhenTheGatewayClockIsBehind(windowInQuery: Bool) {
        // The gateway's clock 4 minutes behind this iPhone's. A pairing in sync (mark 10); a session a day later whose
        // sync has answered (its opening is over). An SMS arrives 60 s into the session, dated by the gateway 3 minutes
        // before the session began: notified at once, and never again (not by this session's sync, not by the next).
        let gateway = FakeGateway(windowInQuery: windowInQuery)
        gateway.add((1...10).map { sms($0) })
        let marks = MemorySmsNoticeMarkStore()
        let run = AppRun(marks: marks)
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
        run.disconnect()
        run.clock.now = floor0 + day
        run.connect()
        let start = run.clock.now
        #expect(run.runSync(gateway).isEmpty)
        run.clock.now = start + 60_000
        let live = sms(11, from: senderB, at: run.clock.now - 4 * 60_000)
        gateway.add([live])
        #expect(run.event(live) == [notice(11, from: senderB)])
        #expect(run.runSync(gateway).isEmpty)
        run.disconnect()
        run.clock.now += 3_600_000
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
        #expect(marks.mark?.syncedThrough == 11)
    }

    @Test func aLiveSmsInThePairingSessionIsNotifiedWhenTheGatewayClockIsBehind() {
        // A fresh pairing whose first full sync (silent) has answered: the session's opening is over. Two SMS then arrive,
        // dated by a gateway clock behind this iPhone's: 30 s behind, 10 s after the start; 2 minutes behind, 30 s after
        // it (both dated before the pairing by this iPhone's clock). Each is notified at once, and never again.
        let t0 = base + 30 * day
        let gateway = FakeGateway(windowInQuery: true)
        gateway.add((UInt64(1)...5).map { sms($0, at: t0 - day + $0 * 60_000) })
        let run = AppRun(marks: MemorySmsNoticeMarkStore(), now: t0)
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
        run.clock.now = t0 + 10_000
        let a = sms(6, from: senderB, at: run.clock.now - 30_000)
        gateway.add([a])
        #expect(run.event(a) == [notice(6, from: senderB)])
        run.clock.now = t0 + 30_000
        let b = sms(7, at: run.clock.now - 120_000)
        gateway.add([b])
        #expect(run.event(b) == [notice(7)])
        #expect(run.runSync(gateway).isEmpty)
        run.disconnect()
        run.clock.now = t0 + 3_600_000
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
    }

    @Test func aBacklogDatedAheadByTheGatewayClockIsNotNotifiedOneByOne() {
        // The gateway's clock 10 minutes ahead of this iPhone's: SMS it received in the 10 minutes before a session are
        // dated after that session began. (a) A new pairing's first session: 20 such SMS pushed at its start (the opening)
        // are listed, none notified; the first full sync is silent.
        let t0 = base + 30 * day
        let ahead: UInt64 = 10 * 60_000
        let fresh = FakeGateway(windowInQuery: true)
        let pushed = (UInt64(1)...20).map { sms($0, at: t0 - ahead + $0 * 30_000 + ahead) }
        fresh.add(pushed)
        let pairing = AppRun(marks: MemorySmsNoticeMarkStore(), now: t0)
        pairing.connect()
        var notices: [PhoneNotice] = []
        for m in pushed { notices += pairing.event(m) }
        #expect(notices.isEmpty)
        #expect(pairing.store.messages.count == 20)
        #expect(pairing.runSync(fresh).isEmpty)
        // (b) A pairing in sync (mark 10), then a day away while 150 SMS arrive, one every 30 s up to the session's start.
        // The newest 24 are dated at or after `liveFrom` (received in the last 12 minutes, dated 10 minutes ahead). In the
        // opening they are doubtful: the first `maxDoubtfulEventNotices` are notified at once, the rest is backlog. The
        // sync's recovery then posts its newest three and one summary.
        let gateway = FakeGateway(windowInQuery: true)
        gateway.add((1...10).map { sms($0) })
        let marks = MemorySmsNoticeMarkStore()
        let run = AppRun(marks: marks)
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
        run.disconnect()
        let start = floor0 + day
        let away = (UInt64(11)...160).map { sms($0, at: start - (161 - $0) * 30_000 + ahead) }
        gateway.add(away)
        run.clock.now = start
        run.connect()
        notices = []
        for m in away { notices += run.event(m) }
        #expect(ConversationStore.maxDoubtfulEventNotices == 3)
        #expect(notices == [notice(137), notice(138), notice(139)])
        #expect(run.runSync(gateway) == [.messageSummary(count: 144, anchorID: 11), notice(158), notice(159), notice(160)])
        #expect(run.runSync(gateway).isEmpty)
        #expect(marks.mark?.syncedThrough == 160)
    }

    @Test func eventsDatedBeforeTheSessionAfterItsOpeningAreBounded() {
        // A session whose sync gives no answer within `openingMaxMs` (its opening is over), then 50 events dated while
        // the iPhone was away: the rest of a backlog the gateway pushes later (over 200 rows at the session's start), or
        // live SMS dated by a gateway clock far behind. The first `maxDoubtfulEventNotices` are notified at once; the
        // others are backlog, for the recovery's bound. A live SMS dated in the session is still notified at once.
        let gateway = FakeGateway(windowInQuery: true)
        gateway.add((1...10).map { sms($0) })
        let marks = MemorySmsNoticeMarkStore()
        let run = AppRun(marks: marks)
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
        run.disconnect()
        let rest = (UInt64(11)...60).map { sms($0, at: floor0 + $0 * 60_000) }
        gateway.add(rest)
        run.clock.now = floor0 + day
        run.connect()
        run.clock.now += ConversationStore.openingMaxMs - 1
        #expect(run.event(rest[0]).isEmpty) // still in the opening: backlog
        run.clock.now += 1
        var notices: [PhoneNotice] = []
        for m in rest.dropFirst() { notices += run.event(m) }
        #expect(notices == [notice(12), notice(13), notice(14)])
        let live = sms(61, from: senderB, at: run.clock.now)
        gateway.add([live])
        #expect(run.event(live) == [notice(61, from: senderB)])
        #expect(run.runSync(gateway) == [.messageSummary(count: 44, anchorID: 11), notice(58), notice(59), notice(60)])
        #expect(run.runSync(gateway).isEmpty)
        #expect(marks.mark?.syncedThrough == 61)
    }

    @Test func liveSmsBeyondTheDoubtfulCapInThePairingSessionAreCountedNotLost() {
        // The gateway's clock 10 minutes behind this iPhone's. A new pairing's first full sync has answered (the opening
        // is over); five SMS then arrive, one a minute, each event delivered, each dated before the session began and
        // before the pairing's floor: doubtful. The first `maxDoubtfulEventNotices` are notified at once; the recovery's
        // floor would never take the other two, so they are counted in the session's summary at once (posted again with
        // the new count under one identifier). Nothing is notified again: not by the sync, a pull to refresh, the next
        // session or a relaunch.
        let t0 = base + 30 * day
        let gateway = FakeGateway(windowInQuery: true)
        gateway.add((UInt64(1)...5).map { sms($0, at: t0 - day + $0 * 60_000) })
        let marks = MemorySmsNoticeMarkStore()
        let run = AppRun(marks: marks, now: t0)
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
        let behind: UInt64 = 10 * 60_000
        var atOnce: [PhoneNotice] = []
        for (i, id) in (UInt64(6)...10).enumerated() {
            run.clock.now = t0 + UInt64(i + 1) * 60_000
            let m = sms(id, from: senderB, at: run.clock.now - behind)
            gateway.add([m])
            atOnce += run.event(m)
        }
        #expect(atOnce == [notice(6, from: senderB), notice(7, from: senderB), notice(8, from: senderB),
                           .messageSummary(count: 1, anchorID: 9), .messageSummary(count: 2, anchorID: 9)])
        #expect(Set(atOnce.map(\.identifier)).count == ConversationStore.maxDoubtfulEventNotices + 1)
        var later = run.runSync(gateway)
        _ = run.client.requestSync(.sms) // pull to refresh
        if let r = run.sent.last { later += run.deliver(gateway.answer(r)) }
        run.disconnect()
        run.clock.now = t0 + 3_600_000
        run.connect()
        later += run.runSync(gateway)
        let relaunch = AppRun(marks: marks, now: t0 + 2 * 3_600_000)
        relaunch.connect()
        later += relaunch.runSync(gateway)
        #expect(later.isEmpty)
        #expect(marks.mark?.syncedThrough == 10)
    }

    @Test func liveSmsBeyondTheDoubtfulCapShortlyAfterThePairingAreCountedNotLost() {
        // The same clock lag in the pairing's second session, 3 minutes after it (a short link drop), its opening over:
        // the two events beyond the cap are dated before the floor too. Far from the pairing they would be dated after
        // it and left to the recovery (`eventsDatedBeforeTheSessionAfterItsOpeningAreBounded`).
        let t0 = base + 30 * day
        let gateway = FakeGateway(windowInQuery: true)
        gateway.add((UInt64(1)...5).map { sms($0, at: t0 - day + $0 * 60_000) })
        let marks = MemorySmsNoticeMarkStore()
        let run = AppRun(marks: marks, now: t0)
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
        run.disconnect()
        run.clock.now = t0 + 3 * 60_000
        run.connect()
        #expect(run.runSync(gateway).isEmpty) // the opening is over
        var atOnce: [PhoneNotice] = []
        for (i, id) in (UInt64(6)...10).enumerated() {
            run.clock.now = t0 + UInt64(4 + i) * 60_000
            let m = sms(id, from: senderB, at: run.clock.now - 10 * 60_000)
            gateway.add([m])
            atOnce += run.event(m)
        }
        #expect(atOnce == [notice(6, from: senderB), notice(7, from: senderB), notice(8, from: senderB),
                           .messageSummary(count: 1, anchorID: 9), .messageSummary(count: 2, anchorID: 9)])
        run.disconnect()
        run.clock.now = t0 + 3_600_000
        run.connect()
        #expect(run.runSync(gateway).isEmpty)
    }

    @Test func aBigBacklogGetsOneRecoveryBoundPerSession() {
        // MESSAGES.md §5.3: at most `maxRecoveredNotices` notices and one summary per session. 650 SMS (unread, after the
        // floor) arrive above mark 10 while the iPhone is away; at the next session (with or without their events first)
        // the gap fetch stops at its page cap (rows 11...510) and posts its newest three and a summary; the cursor sync
        // then brings 511...660, which only add to that summary: posted again under the same identifier with the new
        // count, so Notification Center holds three messages and one summary.
        for withEvents in [false, true] {
            let gateway = FakeGateway(windowInQuery: true)
            gateway.add((1...10).map { sms($0) })
            let marks = MemorySmsNoticeMarkStore()
            let run = AppRun(marks: marks)
            run.connect()
            #expect(run.runSync(gateway).isEmpty)
            run.disconnect()
            let away = (UInt64(11)...660).map { sms($0, at: floor0 + $0 * 60_000) }
            gateway.add(away)
            run.clock.now = floor0 + 30 * day
            run.connect()
            if withEvents {
                var pushed: [PhoneNotice] = []
                for m in away.prefix(200) { pushed += run.event(m) }
                #expect(pushed.isEmpty)
            }
            let notices = run.runSync(gateway)
            #expect(ConversationStore.maxGapPagesPerSession * 50 < away.count)
            #expect(notices == [.messageSummary(count: 497, anchorID: 11), notice(508), notice(509), notice(510),
                                .messageSummary(count: 647, anchorID: 11)])
            #expect(Set(notices.map(\.identifier)).count == ConversationStore.maxRecoveredNotices + 1)
            #expect(marks.mark?.syncedThrough == 660)
            // The next session: a new bound, and nothing of these again.
            run.disconnect()
            run.clock.now += day
            run.connect()
            #expect(run.runSync(gateway).isEmpty)
        }
    }

    @Test func withoutAClientEachRecoveryKeepsItsOwnBound() {
        // The store's API without a client (store tests) knows no session: each recovery is bounded by itself (the
        // newest `maxRecoveredNotices`, one summary for the others), which also bounds what a waiting recovery holds.
        let marks = MemorySmsNoticeMarkStore(mark(10))
        let store = ConversationStore(noticeMarks: marks, nowMs: { floor0 + day })
        func page(_ ms: [SCv1_SmsMessage]) -> SCv1_Envelope {
            var p = SCv1_SmsPage()
            p.messages = ms
            var e = SCv1_Envelope()
            e.smsPage = p
            return e
        }
        #expect(store.observe(page((11...17).map { sms($0) }), authenticated: true, answers: .sms)
                == [.messageSummary(count: 4, anchorID: 11), notice(15), notice(16), notice(17)])
        #expect(store.observe(page((18...22).map { sms($0) }), authenticated: true, answers: .sms)
                == [.messageSummary(count: 2, anchorID: 18), notice(20), notice(21), notice(22)])
        #expect(marks.mark?.syncedThrough == 22)
    }
}
