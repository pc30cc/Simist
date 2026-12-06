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
/// inside a mutation of this value: `start()` / `observe(_:)` say which range to fetch, the caller sends it, then tells
/// `sent(_:)` the request's message id.
public struct ContactsReread: Sendable {
    /// A list older than this is read again when a session starts.
    public static let staleAfterMs: UInt64 = 7 * 24 * 60 * 60 * 1000
    public static let pageSize: UInt32 = 50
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

    public init() {}

    public var reading: Bool { request != nil || sending }

    public mutating func want() { wanted = true }

    /// Switch off or Unpair: nothing wanted, nothing in flight (a late answer is ignored).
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

    /// The first range to fetch when a re-read is wanted and none is running; nil otherwise.
    public mutating func start() -> ClosedRange<UInt64>? {
        guard wanted, !reading else { return nil }
        sending = true
        continuing = false
        from = 1
        collected = []
        return 1...Self.lastID
    }

    /// The message id of the request just sent for the range `start()` or `observe(_:)` handed out; nil when nothing was
    /// sent (no session, the gateway does not serve contacts). A first request not sent leaves the re-read wanted; a
    /// later one ends the read (`interrupted`, wanted again).
    public mutating func sent(_ id: Data?) -> Outcome? {
        guard sending else { return nil } // the session ended meanwhile
        sending = false
        guard let id, !id.isEmpty else {
            return continuing ? fail(.interrupted, again: true) : nil
        }
        if !continuing { wanted = false }
        request = id
        return nil
    }

    /// A gateway envelope, before the command client.
    public mutating func observe(_ e: SCv1_Envelope) -> Action {
        if case .datasetChanged(let d)? = e.body, d.dataset == .contacts { wanted = true }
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

    /// The session ended: a read in flight is dropped and wanted again for the next session.
    public mutating func sessionEnded() -> Outcome? {
        guard reading else { return nil }
        return fail(.interrupted, again: true)
    }

    private mutating func fail(_ f: Failure, again: Bool = false) -> Outcome {
        request = nil
        sending = false
        collected = []
        if again { wanted = true }
        return .failed(f)
    }
}
