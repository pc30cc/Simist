// The iPhone's view of the gateway's SMS and call log (WS-I): built from `sms_page`, `sms_event`, `call_log_page` and
// `missed_call` bodies received over the authenticated link, plus the messages sent from this iPhone that the
// gateway has not listed yet. In memory only (PRIVACY: lost when the app ends; never logged; cleared on unpair).

import Foundation
import SimCompanionProtocol

/// Something the user is told about with a local notification. Built only from data of an authenticated session.
public enum PhoneNotice: Equatable, Sendable {
    /// A received SMS (gateway id, sender address, text).
    case message(id: UInt64, address: String, body: String)
    /// An incoming call that ended unanswered (call ref; number empty unless presentation is ALLOWED).
    case missedCall(ref: Data, number: String)

    /// The notification's identifier: ids only, never a number or a text.
    public var identifier: String {
        switch self {
        case .message(let id, _, _): return "sms-\(id)"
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

    public init() {}

    // MARK: Inbound

    /// Applies one gateway envelope. [authenticated] must be true only on the stored pairing's authenticated session
    /// (`CommandClient.connected`); otherwise nothing is applied and nothing is notified.
    /// Returns what the user should be told now: a newly received inbox message (not one from a sync page, not an id
    /// already held) or a missed call not seen before.
    @discardableResult
    public func observe(_ e: SCv1_Envelope, authenticated: Bool) -> [PhoneNotice] {
        guard authenticated else { return [] }
        switch e.body {
        case .smsPage(let p)?:
            for m in p.messages { put(m) }
            trim()
        case .smsEvent(let ev)?:
            switch ev.kind {
            case .received, .changed:
                let isNew = messages[ev.message.id] == nil
                put(ev.message)
                trim()
                if ev.kind == .received, isNew, ev.message.box == .inbox, !ev.message.read {
                    return [.message(id: ev.message.id, address: ev.message.address, body: ev.message.body)]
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
        default:
            break
        }
        return []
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

    /// Unpair or "delete local data": everything goes.
    public func clear() {
        contacts.removeAll()
        names.removeAll()
        messages.removeAll()
        outgoing.removeAll()
        callLog.removeAll()
        missedCalls.removeAll()
        noticedCalls.removeAll()
    }
}
