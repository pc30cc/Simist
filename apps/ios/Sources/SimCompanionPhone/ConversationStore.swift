// The iPhone's view of the gateway's SMS and call log (WS-I): built from `sms_page`, `sms_event`, `call_log_page` and
// `missed_call` bodies received over the authenticated link, plus the messages sent from this iPhone that the
// gateway has not listed yet. In memory only (PRIVACY: lost when the app ends; never logged; cleared on unpair), except
// the SMS notice mark (`SmsNoticeMark`: gateway ids and times, no content), which outlives the process so that a message
// recovered after a relaunch is still notified.

import Foundation
import SimCompanionCommands
import SimCompanionProtocol

/// Something the user is told about with a local notification. Built only from data of an authenticated session.
public enum PhoneNotice: Equatable, Sendable {
    /// A received SMS (gateway id, sender address, text): from its `sms_event`, or recovered by a page.
    case message(id: UInt64, address: String, body: String)
    /// More received SMS recovered at once than get a notice each (`ConversationStore.maxRecoveredNotices`): how many
    /// others, posted once per recovery ([anchorID]: the lowest gateway id of that recovery). No number, no text.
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
    public let unread: Int
}

public final class ConversationStore {
    /// Upper bounds, so a long history cannot grow memory without limit; the oldest are dropped first.
    public static let maxMessages = 5_000
    public static let maxCallLog = 500
    public static let maxContacts = 5_000
    static let maxRemembered = 256

    public private(set) var messages: [UInt64: SCv1_SmsMessage] = [:]
    public private(set) var outgoing: [OutgoingMessage] = []
    public private(set) var callLog: [UInt64: SCv1_CallLogEntry] = [:]
    /// Missed calls the gateway reported while the link was up (newest last; also in the call log after a sync).
    public private(set) var missedCalls: [SCv1_MissedCall] = []
    private var noticedCalls: [Data] = []
    /// The Android phone's contacts (`contacts_page`), by gateway id. Memory only, never logged.
    public private(set) var contacts: [UInt64: SCv1_Contact] = [:]
    /// `PhoneFormat.matchKey` of each stored number → the contact's name.
    private var names: [String: String] = [:]

    /// At most this many messages of one recovery get a notice each: the newest, by gateway id. The others are counted
    /// in one summary notice. A recovery is posted once, at its end (`postRecovery`), so a large one makes at most
    /// `maxRecoveredNotices` + 1 entries and alerts, whatever the number of pages.
    public static let maxRecoveredNotices = 3
    /// Gap fetch pages asked for in one session at most (50 messages each); more wait for the next session.
    public static let maxGapPagesPerSession = 10
    /// A gap fetch without a page or error after this long may be asked again (as `SyncPacer.timeoutMs`).
    public static let gapFetchTimeoutMs: UInt64 = 15_000

    private let noticeMarks: SmsNoticeMarkStore
    private let nowMs: () -> UInt64
    /// The mark as this process knows it (nil: not read yet; read at first use, after the first unlock).
    private var loadedMark: SmsNoticeMark?
    /// What was last read from or written to `noticeMarks`: the mark, held back below a recovery not posted yet.
    private var storedMark = SmsNoticeMark()
    /// The first full sync under way (no mark yet): its highest id and this iPhone's clock at its first page. Memory only.
    private var firstSync: (highest: UInt64, startedMs: UInt64)?
    /// Recovered messages not posted yet (memory only, like every message here).
    private var recovery = Recovery()
    /// The fetch of the rows above the mark (`fetchGapIfDue`), once per session.
    private var gap = GapFetch()

    /// [noticeMarks]: where the SMS notice mark is kept across launches (the app: `SmsNoticeMarkFile`). [nowMs]: this
    /// iPhone's wall clock (ms since 1970): the time floor of a first full sync and the gap fetch's time-out.
    public init(noticeMarks: SmsNoticeMarkStore = MemorySmsNoticeMarkStore(),
                nowMs: @escaping () -> UInt64 = { UInt64(max(0, Date().timeIntervalSince1970 * 1000)) }) {
        self.noticeMarks = noticeMarks
        self.nowMs = nowMs
    }

    // MARK: Inbound

    /// The app's entry (`PhoneCenter`): [client] says whether this is the stored pairing's authenticated session and
    /// which of its sync requests [e] answers. Call it before `client.receive(e)`, which forgets the request.
    @discardableResult
    public func observe(_ e: SCv1_Envelope, client: CommandClient) -> [PhoneNotice] {
        observe(e, authenticated: client.connected, answers: client.syncDataset(answering: e.correlationID))
    }

    /// Applies one gateway envelope. [authenticated] must be true only on the stored pairing's authenticated session
    /// (`CommandClient.connected`); otherwise nothing is applied and nothing is notified. [answers]: the dataset of the
    /// cursor sync request [e] answers (`CommandClient.syncDataset(answering:)`), nil when it answers none; an answer to
    /// the store's own gap fetch (`fetchGapIfDue`) is known by its correlation.
    /// Returns what the user should be told now: a newly received inbox message (from its `sms_event`, or recovered by
    /// a page of the SMS sync or of the gap fetch: see `recover`), never one already held or notified; or a missed call
    /// not seen before.
    @discardableResult
    public func observe(_ e: SCv1_Envelope, authenticated: Bool, answers: SCv1_SyncDataset? = nil) -> [PhoneNotice] {
        guard authenticated else { return [] }
        switch e.body {
        case .smsPage(let p)?:
            var seen = Set<UInt64>()
            let fresh = p.messages.filter { messages[$0.id] == nil && seen.insert($0.id).inserted } // not held before
            for m in p.messages { put(m) }
            trim()
            if answersGapFetch(e.correlationID) { return gapPage(p, fresh: fresh) }
            if answers == .sms { return syncPage(p, fresh: fresh) }
        case .smsEvent(let ev)?:
            switch ev.kind {
            case .received, .changed:
                let isNew = messages[ev.message.id] == nil
                put(ev.message)
                trim()
                if ev.kind == .received, isNew, ev.message.box == .inbox, !ev.message.read {
                    return noticeOnce(ev.message)
                }
            case .removed:
                messages[ev.removedID] = nil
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
            return [.missedCall(ref: m.callRef, number: m.presentation == .allowed ? m.number : "")]
        case .error(let r)?:
            // The gap fetch refused (e.g. permission revoked): it is over for this session; post what it found.
            if answersGapFetch(e.correlationID) { return gapEnded() }
            // The gateway cannot resume the SMS sync (MESSAGES.md §5.3: unknown, expired, history deleted, store reset):
            // the client starts again from an empty cursor. The mark may not match that history: forget it, so the new
            // sync is a first full sync (silent) and sets a new mark at its end.
            if r.code == .cursorInvalid, answers == .sms { forgetMark() }
        default:
            break
        }
        return []
    }

    // MARK: Notices for messages recovered by the sync

    /// A page of the SMS cursor sync. The first full sync of a pairing (no mark: a fresh pairing, a reinstall, after
    /// CURSOR_INVALID) is history: nothing is notified, and the mark is set when its last page (no `has_more`) arrives:
    /// to its highest id, with this iPhone's clock at its first page as the time floor. The floor matters because the
    /// gateway can end that sync early (it applies the 90-day window after its row limit: a windowed first page can be
    /// empty with `has_more` false), leaving the id mark below history the iPhone never received; that history is older
    /// than the floor, so it stays silent when a later sync walks it. Once a mark exists, a page's messages may be
    /// recovered (`recover`) and the mark moves to the page's highest id.
    private func syncPage(_ p: SCv1_SmsPage, fresh: [SCv1_SmsMessage]) -> [PhoneNotice] {
        var m = mark
        let highest = p.messages.map(\.id).max() ?? 0
        if let through = m.syncedThrough {
            recover(fresh, mark: m)
            m.syncedThrough = max(through, highest)
        } else {
            let started = firstSync?.startedMs ?? nowMs()
            let top = max(firstSync?.highest ?? 0, highest)
            firstSync = (top, started)
            if !p.hasMore_p {
                m.syncedThrough = top
                m.floorMs = started
                firstSync = nil
                gap.done = true // nothing above what this session's first full sync just delivered
            }
        }
        setMark(m)
        // The sync ended: post its recovery, unless the gap fetch is under way (it posts at its own end).
        return !p.hasMore_p && !gapUnderWay ? postRecovery() : []
    }

    /// A page of the gap fetch: rows above the mark, oldest first. The last one (no `has_more`, or the session's page
    /// cap) posts the recovery; so does a late answer to a request that timed out after the fetch ended.
    private func gapPage(_ p: SCv1_SmsPage, fresh: [SCv1_SmsMessage]) -> [PhoneNotice] {
        var m = mark
        if let through = m.syncedThrough {
            recover(fresh, mark: m)
            m.syncedThrough = max(through, p.messages.map(\.id).max() ?? 0)
            setMark(m)
        }
        if !gap.done, p.hasMore_p, gap.pages < Self.maxGapPagesPerSession { return [] } // `fetchGapIfDue` asks again
        return gapEnded()
    }

    /// The gap fetch is over for this session (its last page, the page cap, or an error answering it).
    private func gapEnded() -> [PhoneNotice] {
        gap.done = true
        return postRecovery()
    }

    /// Adds to the recovery each page message that is new to this iPhone ([fresh]: not held before the page), received
    /// (inbox), unread, inserted after the newest row this iPhone knew (gateway id above the mark: ids are the gateway's
    /// row ids, in insertion order), not older than the pairing's first full sync (timestamp at or after the floor), and
    /// not notified from its `sms_event` (same id and timestamp). This is how a message whose event was lost at a link
    /// drop, or while the app was not running, is still notified, once.
    private func recover(_ fresh: [SCv1_SmsMessage], mark m: SmsNoticeMark) {
        guard let through = m.syncedThrough else { return }
        for msg in fresh where msg.id > through && msg.box == .inbox && !msg.read && msg.timestampMs >= m.floorMs
            && !m.wasNotified(msg.id, timestampMs: msg.timestampMs) {
            recovery.add(msg)
        }
    }

    /// The recovery's notices, once: the summary first, so the newest message ends on top. The stored mark is no longer
    /// held back below it.
    private func postRecovery() -> [PhoneNotice] {
        let out = recovery.notices()
        recovery = Recovery()
        setMark(mark)
        return out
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
    /// with nothing and `has_more` false). The app calls this whenever the client may sync; it sends at most one request
    /// at a time, at most `maxGapPagesPerSession` per session. True when it sent one.
    @discardableResult
    public func fetchGapIfDue(client: CommandClient) -> Bool {
        guard client.connected else { return false }
        if gap.session != client.sessionNumber { gap = GapFetch(session: client.sessionNumber) } // requests die with a session
        guard !gap.done, let through = mark.syncedThrough, through < UInt64(Int64.max) else { return false }
        if let last = gap.requests.last, client.fetchDataset(answering: last) != nil,
           nowMs() < gap.sentMs + Self.gapFetchTimeoutMs { return false } // in flight
        guard gap.pages < Self.maxGapPagesPerSession else { return false }
        guard let id = client.requestFetch(.sms, ranges: [(through + 1)...UInt64(Int64.max)]) else { return false }
        gap.requests.append(id) // an earlier one that timed out may still be answered: its page counts too
        gap.sentMs = nowMs()
        gap.pages += 1
        return true
    }

    private struct GapFetch {
        var session: UInt64 = 0
        /// Message ids of this session's requests not answered yet, newest last.
        var requests: [Data] = []
        var sentMs: UInt64 = 0
        var pages = 0
        /// Nothing more to fetch in this session.
        var done = false
    }

    private var gapUnderWay: Bool { !gap.done && !gap.requests.isEmpty }

    /// [correlation] answers one of this session's gap fetch requests; it is then no longer waited for.
    private func answersGapFetch(_ correlation: Data) -> Bool {
        guard !correlation.isEmpty, let i = gap.requests.firstIndex(of: correlation) else { return false }
        gap.requests.remove(at: i)
        return true
    }

    // MARK: Event notices and the stored mark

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

    /// No mark, no first full sync under way, no recovery waiting, no gap fetch: the stored file goes too.
    private func forgetMark() {
        loadedMark = SmsNoticeMark()
        storedMark = SmsNoticeMark()
        noticeMarks.clear()
        firstSync = nil
        recovery = Recovery()
        gap = GapFetch(session: gap.session)
    }

    private func put(_ m: SCv1_SmsMessage) {
        messages[m.id] = m
        if !m.operationID.isEmpty { outgoing.removeAll { $0.operationID == m.operationID } }
    }

    private func trim() {
        guard messages.count > Self.maxMessages else { return }
        let drop = messages.values.sorted(by: Self.older).prefix(messages.count - Self.maxMessages)
        for m in drop { messages[m.id] = nil }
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
    }

    // MARK: Views

    public var conversations: [Conversation] {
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
            let unread = items.filter { if case .listed(let m) = $0 { return m.box == .inbox && !m.read } else { return false } }.count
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

    // MARK: Contacts

    /// The name the Android phone's contacts give [number], if one matches (same last ten digits).
    public func name(for number: String) -> String? {
        guard !number.isEmpty else { return nil }
        return names[PhoneFormat.matchKey(number)]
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

    private func reindexNames() {
        names.removeAll()
        for c in contacts.values.sorted(by: { $0.id < $1.id }) {
            let t = Self.title(c)
            for ph in c.phones {
                let key = PhoneFormat.matchKey(Self.dialPart(ph.number))
                if key.hasPrefix("n:"), key.count > 2, names[key] == nil { names[key] = t }
            }
        }
    }

    /// Unpair, a new pairing, or "delete local data": everything goes, the stored SMS notice mark too.
    public func clear() {
        contacts.removeAll()
        names.removeAll()
        messages.removeAll()
        outgoing.removeAll()
        callLog.removeAll()
        missedCalls.removeAll()
        noticedCalls.removeAll()
        forgetMark() // the stored SMS notice mark goes with the pairing
    }
}
