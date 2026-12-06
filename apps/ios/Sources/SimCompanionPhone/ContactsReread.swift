import Foundation
import SimCompanionProtocol

/// The complete re-read of the Android phone's contacts behind switch 3 (MESSAGES.md §5.3, "Companion behaviour: the
/// contacts list for the Contacts app"). An explicit fetch of every id (`fetch_ids` [1, 2^63 - 1]), then from the last
/// id + 1, page after page, until a page has no `has_more`. Only a complete read is handed to `ProvidedContactsPlanner`:
/// an `ErrorReport` (PERMISSION_REVOKED: Android's contacts permission revoked), the end of the session, or a malformed
/// answer drop it, and the stored list stays as it is. `reconcile_request` is not used for contacts: it sees no edits,
/// and an aggregate id that Android moved would read as a deletion.
///
/// Two steps per request, so that sending (which can end the session, and so call back into the caller) never runs
/// inside a mutation of this value: `start(session:nowMs:)` / `observe(_:session:)` say which range to fetch, the caller
/// sends it, then tells `sent(_:nowMs:)` the request's message id.
///
/// The first request of a read waits for the session's authorization: the gateway answers commands only once it has
/// activated the session, and ends its activation with a `device_status` (a status from an earlier session does not
/// count; sessions are told apart by `CommandClient.sessionNumber`). Each request is given `requestTimeoutMs` for its
/// answer (as `SyncPacer`); `tick(nowMs:)` then ends the read as interrupted and wants it again. A gap in `event_seq`
/// (`sms_event`, `dataset_changed`) may hide a lost `dataset_changed(CONTACTS)`, so it wants a re-read too.
public struct ContactsReread: Sendable {
    /// A list older than this is read again when a session starts.
    public static let staleAfterMs: UInt64 = 7 * 24 * 60 * 60 * 1000
    public static let pageSize: UInt32 = 50
    /// How long one request may wait for its answer (monotonic ms), as `SyncPacer.timeoutMs`.
    public static let requestTimeoutMs: UInt64 = 15_000
    static let lastID = UInt64(Int64.max) // the gateway reads ids as signed 64-bit row ids

    public enum Failure: String, Equatable, Sendable {
        /// The gateway answered with an error (PERMISSION_REVOKED when its contacts read is refused).
        case refused
        /// The session ended, or the next request could not be sent.
        case interrupted
        /// A page with `has_more` but no row above the requested start.
        case malformed
    }

    public enum Outcome: Equatable, Sendable {
        case complete([SCv1_Contact])
        case failed(Failure)
    }

    public enum Action: Equatable, Sendable {
        case none
        /// Send `sync_request.fetch_ids` with this one range now, then call `sent(_:)`.
        case fetch(ClosedRange<UInt64>)
        case finished(Outcome)
    }

    /// A re-read is due (switch turned on, `dataset_changed(CONTACTS)`, pull to refresh, a stale list at session start,
    /// a read cut by the end of a session).
    public private(set) var wanted = false
    private var request: Data?
    /// A range was handed out and its message id is awaited (`sent`); `continuing`: it is not the read's first.
    private var sending = false
    private var continuing = false
    private var from: UInt64 = 1
    private var collected: [SCv1_Contact] = []
    /// When the request in flight was sent (monotonic ms).
    private var sentAtMs: UInt64 = 0
    /// The session whose `device_status` came (its authorization is complete), and whether that gateway serves contacts.
    private var authorizedSession: UInt64?
    private var serves = false
    /// The last `event_seq` of the session `eventSession`.
    private var lastEventSeq: UInt64?
    private var eventSession: UInt64?

    public init() {}

    public var reading: Bool { request != nil || sending }

    /// When the request in flight times out (monotonic ms); nil when none is in flight.
    public var deadlineMs: UInt64? { request == nil ? nil : sentAtMs + Self.requestTimeoutMs }

    public mutating func want() { wanted = true }

    /// Switch off or Unpair: nothing wanted, nothing in flight (a late answer is ignored). The session's authorization
    /// stays known (the switch may be turned on again in the same session); `sessionEnded()` forgets it.
    public mutating func reset() {
        wanted = false
        request = nil
        sending = false
        collected = []
    }

    /// Whether a session's start should read the list again: none stored, older than `staleAfterMs`, or the clock went
    /// back since it was read.
    public static func dueAtSessionStart(_ list: ProvidedContactList?, nowMs: UInt64) -> Bool {
        guard let list else { return true }
        if nowMs < list.readAtMs { return true } // the clock went back
        return nowMs - list.readAtMs >= staleAfterMs
    }

    /// The first range to fetch when a re-read is wanted, none is running, and [session] (`CommandClient.sessionNumber`)
    /// is authorized and serves contacts; nil otherwise.
    public mutating func start(session: UInt64) -> ClosedRange<UInt64>? {
        guard wanted, !reading, authorizedSession == session, serves else { return nil }
        sending = true
        continuing = false
        from = 1
        collected = []
        return 1...Self.lastID
    }

    /// The message id of the request just sent for the range `start()` or `observe(_:)` handed out; nil when nothing was
    /// sent (no session, the gateway does not serve contacts). A first request not sent leaves the re-read wanted; a
    /// later one ends the read (`interrupted`, wanted again).
    public mutating func sent(_ id: Data?, nowMs: UInt64) -> Outcome? {
        guard sending else { return nil } // the session ended meanwhile
        sending = false
        guard let id, !id.isEmpty else {
            return continuing ? fail(.interrupted, again: true) : nil
        }
        if !continuing { wanted = false }
        request = id
        sentAtMs = nowMs
        return nil
    }

    /// The request in flight got no answer within `requestTimeoutMs`: the read ends as interrupted and is wanted again
    /// (a late answer is then ignored). Nil while nothing timed out.
    public mutating func tick(nowMs: UInt64) -> Outcome? {
        guard let deadline = deadlineMs, nowMs >= deadline else { return nil }
        return fail(.interrupted, again: true)
    }

    /// A gateway envelope of session [session] (`CommandClient.sessionNumber`), before the command client.
    public mutating func observe(_ e: SCv1_Envelope, session: UInt64) -> Action {
        switch e.body {
        case .deviceStatus(let s)?:
            authorizedSession = session
            serves = s.features.contains(.contactsSync)
        case .datasetChanged(let d)?:
            guard sequence(d.eventSeq, session: session) else { return .none }
            if d.dataset == .contacts { wanted = true }
        case .smsEvent(let ev)?:
            guard sequence(ev.eventSeq, session: session) else { return .none }
        default:
            break
        }
        guard let r = request, !e.correlationID.isEmpty, e.correlationID == r else { return .none }
        switch e.body {
        case .contactsPage(let p)?:
            collected += p.contacts
            if !p.hasMore_p || collected.count >= ProvidedContactsPlanner.maxItems {
                let read = collected
                request = nil
                collected = []
                return .finished(.complete(read))
            }
            guard let last = p.contacts.map(\.id).max(), last >= from, last < Self.lastID else {
                return .finished(fail(.malformed))
            }
            from = last + 1
            request = nil
            sending = true
            continuing = true
            return .fetch(from...Self.lastID)
        case .error?:
            return .finished(fail(.refused))
        default:
            return .none
        }
    }

    /// The session ended: a read in flight is dropped and wanted again for the next session, whose authorization is
    /// awaited again.
    public mutating func sessionEnded() -> Outcome? {
        authorizedSession = nil
        serves = false
        guard reading else { return nil }
        return fail(.interrupted, again: true)
    }

    /// Event sequence of one session, as the command client's: false for a duplicate; a gap wants a re-read, since a
    /// lost event may have been a `dataset_changed(CONTACTS)` (events have no acknowledgement).
    private mutating func sequence(_ seq: UInt64, session: UInt64) -> Bool {
        if eventSession != session {
            eventSession = session
            lastEventSeq = nil
        }
        if let last = lastEventSeq {
            if seq <= last { return false }
            if seq != last + 1 { wanted = true }
        }
        lastEventSeq = seq
        return true
    }

    private mutating func fail(_ f: Failure, again: Bool = false) -> Outcome {
        request = nil
        sending = false
        collected = []
        if again { wanted = true }
        return .failed(f)
    }
}
