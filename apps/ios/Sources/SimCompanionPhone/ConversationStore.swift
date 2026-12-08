// The iPhone's view of the gateway's SMS and call log (WS-I): built from `sms_page`, `sms_event`, `call_log_page` and
// `missed_call` bodies received over the authenticated link, plus the messages sent from this iPhone that the
// gateway has not listed yet. In memory only (PRIVACY: lost when the app ends; never logged; cleared on unpair), except
// the SMS notice mark (`SmsNoticeMark`: gateway ids and times, no content), which outlives the process so that a message
// recovered after a relaunch is still notified, and NF-3's read marks (`ReadState`, `ReadMarks`: gateway ids only), so
// that a text read on this iPhone stays read and a missed call not seen stays counted after a relaunch.

import Foundation
import SimCompanionCommands
import SimCompanionProtocol

/// Something the user is told about with a local notification. Built only from data of an authenticated session.
public enum PhoneNotice: Equatable, Sendable {
    /// A received SMS (gateway id, sender address, text): from its `sms_event`, or recovered by a page.
    case message(id: UInt64, address: String, body: String)
    /// More received SMS recovered than get a notice each (`ConversationStore.maxRecoveredNotices` per session): how many
    /// others, one per session ([anchorID]: the lowest gateway id of the session's first recovery that had more). A later
    /// recovery of the same session posts it again, same identifier, with the session's new total. It also counts the
    /// session's doubtful events beyond `maxDoubtfulEventNotices` that the recovery cannot take (dated before the
    /// floor); the first such one names it when no recovery did before. No number, no text.
    case messageSummary(count: Int, anchorID: UInt64)
    /// An incoming call that ended unanswered (call ref; number empty unless presentation is ALLOWED).
    case missedCall(ref: Data, number: String)

    /// The notification's identifier: ids only, never a number or a text.
    public var identifier: String {
        switch self {
        case .message(let id, _, _): return "sms-\(id)"
        case .messageSummary(_, let anchorID): return "sms-more-\(anchorID)"
        case .missedCall(let ref, _): return "missed-" + ref.prefix(6).map { String(format: "%02x", $0) }.joined()
        }
    }
}

/// What "Load older messages" (the messages list's last row) can do now (`ConversationStore.olderMessages`).
public enum OlderMessages: Equatable, Sendable {
    /// A tap asks for the page of SMS just below the oldest one held.
    case available
    /// A request of the last tap is under way.
    case loading
    /// No SMS is held and the gap fetch has not yet found the notice mark at the gateway's newest row (no first page yet,
    /// its answer not in yet, or its search for the floor under way): nothing can be asked (a tap does nothing).
    case unknownOldest
    /// The gateway holds no SMS below the oldest one held.
    case nothingOlder
    /// The list holds `ConversationStore.maxMessages`: an older row would be dropped again at once.
    case full

    /// Whether the messages list offers the "Load older messages" tap (`PhoneCenter.loadMore(.sms)`): when a page below
    /// the oldest held can be asked, and whenever the cursor sync has reached its session cap ([syncCapped]:
    /// `SyncPacer.reachedCap(.sms)`), since the tap also lets that sync go on. With every SMS inside the 90-day window
    /// nothing is older than the oldest held, and the newest would otherwise wait for the next session or a pull to
    /// refresh (WS-I §8.14). A tap with nothing to ask below asks nothing there.
    public func offersTap(syncCapped: Bool) -> Bool {
        if syncCapped { return true } // the tap lifts the cursor sync's cap, whatever is older
        return self == .available
    }
}

/// A message sent from this iPhone, shown until the gateway lists it (matched by `operation_id`).
public struct OutgoingMessage: Equatable, Sendable {
    public let operationID: Data
    public let address: String
    public let body: String
    /// This iPhone's wall clock when the user tapped send (ms since 1970).
    public let createdMs: UInt64

    public init(operationID: Data, address: String, body: String, createdMs: UInt64) {
        self.operationID = operationID
        self.address = address
        self.body = body
        self.createdMs = createdMs
    }
}

/// One row of a thread: a message the gateway listed, or one of this iPhone's sends it has not listed yet.
public enum ThreadItem: Equatable, Sendable, Identifiable {
    case listed(SCv1_SmsMessage)
    case outgoing(OutgoingMessage)

    public var id: String {
        switch self {
        case .listed(let m): return "m\(m.id)"
        case .outgoing(let o): return "o" + o.operationID.map { String(format: "%02x", $0) }.joined()
        }
    }

    public var timestampMs: UInt64 {
        switch self {
        case .listed(let m): return m.timestampMs
        case .outgoing(let o): return o.createdMs
        }
    }

    public var body: String {
        switch self {
        case .listed(let m): return m.body
        case .outgoing(let o): return o.body
        }
    }

    /// Sent by the phone's owner (from the Android phone or from this iPhone), as opposed to received.
    public var isMine: Bool {
        switch self {
        case .listed(let m): return m.box != .inbox
        case .outgoing: return true
        }
    }

    /// The operation that created it, when this iPhone sent it.
    public var operationID: Data? {
        switch self {
        case .listed(let m): return m.operationID.isEmpty ? nil : m.operationID
        case .outgoing(let o): return o.operationID
        }
    }
}

public struct Conversation: Equatable, Sendable, Identifiable {
    /// `PhoneFormat.matchKey` of the address (memory only).
    public let id: String
    /// The address as the newest message carries it.
    public let address: String
    public let lastTimestampMs: UInt64
    public let preview: String
    /// Received texts unread on the Android phone and not read on this iPhone (NF-3: `ReadState.isUnread`).
    public let unread: Int
}

public final class ConversationStore {
    /// Upper bounds, so a long history cannot grow memory without limit; the oldest are dropped first.
    public static let maxMessages = 5_000
    public static let maxCallLog = 500
    public static let maxContacts = 5_000
    /// This iPhone's sends not listed by the gateway yet, kept at most; the oldest dropped first (one the gateway never
    /// lists, a failed send for example, must not stay for the life of the process).
    public static let maxOutgoing = 100
    static let maxRemembered = 256

    public private(set) var messages: [UInt64: SCv1_SmsMessage] = [:]
    public private(set) var outgoing: [OutgoingMessage] = []
    public private(set) var callLog: [UInt64: SCv1_CallLogEntry] = [:]
    /// Missed calls the gateway reported while the link was up (newest last; also in the call log after a sync).
    public private(set) var missedCalls: [SCv1_MissedCall] = []
    private var noticedCalls: [Data] = []
    /// The Android phone's contacts (`contacts_page`), by gateway id. Memory only, never logged.
    public private(set) var contacts: [UInt64: SCv1_Contact] = [:]
    /// The Android phone's contacts by number (`ContactNumberMatch`, under `numberRegion`).
    private var names = ContactNameIndex()
    /// This iPhone's own Contacts by number (`setLocalNames`): read only when the person turned that on (the App's
    /// `ContactNamesSwitch`), consulted after the Android phone's contacts. Not a copy of the Android phone's data, so
    /// `clear()` keeps it; the sample phone's store never has any. Memory only, never logged.
    public private(set) var localNames = ContactNameIndex()
    /// The country whose national numbering applies to numbers written without a country code, for the name lookups
    /// (`ContactNumberMatch`): this iPhone's region (the App sets it; the Android phone's SIM country is not in the
    /// protocol). Nil: national numbers have no country. Setting another value indexes the contacts again.
    public var numberRegion: String? {
        didSet { if numberRegion != oldValue { reindexNames() } }
    }

    /// At most this many recovered messages get a notice each in one session: the newest of each recovery, by gateway id,
    /// while the session has room. The others are counted in the session's one summary notice. A recovery is posted once,
    /// at its end (`postRecovery`), so one session makes at most `maxRecoveredNotices` + 1 entries in Notification Center,
    /// whatever the number of pages and recoveries (a later recovery re-posts the summary under its identifier).
    public static let maxRecoveredNotices = 3
    /// Gap fetch pages asked for in one session at most (50 messages each); more wait for the next session.
    public static let maxGapPagesPerSession = 10
    /// Single-row probes of the gap fetch's search for the floor (`Locate`) in one session at most: enough for ids up to
    /// about 2^32. A search cut short goes on in the next session from the raised mark.
    public static let maxLocateProbesPerSession = 64
    /// The first probe's distance above the mark; it doubles while the probes find history.
    static let locateFirstStep: UInt64 = 64
    /// A gap fetch request without a page or error after this long may be asked again (as `SyncPacer.timeoutMs`).
    public static let gapFetchTimeoutMs: UInt64 = 15_000
    /// An `sms_event` for a message dated at most this long before its session began (this iPhone's clock when the store
    /// first saw that authenticated session) is dated live (`liveFrom`); one dated earlier, before it. The grace covers the
    /// time from the gateway's receipt to the session (a background relaunch on the gateway's notification, the
    /// handshake), the moment the store first sees the session and a small clock skew. The date alone never decides
    /// (`eventClass`): the gateway dates by its own clock, never assumed in sync with this iPhone's.
    public static let liveEventGraceMs: UInt64 = 120_000
    /// A session's opening lasts until its first answer to one of its sync or fetch requests, at most this long after the
    /// store first saw the session (`eventClass`): the gateway pushes what arrived while no session ran when the session
    /// becomes active, before it answers the iPhone's first request (sent at READY).
    public static let openingMaxMs: UInt64 = 15_000
    /// Event notices whose date and arrival disagree (`EventClass.doubtful`) posted in one session at most; later ones
    /// are backlog, left to the recovery and its bound, or, dated before the pairing's floor (which the recovery never
    /// passes), counted in the session's one summary at once.
    public static let maxDoubtfulEventNotices = 3
    /// Rows one "Load older" tap asks for at most (`max_page_items`), fewer when the list is nearly full.
    public static let olderPageSize = 50
    /// An empty "Load older" range is followed, in the same tap, by one this many times wider just below it.
    static let olderWidenFactor: UInt64 = 8
    /// Wider ranges one tap asks after empty answers at most; the last one reaches id 1, so "nothing older" is said only
    /// when no row is left below. A tap sends at most `maxOlderWidenings` + 1 requests.
    public static let maxOlderWidenings = 5
    /// "Load older" requests of one session left unanswered (timed out) at most; then a tap waits for their answers or
    /// the next session. A "Load older" request without an answer after `gapFetchTimeoutMs` ends its tap.
    public static let maxOlderUnanswered = 4

    private let noticeMarks: SmsNoticeMarkStore
    /// NF-3: what was read and seen on this iPhone, and the badge's counts (`badgeCounts`, `refreshReadState`).
    public let readState: ReadState
    private let nowMs: () -> UInt64
    /// The mark as this process knows it (nil: not read yet; read at first use, after the first unlock).
    private var loadedMark: SmsNoticeMark?
    /// What was last read from or written to `noticeMarks`: the mark, held back below a recovery not posted yet.
    private var storedMark = SmsNoticeMark()
    /// Recovered messages not posted yet (memory only, like every message here).
    private var recovery = Recovery()
    /// The fetch of the rows above the mark (`fetchGapIfDue`), once per session.
    private var gap = GapFetch()
    /// The gap fetch has found no row above the mark in this process (its last page or probe came without `has_more`),
    /// so no history the iPhone was never given lies above it: with no SMS held, "Load older" starts just above the mark.
    /// False at launch (a stored mark can be below history a search cut short never reached) and after `forgetMark`.
    private var markTopsHistory = false
    /// An SMS row has been seen in this process (a page of any kind, or a received or changed event).
    private var seenSms = false
    /// A page of the SMS cursor sync has come back in this process (with `seenSms` false: every one was empty).
    private var smsCursorPaged = false
    /// The row at the mark came back empty in this process (deleted on the Android phone): the ids just below it are
    /// asked instead (`askMarkRowIfDue`), also for a new mark after `CURSOR_INVALID` (a superset of that row). Dropped by
    /// `clear()`.
    private var markRowGone = false
    /// "Load older": the fetch of the rows below the oldest one held (`loadOlder`).
    private var older = OlderFetch()
    /// The authenticated session the store last saw (at READY: `fetchGapIfDue` and `observe(_:client:)` both note it):
    /// where its backlog ends, and what its notices used of the per-session bounds. Nil: no session known (store tests).
    private var noticeSession: NoticeSession?
    /// Messages listed from a backlog `sms_event` (RG18) that no page of the gap fetch or the cursor sync has brought
    /// yet: gateway id → timestamp. Such a page treats them as new to this iPhone, so the recovery decides their notice
    /// (floor, mark, bound) as for a message whose event was lost. Only ids held in `messages` (trimmed with them;
    /// dropped by `clear()`): ids and times, memory only.
    private var backlog: [UInt64: UInt64] = [:]

    /// [noticeMarks]: where the SMS notice mark is kept across launches (the app: `SmsNoticeMarkFile`). [readMarks]:
    /// where NF-3's read marks are kept (the app: `ReadMarksFile`). [nowMs]: this iPhone's wall clock (ms since 1970):
    /// the time floor set by a first full sync and the gap fetch's time-out.
    public init(noticeMarks: SmsNoticeMarkStore = MemorySmsNoticeMarkStore(),
                readMarks: ReadMarksStore = MemoryReadMarksStore(),
                nowMs: @escaping () -> UInt64 = { UInt64(max(0, Date().timeIntervalSince1970 * 1000)) }) {
        self.noticeMarks = noticeMarks
        readState = ReadState(store: readMarks)
        self.nowMs = nowMs
    }

    // MARK: Inbound

    /// The app's entry (`PhoneCenter`): [client] says whether this is the stored pairing's authenticated session, which
    /// session it is (for the backlog of its `sms_event`s: `liveFrom`) and which of its sync requests [e] answers. Call
    /// it before `client.receive(e)`, which forgets the request.
    @discardableResult
    public func observe(_ e: SCv1_Envelope, client: CommandClient) -> [PhoneNotice] {
        noteSession(client)
        let answers = client.syncDataset(answering: e.correlationID)
        // An answer to one of the session's sync or fetch requests (a page or an error): the session's opening is over.
        if client.connected, answers != nil || client.fetchDataset(answering: e.correlationID) != nil {
            noticeSession?.answered = true
        }
        return observe(e, authenticated: client.connected, answers: answers, sessionKnown: client.connected)
    }

    /// Applies one gateway envelope. [authenticated] must be true only on the stored pairing's authenticated session
    /// (`CommandClient.connected`); otherwise nothing is applied and nothing is notified. [answers]: the dataset of the
    /// cursor sync request [e] answers (`CommandClient.syncDataset(answering:)`), nil when it answers none; an answer to
    /// the store's own gap fetch (`fetchGapIfDue`) is known by its correlation.
    /// Returns what the user should be told now: a newly received inbox message (from its `sms_event`, or recovered by
    /// a page of the SMS sync or of the gap fetch: see `recover`), never one already held or notified; or a missed call
    /// not seen before. Without a client the session is unknown, so no `sms_event` counts as backlog here (store tests);
    /// the app uses `observe(_:client:)`.
    @discardableResult
    public func observe(_ e: SCv1_Envelope, authenticated: Bool, answers: SCv1_SyncDataset? = nil) -> [PhoneNotice] {
        observe(e, authenticated: authenticated, answers: answers, sessionKnown: false)
    }

    /// [sessionKnown]: `noticeSession` is the session [e] came in (`observe(_:client:)`), so its events are sorted by
    /// `eventClass`; false: every new received event is notified (store tests).
    private func observe(_ e: SCv1_Envelope, authenticated: Bool, answers: SCv1_SyncDataset?,
                         sessionKnown: Bool) -> [PhoneNotice] {
        guard authenticated else { return [] }
        switch e.body {
        case .smsPage(let p)?:
            if !p.messages.isEmpty { seenSms = true }
            if answers == .sms { smsCursorPaged = true }
            let request = answersGapFetch(e.correlationID)
            // A probe's row is not listed: one at or after the floor must still be new when the paging brings it.
            if case .probe(let from)? = request { return probePage(p, from: from) }
            if request == .markRow { return markRowPage(p) } // its dates only (`SyncWindow` sees them); never listed
            if request == .stale { return [] } // asked for a mark `CURSOR_INVALID` forgot: that history's rows
            if request == nil, let range = answersOlderFetch(e.correlationID) { return olderPage(p, range: range) }
            var seen = Set<UInt64>()
            // Not held before, or held only from a backlog event: the recovery below decides its notice (RG18).
            let fresh = p.messages.filter { (messages[$0.id] == nil || backlog[$0.id] != nil) && seen.insert($0.id).inserted }
            let unheld = Set(fresh.filter { messages[$0.id] == nil }.map(\.id)) // NF-3: new to this iPhone (`recover`)
            if request != nil || answers == .sms { for m in p.messages { backlog[m.id] = nil } } // decided by this page
            if request != nil { return gapPage(p, fresh: fresh, unheld: unheld) } // it lists the page's rows itself
            list(p.messages)
            if answers == .sms { return syncPage(p, fresh: fresh, unheld: unheld) }
        case .smsEvent(let ev)?:
            switch ev.kind {
            case .received, .changed:
                seenSms = true
                let isNew = messages[ev.message.id] == nil
                put(ev.message)
                trim()
                if ev.kind == .received, isNew, ev.message.box == .inbox, !ev.message.read {
                    // NF-3: new to this iPhone (`ReadState.arrived`; below a read mark, it came in late) when it is
                    // notified now as new (a live event, also a later SMS that reuses a deleted row's id: WS-I §3), or,
                    // whatever its notice (backlog, doubtful), above the sync mark and not notified by an earlier
                    // process. A page that recovers it later finds it held.
                    var unknown = ev.message.id > (mark.syncedThrough ?? 0)
                    if mark.wasNotified(ev.message.id, timestampMs: ev.message.timestampMs) { unknown = false }
                    let out = eventNotice(ev.message, sessionKnown: sessionKnown)
                    let notified = out.contains { if case .message = $0 { return true } else { return false } }
                    if unknown { readState.arrived(ev.message) } else if notified { readState.arrived(ev.message) }
                    return out
                }
            case .removed:
                messages[ev.removedID] = nil
                backlog[ev.removedID] = nil
            default:
                break // binding enum: an unknown kind never reaches here (EV1 rejects it)
            }
        case .callLogPage(let p)?:
            for c in p.entries { callLog[c.id] = c }
            if callLog.count > Self.maxCallLog {
                for k in callLog.values.sorted(by: Self.olderEntry).prefix(callLog.count - Self.maxCallLog).map(\.id) {
                    callLog[k] = nil
                }
            }
        case .contactsPage(let p)?:
            for c in p.contacts { contacts[c.id] = c }
            if contacts.count > Self.maxContacts {
                for k in contacts.keys.sorted().prefix(contacts.count - Self.maxContacts) { contacts[k] = nil }
            }
            reindexNames()
        case .missedCall(let m)?:
            guard !noticedCalls.contains(m.callRef) else { return [] }
            noticedCalls.append(m.callRef)
            if noticedCalls.count > Self.maxRemembered { noticedCalls.removeFirst() }
            missedCalls.append(m)
            if missedCalls.count > 50 { missedCalls.removeFirst() }
            readState.noteMissedCall(m.callRef) // NF-3: counted until the missed-calls list is opened
            return [.missedCall(ref: m.callRef, number: m.presentation == .allowed ? m.number : "")]
        case .error(let r)?:
            // The gap fetch refused (e.g. permission revoked): it is over for this session; post what it found. The row at
            // the mark refused: nothing is learnt (asked again in the next session). A request of a forgotten mark: nothing.
            if let request = answersGapFetch(e.correlationID) {
                return request == .markRow || request == .stale ? [] : gapEnded()
            }
            // "Load older" refused: that tap is over; nothing is learnt about the ids below.
            if let range = answersOlderFetch(e.correlationID) {
                if range == older.asked {
                    older.asked = nil
                    olderTapEnded()
                }
                return []
            }
            // The gateway cannot resume the SMS sync (MESSAGES.md §5.3: unknown, expired, history deleted, store reset):
            // the client starts again from an empty cursor. The mark may not match that history: forget it, so the new
            // sync is a first full sync (silent) and sets a new mark and floor at its first page.
            if r.code == .cursorInvalid, answers == .sms { forgetMark() }
        default:
            break
        }
        return []
    }

    // MARK: Notices for messages recovered by the sync

    /// A page of the SMS cursor sync. The first page of a pairing's first full sync (no mark: a fresh pairing, a
    /// reinstall, after CURSOR_INVALID) is history: nothing is notified, and it sets the mark, stored at once: its
    /// highest id (0 for an empty page), with this iPhone's clock as the time floor. Every row the gateway held then is
    /// history and older than the floor, whatever its id, so the rest of that sync (later pages, later sessions, a
    /// relaunched process) stays silent, while a message that arrives meanwhile and whose event is lost is recovered.
    /// The id mark can be far below history the iPhone never received (the gateway's windowed first page holds the
    /// oldest rows of the window, or none; a gateway built before merge 6c3e2c2 applied the window after its row limit
    /// and could also end the sync early); the gap fetch finds the floor's first row instead of walking that history
    /// (`Locate`). Once a mark exists, a page's messages may be recovered (`recover`) and the mark moves to the page's
    /// highest id.
    private func syncPage(_ p: SCv1_SmsPage, fresh: [SCv1_SmsMessage], unheld: Set<UInt64>) -> [PhoneNotice] {
        var m = mark
        let highest = p.messages.map(\.id).max() ?? 0
        if let through = m.syncedThrough {
            recover(fresh, mark: m, unheld: unheld)
            m.syncedThrough = max(through, highest)
            // A row at or after the floor above the mark: the floor's first row is at or below it, so below the mark now.
            if gap.locate != nil, p.messages.contains(where: { $0.id > through && $0.timestampMs >= m.floorMs }) { searchOver() }
        } else {
            m.syncedThrough = highest // the first page of a first full sync: history, silent
            m.floorMs = nowMs()
        }
        setMark(m)
        // The sync ended: post its recovery, unless the gap fetch is under way (it posts at its own end).
        return !p.hasMore_p && !gapUnderWay ? postRecovery() : []
    }

    /// A page of the gap fetch: rows above the mark, oldest first. The last one (no `has_more`, or the session's page
    /// cap) posts the recovery; so does a late answer to a request that timed out after the fetch ended. A page of
    /// history (its newest row older than the floor) with more to come means the mark is below history the iPhone never
    /// received: the fetch then searches for the floor's first row (`Locate`) instead of paging through it. Rows older
    /// than the floor are not listed from a page with more above it, whatever the page answers (in order, a second
    /// answer of a range asked again, a late one after the search began or the fetch ended): like probe rows, history is
    /// listed by the cursor sync (what is in its window) or by "Load older" from the mark down, so no listed history row
    /// lies above rows never listed (WS-I §8.13). A page without `has_more` holds the gateway's newest rows, none above
    /// it: its rows inside the cursor sync's window are listed too (that sync lists them anyway), so a message that
    /// arrived after the pairing dated below the floor (clock skew: silent) is listed when it comes (§8.14); older ones
    /// are left to "Load older". Such a page puts the mark at the gateway's newest row: only then may the floor be
    /// pulled back to the clock.
    private func gapPage(_ p: SCv1_SmsPage, fresh: [SCv1_SmsMessage], unheld: Set<UInt64>) -> [PhoneNotice] {
        var m = mark
        let listedFrom = p.hasMore_p ? m.floorMs : min(m.floorMs, windowStart)
        list(p.messages.filter { $0.timestampMs >= listedFrom })
        if let through = m.syncedThrough {
            recover(fresh, mark: m, unheld: unheld)
            m.syncedThrough = max(through, p.messages.map(\.id).max() ?? 0)
            setMark(m)
            if !gap.done, gap.locate == nil, p.hasMore_p, let newest = p.messages.max(by: { $0.id < $1.id }),
               newest.timestampMs < m.floorMs {
                gap.locate = Locate()
                return []
            }
        }
        if !gap.done, p.hasMore_p, gap.locate != nil || gap.pages < Self.maxGapPagesPerSession { return [] } // asked again
        let out = gapEnded()
        if !p.hasMore_p { pullFloorBackIfAhead() } // nothing above the mark now
        return out
    }

    /// The answer to a probe of the search for the floor's first row: the lowest row at or above [from] (page size 1).
    /// A row older than the floor is history, and so is every row below it (ids follow insertion order; Android dates a
    /// received SMS when it arrives): the mark rises to it, stored at once, so a search cut short is not lost. No row, or
    /// one at or after the floor: there is no history from [from] on. Once the two meet above the mark, the rows above it
    /// are paged as usual. Rows are never notified or listed from here.
    private func probePage(_ p: SCv1_SmsPage, from: UInt64) -> [PhoneNotice] {
        guard !gap.done, var search = gap.locate else { return [] } // a late answer after the search ended
        var m = mark
        guard let through = m.syncedThrough else { return [] }
        if let row = p.messages.first, row.timestampMs < m.floorMs {
            m.syncedThrough = max(through, row.id)
            setMark(m)
            if !p.hasMore_p { // the newest row is history: nothing above the mark
                gap.locate = nil
                let out = gapEnded()
                pullFloorBackIfAhead()
                return out
            }
            if search.noHistoryFrom == nil { search.step = search.step > UInt64(Int64.max) / 2 ? UInt64(Int64.max) : search.step * 2 }
        } else if from > through {
            search.noHistoryFrom = min(search.noHistoryFrom ?? from, from)
        }
        // Compared without adding: a gateway row id of 2^64 − 1 (never from Android) must not overflow.
        if let hi = search.noHistoryFrom, hi - 1 <= (m.syncedThrough ?? through) { // found (hi > through ≥ 0)
            searchOver()
            return gap.done ? gapEnded() : []
        }
        gap.locate = search
        return gap.probes < Self.maxLocateProbesPerSession ? [] : gapEnded()
    }

    /// The search for the floor's first row is over: `fetchGapIfDue` pages the rows above the mark, if the session's page
    /// cap allows; otherwise the gap fetch is over for this session.
    private func searchOver() {
        gap.locate = nil
        if gap.pages >= Self.maxGapPagesPerSession { gap.done = true }
    }

    /// The gap fetch is over for this session (its last page, a cap, nothing more to ask, or an error answering it).
    private func gapEnded() -> [PhoneNotice] {
        gap.done = true
        return postRecovery()
    }

    /// Adds to the recovery each page message that is new to this iPhone ([fresh]: not held before the page), received
    /// (inbox), unread, inserted after the newest row this iPhone knew (gateway id above the mark: ids are the gateway's
    /// row ids, in insertion order), not older than the pairing's first full sync (timestamp at or after the floor), and
    /// not notified from its `sms_event` (same id and timestamp). This is how a message whose event was lost at a link
    /// drop, or while the app was not running, is still notified, once; and a message whose event came as backlog
    /// (`liveFrom`: held, but counted as new here). Also for the later pages of the first full sync.
    /// NF-3: each one not held before the page ([unheld]) is new to this iPhone (`ReadState.arrived`), whether it gets
    /// a notice of its own or is counted in the summary; one held from a backlog event was new when its event came.
    private func recover(_ fresh: [SCv1_SmsMessage], mark m: SmsNoticeMark, unheld: Set<UInt64>) {
        guard let through = m.syncedThrough else { return }
        for msg in fresh where msg.id > through && msg.box == .inbox && !msg.read && msg.timestampMs >= m.floorMs
            && !m.wasNotified(msg.id, timestampMs: msg.timestampMs) {
            recovery.add(msg)
            if unheld.contains(msg.id) { readState.arrived(msg) }
        }
    }

    /// The recovery's notices, once: the summary first, so the newest message ends on top. The stored mark is no longer
    /// held back below it. In a known session the bound is the session's (MESSAGES.md §5.3): its newest messages get a
    /// notice each while the session has posted fewer than `maxRecoveredNotices`; the rest go into the session's one
    /// summary, posted again (same anchor, so the same notification identifier) with the session's total.
    private func postRecovery() -> [PhoneNotice] {
        let r = recovery
        recovery = Recovery()
        setMark(mark)
        guard let lowest = r.lowestID else { return [] }
        guard var s = noticeSession else { return r.notices() } // no session known (store tests): per recovery
        let room = max(0, Self.maxRecoveredNotices - s.recovered)
        let each = Array(r.newest.suffix(room))
        let more = r.counted + r.newest.count - each.count
        s.recovered += each.count
        var out: [PhoneNotice] = []
        if more > 0 {
            let summary = (anchorID: s.summary?.anchorID ?? lowest, count: (s.summary?.count ?? 0) + more)
            s.summary = summary
            out.append(.messageSummary(count: summary.count, anchorID: summary.anchorID))
        }
        noticeSession = s
        return out + each.map { .message(id: $0.id, address: $0.address, body: $0.body) }
    }

    /// Recovered messages waiting for the end of the sync or gap fetch that brought them.
    private struct Recovery {
        /// The newest (by gateway id), at most `maxRecoveredNotices`, oldest first.
        var newest: [SCv1_SmsMessage] = []
        /// The others, counted only.
        var counted = 0
        /// The lowest gateway id recovered: names the summary; the stored mark stays below it until it is posted.
        var lowestID: UInt64?

        mutating func add(_ m: SCv1_SmsMessage) {
            lowestID = min(lowestID ?? m.id, m.id)
            newest.append(m)
            newest.sort { $0.id < $1.id }
            if newest.count > ConversationStore.maxRecoveredNotices {
                newest.removeFirst()
                counted += 1
            }
        }

        func notices() -> [PhoneNotice] {
            guard let lowestID else { return [] }
            let summary: [PhoneNotice] = counted > 0 ? [.messageSummary(count: counted, anchorID: lowestID)] : []
            return summary + newest.map { .message(id: $0.id, address: $0.address, body: $0.body) }
        }
    }

    // MARK: Gap fetch

    /// Once per authenticated session, while a mark exists, asks the gateway for the SMS rows above it
    /// (`sync_request.fetch_ids` [mark + 1, Int64.max]: an explicit fetch, already on the wire; no cursor), page after
    /// page, so the messages that arrived while the iPhone was not told come first, whatever the cursor sync does. After
    /// a relaunch (B7) the cursor sync starts again from an empty cursor with the 90-day window and would reach the
    /// newest rows last, if at all in that session (20 pages at most; and the gateway can answer a windowed first page
    /// with nothing and `has_more` false). When the mark is below history (a page of the fetch is all older than the
    /// floor), it searches for the floor's first row with single-row fetches (`Locate`, about 2·log2 of the rows above
    /// the mark) and pages from there. The app calls this whenever the client may sync, before its cursor requests; it
    /// sends at most one request at a time, at most `maxGapPagesPerSession` pages and `maxLocateProbesPerSession` probes
    /// per session (a `CURSOR_INVALID` does not renew them). When it can ask nothing more in this session (a cap, or the
    /// mark at 2^63 − 1) and its last request is answered or timed out, the fetch is over: it returns the notices of what
    /// it found, for the app to post like `observe`'s (otherwise empty: those come with the pages). After the fetch, the
    /// row at the mark may be asked once (`askMarkRowIfDue`).
    @discardableResult
    public func fetchGapIfDue(client: CommandClient) -> [PhoneNotice] {
        guard client.connected else { return [] }
        noteSession(client) // at READY (`PhoneCenter.syncIfDue`), before the session's first envelope
        if gap.session != client.sessionNumber { gap = GapFetch(session: client.sessionNumber) } // requests die with a session
        if gap.done, let through = mark.syncedThrough { askMarkRowIfDue(client, mark: through) }
        guard !gap.done, let through = mark.syncedThrough else { return [] }
        // Only the request sent last is waited for: an earlier one that timed out and was asked again is not. The wall
        // clock set back since it was sent counts as a time-out (else it would wait until the clock caught up).
        if let last = gap.lastSent, client.fetchDataset(answering: last) != nil {
            let now = nowMs()
            if now >= gap.sentMs, now - gap.sentMs < Self.gapFetchTimeoutMs { return [] } // in flight
        }
        if let hi = gap.locate?.noHistoryFrom, hi - 1 <= through { searchOver() } // a cursor page passed the search
        var request: GapFetch.Request?
        if !gap.done, through < UInt64(Int64.max) {
            if let search = gap.locate {
                if gap.probes < Self.maxLocateProbesPerSession { request = .probe(from: search.next(above: through)) }
            } else if gap.pages < Self.maxGapPagesPerSession {
                request = .page
            }
        }
        guard let request else {
            // Nothing more to ask in this session: over. A fetch that asked nothing leaves the cursor sync's recovery to it.
            if gap.lastSent == nil {
                gap.done = true
                return []
            }
            return gapEnded() // its last request answered or timed out
        }
        let first: UInt64
        if case .probe(let from) = request { first = from } else { first = through + 1 }
        guard let id = client.requestFetch(.sms, ranges: [first...UInt64(Int64.max)], pageSize: request == .page ? 50 : 1)
        else { return [] }
        gap.requests[id] = request // an earlier one that timed out may still be answered: its answer counts too
        gap.lastSent = id
        gap.sentMs = nowMs()
        if request == .page { gap.pages += 1 } else { gap.probes += 1 }
        return []
    }

    /// Once the gap fetch has found nothing above the mark (`markTopsHistory`), in a process that has seen no SMS row yet
    /// although a page of the cursor sync has come back (a relaunch with no new message, whose windowed page was empty),
    /// the row at the mark itself is asked: one id, page size 1, once per session until a row is seen. Only its date
    /// counts: `SyncWindow` sees it, so the next windowed SMS request can be armed and a gateway built before merge
    /// 6c3e2c2, whose windowed read never reaches the rows inside the window, is told apart (WS-I §8.11, §8.12). When the
    /// row came back empty (deleted), the `olderPageSize` ids up to the mark are asked instead, in the same session and
    /// then once per session (`markRowPage`): the newest of their dates counts the same way (§8.13). Never listed or
    /// notified; moves nothing here.
    private func askMarkRowIfDue(_ client: CommandClient, mark through: UInt64) {
        guard markTopsHistory, smsCursorPaged, !seenSms, !gap.markRowAsked, through >= 1, through <= UInt64(Int64.max) else { return }
        let below = UInt64(Self.olderPageSize - 1)
        let range = markRowGone ? (through > below ? through - below : 1)...through : through...through
        guard let id = client.requestFetch(.sms, ranges: [range], pageSize: markRowGone ? UInt32(Self.olderPageSize) : 1)
        else { return }
        gap.requests[id] = .markRow
        gap.markRowAsked = true
    }

    /// The answer to `askMarkRowIfDue`. Empty while only the row at the mark was asked: that row is gone, and the ids
    /// just below it are asked next, in this session.
    private func markRowPage(_ p: SCv1_SmsPage) -> [PhoneNotice] {
        if p.messages.isEmpty, !markRowGone {
            markRowGone = true
            gap.markRowAsked = false
        }
        return []
    }

    private struct GapFetch {
        enum Request: Equatable {
            /// Up to 50 rows above the mark.
            case page
            /// The lowest row at or above `from` (page size 1), for `Locate`.
            case probe(from: UInt64)
            /// The row at the mark (or the ids just below it), for its date only (`askMarkRowIfDue`); not part of the gap
            /// fetch's sequence.
            case markRow
            /// Sent for a mark that `forgetMark` dropped (SMS `CURSOR_INVALID`): its answer is ignored.
            case stale
        }

        var session: UInt64 = 0
        /// The row at the mark has been asked in this session.
        var markRowAsked = false
        /// This session's requests not answered yet, by message id (at most the session's pages, probes and mark rows).
        var requests: [Data: Request] = [:]
        /// The request sent last, and when: the next one waits for its answer or its time-out.
        var lastSent: Data?
        var sentMs: UInt64 = 0
        var pages = 0
        var probes = 0
        /// The search for the floor's first row, while it runs.
        var locate: Locate?
        /// Nothing more to fetch in this session.
        var done = false
    }

    /// The search for the first row at or after the floor, above a mark that is below history the iPhone never received
    /// (a first full sync whose first page held old or no rows). Rows at or below the mark are history (the mark rises
    /// with each probe that finds history); there is no history from `noHistoryFrom` on. Exponential, then binary.
    private struct Locate {
        /// The lowest probe start known to have no history at or above it; nil until a probe finds none.
        var noHistoryFrom: UInt64?
        /// The next probe's distance above the mark while `noHistoryFrom` is nil.
        var step: UInt64 = ConversationStore.locateFirstStep

        /// The next probe's start, above [mark] (and below `noHistoryFrom`, at least 2 above the mark when set).
        func next(above mark: UInt64) -> UInt64 {
            if let hi = noHistoryFrom { return mark + (hi - mark) / 2 }
            let (y, overflow) = mark.addingReportingOverflow(step)
            return overflow || y > UInt64(Int64.max) ? UInt64(Int64.max) : y
        }
    }

    /// Asked in this session and not ended: a cursor page's recovery waits for the gap fetch's end.
    private var gapUnderWay: Bool { !gap.done && gap.lastSent != nil }

    /// The start of the cursor sync's 90-day window by this iPhone's clock (`SyncWindow`; 0: no window).
    private var windowStart: UInt64 {
        let now = nowMs()
        return now > SyncWindow.historyMs ? now - SyncWindow.historyMs : 0
    }

    /// The gap fetch request [correlation] answers, if it is one of this session's; it is then no longer waited for.
    private func answersGapFetch(_ correlation: Data) -> GapFetch.Request? {
        guard !correlation.isEmpty else { return nil }
        return gap.requests.removeValue(forKey: correlation)
    }

    // MARK: Older messages ("Load older")

    /// What "Load older messages" can do now, for the list's last row. Read-only.
    public func olderMessages(client: CommandClient) -> OlderMessages {
        let live = older.session == client.sessionNumber
        if live, !olderSlotFree { return .loading } // waits for their answers
        if live, older.asked != nil, !olderTimedOut { return .loading }
        switch olderStep(pageSize: max(1, min(Self.olderPageSize, Self.maxMessages - messages.count))) {
        case .unknown: return .unknownOldest
        case .nothing: return .nothingOlder
        case .ask: return messages.count >= Self.maxMessages ? .full : .available
        }
    }

    /// The person tapped "Load older messages": one page of the SMS just below the oldest one held (by gateway id), or
    /// first the rest of a range the gateway cut short, with an explicit fetch (`sync_request.fetch_ids`, one range, no
    /// cursor, not windowed: MESSAGES.md §5.3). A range that comes back empty is followed by one 8 times wider just below
    /// it (`fetchOlderIfDue`), at most `maxOlderWidenings` times, the last down to id 1; then there is nothing older.
    /// These rows are history: never notified, and neither the client's cursor, the notice mark, its floor nor a waiting
    /// recovery moves. With no SMS held it starts just above the notice mark once the gap fetch has found no history
    /// above it (`aboveMark`), and asks nothing before (where to start is unknown). Nothing is asked when nothing older
    /// is left, when the list is full, while a request of an earlier tap is under way, or without a session that serves
    /// the SMS sync. Returns what the list shows now.
    @discardableResult
    public func loadOlder(client: CommandClient) -> OlderMessages {
        renewOlderSession(client)
        if client.connected, olderSlotFree, older.asked == nil || olderTimedOut {
            older.wanted = true
            older.empties = 0
            sendOlder(client)
        }
        return olderMessages(client: client)
    }

    /// Goes on with the person's last tap after an empty answer (a wider range below it), and ends a tap whose request
    /// timed out (its late answer still counts). Sends at most one request. The app calls it whenever the client may
    /// sync, with `fetchGapIfDue`.
    public func fetchOlderIfDue(client: CommandClient) {
        renewOlderSession(client)
        guard client.connected, older.wanted else { return }
        if older.asked != nil {
            if olderTimedOut { olderTapEnded() }
            return
        }
        sendOlder(client)
    }

    private func sendOlder(_ client: CommandClient) {
        let size = min(Self.olderPageSize, Self.maxMessages - messages.count)
        guard size > 0, olderSlotFree,
              case .ask(let range) = olderStep(pageSize: size),
              let id = client.requestFetch(.sms, ranges: [range], pageSize: UInt32(size)) else {
            older.asked = nil
            olderTapEnded()
            return
        }
        older.requests[id] = range
        older.asked = range
        older.sentMs = nowMs()
    }

    private enum OlderStep: Equatable {
        case ask(ClosedRange<UInt64>)
        /// No SMS held and no `aboveMark`: where to start is unknown.
        case unknown
        /// No row is left below what is held and asked.
        case nothing
    }

    /// The range the next request asks: the rest of a range cut short, else up to the oldest held id (with none held,
    /// `aboveMark`) or the lowest id already asked, whichever is lower, [pageSize] ids wide, wider after empty answers (the
    /// last one down to id 1).
    private func olderStep(pageSize: Int) -> OlderStep {
        if let rest = older.pending { return .ask(rest) }
        guard let oldest = messages.keys.min() ?? aboveMark else { return .unknown }
        let top = min(oldest, older.below ?? oldest)
        guard top > 1 else { return .nothing }
        let hi = min(top - 1, UInt64(Int64.max)) // the gateway reads ids as signed 64-bit
        var span = UInt64(max(1, pageSize))
        for _ in 0..<older.empties { span = span > UInt64.max / Self.olderWidenFactor ? UInt64.max : span * Self.olderWidenFactor }
        let lo = older.empties >= Self.maxOlderWidenings || span >= hi ? 1 : hi - span + 1
        return .ask(lo...hi)
    }

    /// With no SMS held, where "Load older" starts: just above the notice mark, once the gap fetch has found no history
    /// above it in this process (`markTopsHistory`; every row at or below the mark is history the sync delivered or
    /// found); 1 (nothing older) when that mark is 0, a gateway that held no SMS. Nil otherwise: rows above a mark that
    /// is still below history would never be asked.
    private var aboveMark: UInt64? {
        guard markTopsHistory, let through = mark.syncedThrough, through <= UInt64(Int64.max) else { return nil }
        return through + 1
    }

    /// A page of "Load older" for [range]. Its rows inside the range are listed, except one above the notice mark at or
    /// after the floor: that one may be a message whose event was lost, left for the gap fetch or the cursor sync, which
    /// list it and notify it if it is new. Nothing is notified from here. The answer to the request sent last (also
    /// after its tap timed out) says what is known below: the range was sent whole (no `has_more`), or up to its last
    /// row sent (the rest is asked first by the next tap); an empty range widens the tap, or ends it at id 1 with
    /// nothing older. Only one answer at a time moves that knowledge (`asked`). Another answer (of a request that timed
    /// out, or a range asked twice) is listed only, and only when its range came whole: the rows of one cut short would
    /// put the oldest held below the rest of that range, which no tap would then ask (§8.12).
    private func olderPage(_ p: SCv1_SmsPage, range: ClosedRange<UInt64>) -> [PhoneNotice] {
        let rows = p.messages.filter { range.contains($0.id) }
        let current = range == older.asked
        if !current, p.hasMore_p { return [] } // its rows come again with the taps that reach them
        let m = mark
        list(rows.filter { !Self.leftForTheSync($0, mark: m) })
        guard current else { return [] } // another answer: listed only
        older.asked = nil
        if p.hasMore_p {
            if let last = rows.map(\.id).max() {
                older.pending = last < range.upperBound ? (last + 1)...range.upperBound : nil
                older.below = min(older.below ?? range.lowerBound, range.lowerBound)
            }
            olderTapEnded()
            return []
        }
        older.pending = nil
        older.below = min(older.below ?? range.lowerBound, range.lowerBound)
        if rows.isEmpty, older.wanted, range.lowerBound > 1 {
            older.empties += 1 // `fetchOlderIfDue` asks the wider range below it
        } else {
            olderTapEnded() // one page per tap; after an empty range down to id 1, `below` is 1: nothing older
        }
        return []
    }

    /// A row above the mark dated at or after the floor: it may be a message whose event was lost. A page that never
    /// notifies ("Load older") does not list it; the gap fetch or the cursor sync lists it and notifies it if it is new.
    private static func leftForTheSync(_ r: SCv1_SmsMessage, mark m: SmsNoticeMark) -> Bool {
        guard let through = m.syncedThrough else { return false }
        return r.id > through && r.timestampMs >= m.floorMs
    }

    private func olderTapEnded() {
        older.wanted = false
        older.empties = 0
    }

    /// Fewer than `maxOlderUnanswered` of this session's "Load older" requests are waiting for an answer.
    private var olderSlotFree: Bool { older.requests.count < Self.maxOlderUnanswered }

    /// The request sent last has had no answer for `gapFetchTimeoutMs` (or the wall clock was set back since).
    private var olderTimedOut: Bool {
        let now = nowMs()
        return now < older.sentMs || now - older.sentMs >= Self.gapFetchTimeoutMs
    }

    /// Requests die with a session; what is known about the gateway's ids is kept.
    private func renewOlderSession(_ client: CommandClient) {
        guard older.session != client.sessionNumber else { return }
        older.session = client.sessionNumber
        older.requests.removeAll()
        older.asked = nil
        olderTapEnded()
    }

    /// The "Load older" request [correlation] answers, if it is one of this session's; it is then no longer waited for.
    private func answersOlderFetch(_ correlation: Data) -> ClosedRange<UInt64>? {
        guard !correlation.isEmpty else { return nil }
        return older.requests.removeValue(forKey: correlation)
    }

    private struct OlderFetch {
        var session: UInt64 = 0
        /// This session's requests not answered yet, by message id: the range each asked.
        var requests: [Data: ClosedRange<UInt64>] = [:]
        /// The range of the request sent last, until it is answered (also after its tap timed out).
        var asked: ClosedRange<UInt64>?
        var sentMs: UInt64 = 0
        /// The person's last tap has not got its page yet.
        var wanted = false
        /// Empty answers of that tap so far.
        var empties = 0
        // What is known about the gateway's ids below the oldest held, kept for the pairing (dropped by `clear()`; the SMS
        // sync's `CURSOR_INVALID` drops `below` with the mark and keeps `pending`).
        /// The rest of a range the gateway cut short (`has_more`): asked first.
        var pending: ClosedRange<UInt64>?
        /// Every row from here up to the oldest one held then has been sent (1: nothing older).
        var below: UInt64?
    }

    // MARK: Event notices and the stored mark

    /// One authenticated session as the store's notices see it.
    private struct NoticeSession {
        /// `CommandClient.sessionNumber`.
        let number: UInt64
        /// This iPhone's clock when the store first saw the session.
        let startMs: UInt64
        /// An answer to one of the session's sync or fetch requests has come: its opening is over (`eventClass`).
        var answered = false
        /// `EventClass.doubtful` notices posted (`maxDoubtfulEventNotices`).
        var doubtful = 0
        /// Recovered messages notified one by one (`maxRecoveredNotices`).
        var recovered = 0
        /// The session's summary of recovered messages, once posted.
        var summary: (anchorID: UInt64, count: Int)?
    }

    /// Notes the authenticated session [client] runs, and this iPhone's clock when the store first sees it.
    private func noteSession(_ client: CommandClient) {
        guard client.connected, noticeSession?.number != client.sessionNumber else { return }
        noticeSession = NoticeSession(number: client.sessionNumber, startMs: nowMs())
    }

    /// What a new, unread, received `sms_event` of the current session is (RG18).
    private enum EventClass {
        /// Received during the session: notified at once.
        case live
        /// Received before the session, pushed at its start: listed, left to the recovery (`backlog`).
        case backlog
        /// Its date and its arrival disagree: notified at once while the session has posted fewer than
        /// `maxDoubtfulEventNotices` such notices, else backlog (or the session's summary: `eventNotice`).
        case doubtful
    }

    /// The gateway pushes, when a session becomes active, every SMS its observer has not reported yet as `sms_event`
    /// RECEIVED, before it answers the iPhone's first request: after a long time out of range, or at a new pairing, that
    /// is a backlog of messages received while no session ran, which must not reach the lock screen one by one. Two
    /// signals of this iPhone's tell it from a live SMS: where the event arrives (in the session's opening: before the
    /// session's first answer to a sync or fetch request, and at most `openingMaxMs` after the store first saw the
    /// session) and its gateway date against `liveFrom`. In the opening, an event dated before `liveFrom` is backlog;
    /// after it, an event dated at or after `liveFrom` is live. When the two disagree the event is doubtful: in the
    /// opening, an SMS received during a short link drop, or a backlog dated by a gateway clock ahead of this iPhone's;
    /// after it, a live SMS dated by a gateway clock behind this iPhone's, or the rest of a backlog the gateway pushes at
    /// a later provider change (more than its 200 rows at the start). In the pairing session (no mark from before it)
    /// everything in the opening is backlog: what the gateway held before the pairing is its history.
    private func eventClass(_ msg: SCv1_SmsMessage, session s: NoticeSession) -> EventClass {
        let now = nowMs()
        let opening = !s.answered && now >= s.startMs && now - s.startMs < Self.openingMaxMs
        let datedLive = msg.timestampMs >= liveFrom(sessionStart: s.startMs)
        guard opening else { return datedLive ? .live : .doubtful }
        let m = mark
        let pairingSession = m.syncedThrough == nil || m.floorMs >= s.startMs
        return datedLive && !pairingSession ? .doubtful : .backlog
    }

    /// The notice of a new, unread, received `sms_event` (RG18): live ones at once; doubtful ones at once within the
    /// session's `maxDoubtfulEventNotices`; backlog listed only (already done) and left to the recovery like a message
    /// whose event was lost (`backlog`): notified only if the gap fetch or the cursor sync brings it back above the
    /// mark, unread, at or after the pairing's floor, and then within the session's recovery bound. A doubtful event
    /// beyond the cap that is dated before the floor (after the opening: a live SMS dated by a gateway clock behind this
    /// iPhone's, near the pairing) would never pass that floor: it is counted in the session's summary at once instead.
    private func eventNotice(_ msg: SCv1_SmsMessage, sessionKnown: Bool) -> [PhoneNotice] {
        guard sessionKnown, var s = noticeSession else { return noticeOnce(msg) } // no session known (store tests)
        switch eventClass(msg, session: s) {
        case .live:
            return noticeOnce(msg)
        case .doubtful where s.doubtful < Self.maxDoubtfulEventNotices:
            let out = noticeOnce(msg)
            if !out.isEmpty {
                s.doubtful += 1
                noticeSession = s
            }
            return out
        case .doubtful where mark.syncedThrough != nil && msg.timestampMs < mark.floorMs:
            return summarize(msg, session: s)
        case .doubtful, .backlog:
            backlog[msg.id] = msg.timestampMs
            return []
        }
    }

    /// [msg] counted in the session's one summary (`PhoneNotice.messageSummary`: the recovery's, same anchor, posted
    /// again with the new count), unless it was notified before. Only for an event the recovery cannot take (dated
    /// before the floor): a page that brings it later finds it held and not backlog, and a later process finds it older
    /// than the floor, so it is never notified again.
    private func summarize(_ msg: SCv1_SmsMessage, session: NoticeSession) -> [PhoneNotice] {
        guard !mark.wasNotified(msg.id, timestampMs: msg.timestampMs) else { return [] }
        var s = session
        let summary = (anchorID: s.summary?.anchorID ?? msg.id, count: (s.summary?.count ?? 0) + 1)
        s.summary = summary
        noticeSession = s
        return [.messageSummary(count: summary.count, anchorID: summary.anchorID)]
    }

    /// The earliest gateway timestamp of an `sms_event` dated live in the session the store first saw at [start]
    /// (`eventClass`): the session's start less `liveEventGraceMs`, but never before the pairing: the mark's floor (its
    /// first full sync), or the session's start itself when the pairing has no mark yet or got it in this session.
    private func liveFrom(sessionStart start: UInt64) -> UInt64 {
        let m = mark
        let pairing = m.syncedThrough != nil ? min(m.floorMs, start) : start
        return max(start > Self.liveEventGraceMs ? start - Self.liveEventGraceMs : 0, pairing)
    }

    /// The notice of a message received by `sms_event`, unless it was notified before (also by an earlier process of
    /// the app: same id and timestamp); remembered in the mark until a page covers it.
    private func noticeOnce(_ msg: SCv1_SmsMessage) -> [PhoneNotice] {
        var m = mark
        guard !m.wasNotified(msg.id, timestampMs: msg.timestampMs) else { return [] }
        if msg.id > (stored(m).syncedThrough ?? 0) {
            m.notified.append(SmsNoticeMark.Notified(id: msg.id, timestampMs: msg.timestampMs))
            if m.notified.count > SmsNoticeMark.maxNotified { m.notified.removeFirst(m.notified.count - SmsNoticeMark.maxNotified) }
            setMark(m)
        }
        return [.message(id: msg.id, address: msg.address, body: msg.body)]
    }

    private var mark: SmsNoticeMark {
        if let loadedMark { return loadedMark }
        let m = noticeMarks.load() ?? SmsNoticeMark()
        loadedMark = m
        storedMark = m
        return m
    }

    /// Called when a gap fetch page or probe without `has_more` has put the mark at the gateway's newest row (its
    /// recovery posted): no history lies above the mark (`markTopsHistory`), and a floor ahead of this iPhone's clock
    /// (set while the clock was ahead, so above every message that arrives until the clock gets there) is pulled back
    /// to the clock, and stored. Every row above the mark is then inserted after this moment, so none is history of the
    /// first full sync, whatever the clock reads. Never while the mark may be below history: a clock reading before the
    /// pairing (set back by hand, reset) would open it.
    private func pullFloorBackIfAhead() {
        markTopsHistory = true
        var m = mark
        let now = nowMs()
        guard m.syncedThrough != nil, m.floorMs > now else { return }
        m.floorMs = now
        setMark(m)
    }

    /// What the file keeps: the mark held back below a recovery not posted yet, so a process that ends before posting
    /// leaves those messages above the stored mark and the next one recovers them; notified ids at or below it dropped.
    private func stored(_ m: SmsNoticeMark) -> SmsNoticeMark {
        var s = m
        if let low = recovery.lowestID, let t = s.syncedThrough { s.syncedThrough = min(t, low - 1) } // low ≥ 1
        if let t = s.syncedThrough { s.notified.removeAll { $0.id <= t } }
        return s
    }

    private func setMark(_ m: SmsNoticeMark) {
        _ = mark // read the stored one first
        let s = stored(m)
        var current = m
        current.notified = s.notified
        loadedMark = current
        guard s != storedMark else { return }
        storedMark = s
        if s.isEmpty { noticeMarks.clear() } else { noticeMarks.save(s) }
    }

    /// No mark, no recovery waiting, no gap fetch until a new mark is set: the stored file goes too.
    private func forgetMark() {
        loadedMark = SmsNoticeMark()
        storedMark = SmsNoticeMark()
        noticeMarks.clear()
        recovery = Recovery()
        // Its requests' answers are ignored: rows of the forgotten mark's history, which would otherwise be listed, and
        // "Load older" would start below them (WS-I §8.13); the new first full sync lists what is in its window. The
        // session's allowance is not renewed.
        gap = GapFetch(session: gap.session, requests: gap.requests.mapValues { _ in .stale }, pages: gap.pages, probes: gap.probes)
        markTopsHistory = false // a new first full sync sets a new mark; its gap fetch shows where history ends again
        // What "Load older" learnt about the gateway's ids below may not hold for its history now; a late answer is shown.
        // The rest of a range cut short is still asked first: the rows below it are listed, so a tap would start below them.
        older = OlderFetch(session: older.session, requests: older.requests, pending: older.pending)
    }

    /// Shows page rows in the list (bounded by `trim`).
    private func list(_ rows: [SCv1_SmsMessage]) {
        for m in rows { put(m) }
        trim()
    }

    private func put(_ m: SCv1_SmsMessage) {
        messages[m.id] = m
        if !m.operationID.isEmpty { outgoing.removeAll { $0.operationID == m.operationID } }
    }

    private func trim() {
        guard messages.count > Self.maxMessages else { return }
        let drop = messages.values.sorted(by: Self.older).prefix(messages.count - Self.maxMessages)
        for m in drop {
            messages[m.id] = nil
            backlog[m.id] = nil
        }
    }

    static func older(_ a: SCv1_SmsMessage, _ b: SCv1_SmsMessage) -> Bool {
        a.timestampMs != b.timestampMs ? a.timestampMs < b.timestampMs : a.id < b.id
    }

    static func olderEntry(_ a: SCv1_CallLogEntry, _ b: SCv1_CallLogEntry) -> Bool {
        a.startedMs != b.startedMs ? a.startedMs < b.startedMs : a.id < b.id
    }

    // MARK: This iPhone's sends

    /// The user tapped send and the client accepted the command (it has its operation id).
    public func addOutgoing(_ o: OutgoingMessage) {
        guard !outgoing.contains(where: { $0.operationID == o.operationID }) else { return }
        if messages.values.contains(where: { $0.operationID == o.operationID }) { return }
        outgoing.append(o)
        if outgoing.count > Self.maxOutgoing { outgoing.removeFirst(outgoing.count - Self.maxOutgoing) }
    }

    // MARK: Views

    public var conversations: [Conversation] {
        readState.prepare()
        var groups: [String: [ThreadItem]] = [:]
        for m in messages.values { groups[PhoneFormat.matchKey(m.address), default: []].append(.listed(m)) }
        for o in outgoing { groups[PhoneFormat.matchKey(o.address), default: []].append(.outgoing(o)) }
        return groups.map { key, items in
            let sorted = items.sorted(by: Self.itemOrder)
            let last = sorted.last!
            let address: String
            switch last {
            case .listed(let m): address = m.address
            case .outgoing(let o): address = o.address
            }
            let unread = items.filter { if case .listed(let m) = $0 { return readState.isUnread(m) } else { return false } }.count
            return Conversation(id: key, address: address, lastTimestampMs: last.timestampMs,
                                preview: MessageText.preview(last.body), unread: unread)
        }.sorted { $0.lastTimestampMs != $1.lastTimestampMs ? $0.lastTimestampMs > $1.lastTimestampMs : $0.id < $1.id }
    }

    /// The thread of conversation [id], oldest first.
    public func thread(_ id: String) -> [ThreadItem] {
        var items: [ThreadItem] = messages.values.filter { PhoneFormat.matchKey($0.address) == id }.map { .listed($0) }
        items += outgoing.filter { PhoneFormat.matchKey($0.address) == id }.map { .outgoing($0) }
        return items.sorted(by: Self.itemOrder)
    }

    static func itemOrder(_ a: ThreadItem, _ b: ThreadItem) -> Bool {
        a.timestampMs != b.timestampMs ? a.timestampMs < b.timestampMs : a.id < b.id
    }

    /// The call log, newest first.
    public var recents: [SCv1_CallLogEntry] { callLog.values.sorted(by: Self.olderEntry).reversed() }

    // MARK: NF-3: read state and the badge

    /// The badge's counts now (`ReadState.counts`): received texts held and unread on both phones, missed calls not seen
    /// here. Also what the UI shell's tab badges can show (D17: Messages, Phone).
    public var badgeCounts: BadgeCounts { readState.counts(messages.values) }

    /// The read state follows the screens ([visible]: conversations whose thread is on screen with the app in front;
    /// [missedLists]: the lists of missed calls on screen, `ShownScreens.visibleMissedLists`) and the store's texts
    /// (`ReadState.refresh`).
    public func refreshReadState(visible: Set<String>, missedLists: Set<MissedCallsList>) -> ReadState.Refresh {
        readState.refresh(messages.values, visible: visible, missedLists: missedLists)
    }

    /// `refreshReadState` with the call log's list on display ([missedListOpened]) or no missed-calls list.
    public func refreshReadState(visible: Set<String>, missedListOpened: Bool) -> ReadState.Refresh {
        refreshReadState(visible: visible, missedLists: missedListOpened ? [.callLog] : [])
    }

    /// Owner decision D38 item 3: missed calls not seen here whose call this store no longer holds (`missedCalls` is
    /// memory only, so these were noted by an earlier process). The shell's list of missed calls shows them as one line
    /// under its rows, so that the list shows every missed call not seen (`ReadState.missedCallsSeen(in:)`).
    public var unseenMissedCallsNotHeld: Int {
        let held = Set(missedCalls.map(\.callRef))
        return readState.unseenCallRefs.filter { !held.contains($0) }.count
    }

    /// The gateway ids of the received texts held in conversation [id] (`Conversation.id`): the notices that go when its
    /// thread is opened (`ReadNotices.conversation`), also those posted in the shared thread.
    public func receivedIDs(conversation id: String) -> Set<UInt64> {
        Set(messages.values.filter { $0.box == .inbox && PhoneFormat.matchKey($0.address) == id }.map(\.id))
    }

    /// NF-3: whether [n] still tells the person something once the read state has followed the screens
    /// (`refreshReadState`): a text not read (here or on the Android phone), a missed call not seen (with no reference
    /// it cannot be seen: always), the summary of recovered texts unless the texts are known and none is unread. One read
    /// or seen as it came in gets no notice.
    public func needsPosting(_ n: PhoneNotice) -> Bool {
        switch n {
        case .message(let id, _, _): return !receivedRead(id)
        case .missedCall(let ref, _): return ref.isEmpty || readState.isUnseen(ref)
        case .messageSummary: return !readState.textsKnown || badgeCounts.unreadTexts > 0
        }
    }

    /// The held received text [id] is read (on the Android phone, or here); false when it is not held. Also what the
    /// sweep of notices asks (`ReadNotices.sweep`).
    public func receivedRead(_ id: UInt64) -> Bool {
        guard let m = messages[id], m.box == .inbox else { return false }
        readState.prepare()
        return !readState.isUnread(m)
    }

    // MARK: Contacts

    /// The name for [number]: the Android phone's contacts first, then this iPhone's own (`localNames`, when the person
    /// turned them on); nil when no contact has the number (`ContactNumberMatch`: the same number in any notation,
    /// national numbers under `numberRegion`; never a shared suffix alone).
    public func name(for number: String) -> String? {
        guard !number.isEmpty else { return nil }
        return names.name(for: number) ?? localNames.name(for: number)
    }

    /// This iPhone's own contact names (`localNames`), read by the App while the person has that turned on; an empty
    /// index when it is off or Contacts access is not given.
    public func setLocalNames(_ index: ContactNameIndex) {
        localNames = index
    }

    /// Contacts for the list: starred first, then by name.
    public var contactList: [SCv1_Contact] {
        contacts.values.sorted {
            if $0.starred != $1.starred { return $0.starred }
            let a = Self.title($0), b = Self.title($1)
            return a.localizedCaseInsensitiveCompare(b) == .orderedAscending || (a == b && $0.id < $1.id)
        }
    }

    /// The contact's name, else its organization, else its first number.
    public static func title(_ c: SCv1_Contact) -> String {
        if !c.displayName.isEmpty { return c.displayName }
        if !c.organization.isEmpty { return c.organization }
        return c.phones.first?.number ?? ""
    }

    /// A stored number without its pause / extension part (`,` or `;` and what follows), as it is dialled.
    public static func dialPart(_ stored: String) -> String {
        String(stored.split(whereSeparator: { $0 == "," || $0 == ";" }).first ?? "")
    }

    /// The name index of the Android phone's contacts, lowest gateway id first. A contact with neither a name nor an
    /// organization names no number (its title would be one of its numbers, maybe not the one shown).
    private func reindexNames() {
        let entries = contacts.values.sorted(by: { $0.id < $1.id }).compactMap { c -> ContactNameIndex.Entry? in
            let name = c.displayName.isEmpty ? c.organization : c.displayName
            return name.isEmpty ? nil : ContactNameIndex.Entry(name: name, numbers: c.phones.map { Self.dialPart($0.number) })
        }
        names = ContactNameIndex(entries, region: numberRegion)
    }

    /// Unpair, a new pairing, or "delete local data": everything the Android phone gave goes, the stored SMS notice mark
    /// and NF-3's read marks too (the app sets the badge to 0). This iPhone's own contact names (`localNames`) stay: they
    /// are no copy of the Android phone's data.
    public func clear() {
        contacts.removeAll()
        names = ContactNameIndex(region: numberRegion)
        messages.removeAll()
        backlog.removeAll()
        outgoing.removeAll()
        callLog.removeAll()
        missedCalls.removeAll()
        noticedCalls.removeAll()
        forgetMark() // the stored SMS notice mark goes with the pairing
        readState.clear() // NF-3: the read marks and the unseen missed calls too
        older = OlderFetch(session: older.session, requests: older.requests) // and all "Load older" knew of its ids
        seenSms = false // what was seen was the earlier phone's (`PhoneCenter.clear()` renews its `SyncWindow` too)
        smsCursorPaged = false
        markRowGone = false
    }
}
