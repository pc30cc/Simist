// The iPhone's view of the gateway's SMS and call log (WS-I): built from `sms_page`, `sms_event`, `call_log_page` and
// `missed_call` bodies received over the authenticated link, plus the messages sent from this iPhone that the
// gateway has not listed yet. In memory only (PRIVACY: lost when the app ends; never logged; cleared on unpair), except
// the SMS notice mark (`SmsNoticeMark`: gateway ids only), which outlives the process so that a message recovered by the
// sync after a relaunch is still notified.

import Foundation
import SimCompanionCommands
import SimCompanionProtocol

/// Something the user is told about with a local notification. Built only from data of an authenticated session.
public enum PhoneNotice: Equatable, Sendable {
    /// A received SMS (gateway id, sender address, text): from its `sms_event`, or recovered by a sync page.
    case message(id: UInt64, address: String, body: String)
    /// More received SMS recovered by one sync than get a notice each (`ConversationStore.maxRecoveredNotices`): how
    /// many, under one identifier per sync ([anchorID]: the gateway id of the first one counted). No number, no text.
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

    /// At most this many messages recovered by one sync (its pages up to one without `has_more`) get a notice each;
    /// the others are counted in one summary notice for that sync, posted again with the new count under the same
    /// identifier, so a large recovery cannot flood the lock screen.
    public static let maxRecoveredNotices = 3
    private let noticeMarks: SmsNoticeMarkStore
    /// The mark as last loaded or stored (nil: not read yet; read at first use, after the first unlock).
    private var loadedMark: SmsNoticeMark?
    /// The highest gateway id of the first full sync under way (no mark yet); memory only.
    private var firstSyncHighest: UInt64?
    /// The current sync's individual recovered notices and its summary (reset by a page without `has_more`).
    private var syncNotices = 0
    private var syncSummary: (anchorID: UInt64, count: Int)?

    /// [noticeMarks]: where the SMS notice mark is kept across launches (the app: `SmsNoticeMarkFile`).
    public init(noticeMarks: SmsNoticeMarkStore = MemorySmsNoticeMarkStore()) {
        self.noticeMarks = noticeMarks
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
    /// cursor sync request [e] answers (`CommandClient.syncDataset(answering:)`), nil when it answers none.
    /// Returns what the user should be told now: a newly received inbox message (from its `sms_event`, or recovered by
    /// a page of the SMS sync: see `smsSyncPage`), never one already held or notified; or a missed call not seen before.
    @discardableResult
    public func observe(_ e: SCv1_Envelope, authenticated: Bool, answers: SCv1_SyncDataset? = nil) -> [PhoneNotice] {
        guard authenticated else { return [] }
        switch e.body {
        case .smsPage(let p)?:
            var seen = Set<UInt64>()
            let fresh = p.messages.filter { messages[$0.id] == nil && seen.insert($0.id).inserted } // not held before
            for m in p.messages { put(m) }
            trim()
            if answers == .sms { return smsSyncPage(p, fresh: fresh) }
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
    /// CURSOR_INVALID) is history: nothing is notified, and the mark is set to its highest id when its last page (no
    /// `has_more`) arrives. After that, a page's message is notified when it is new to this iPhone (not held before
    /// the page, not notified before), received (inbox), unread, and above the mark (inserted after the newest message
    /// this iPhone knew: gateway ids are the gateway's row ids, in insertion order, and the cursor walks them in that
    /// order); the mark then moves to the page's highest id. This is how a message whose `sms_event` was lost at a link
    /// drop, or while the app was not running, is still notified (once), with at most `maxRecoveredNotices` each.
    private func smsSyncPage(_ p: SCv1_SmsPage, fresh: [SCv1_SmsMessage]) -> [PhoneNotice] {
        var m = mark
        let highest = p.messages.map(\.id).max() ?? 0
        var out: [PhoneNotice] = []
        if let through = m.syncedThrough {
            let recovered = fresh.filter { $0.id > through && $0.box == .inbox && !$0.read && !m.notified.contains($0.id) }
            out = recoveredNotices(recovered.sorted { $0.id < $1.id })
            m.syncedThrough = max(through, highest)
        } else {
            firstSyncHighest = max(firstSyncHighest ?? 0, highest)
            if !p.hasMore_p {
                m.syncedThrough = firstSyncHighest
                firstSyncHighest = nil
            }
        }
        if let through = m.syncedThrough { m.notified.removeAll { $0 <= through } }
        setMark(m)
        if !p.hasMore_p { // this sync ended: the next one has its own notices
            syncNotices = 0
            syncSummary = nil
        }
        return out
    }

    /// [recovered] oldest first: a notice each for the newest that fit this sync's `maxRecoveredNotices`; the others
    /// are counted in the sync's summary notice. The summary comes first, so the newest message ends up on top.
    private func recoveredNotices(_ recovered: [SCv1_SmsMessage]) -> [PhoneNotice] {
        guard !recovered.isEmpty else { return [] }
        let each = recovered.suffix(max(0, Self.maxRecoveredNotices - syncNotices))
        let counted = recovered.dropLast(each.count)
        syncNotices += each.count
        var out: [PhoneNotice] = []
        if let first = counted.first {
            let summary = (anchorID: syncSummary?.anchorID ?? first.id, count: (syncSummary?.count ?? 0) + counted.count)
            syncSummary = summary
            out.append(.messageSummary(count: summary.count, anchorID: summary.anchorID))
        }
        return out + each.map { .message(id: $0.id, address: $0.address, body: $0.body) }
    }

    /// The notice of a message received by `sms_event`, unless it was notified before (also by an earlier process of
    /// the app); remembered in the mark until a sync page covers it.
    private func noticeOnce(_ msg: SCv1_SmsMessage) -> [PhoneNotice] {
        var m = mark
        guard !m.notified.contains(msg.id) else { return [] }
        if msg.id > (m.syncedThrough ?? 0) {
            m.notified.append(msg.id)
            if m.notified.count > SmsNoticeMark.maxNotified { m.notified.removeFirst(m.notified.count - SmsNoticeMark.maxNotified) }
            setMark(m)
        }
        return [.message(id: msg.id, address: msg.address, body: msg.body)]
    }

    private var mark: SmsNoticeMark {
        if let loadedMark { return loadedMark }
        let m = noticeMarks.load() ?? SmsNoticeMark()
        loadedMark = m
        return m
    }

    private func setMark(_ m: SmsNoticeMark) {
        guard m != mark else { return }
        loadedMark = m
        if m.isEmpty { noticeMarks.clear() } else { noticeMarks.save(m) }
    }

    /// No mark, no first full sync under way, no sync notices: the stored file goes too, whatever it held.
    private func forgetMark() {
        loadedMark = SmsNoticeMark()
        noticeMarks.clear()
        firstSyncHighest = nil
        syncNotices = 0
        syncSummary = nil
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
