import Foundation
import SimCompanionProtocol

/// The complete re-read of the Android phone's contacts behind switch 3 (MESSAGES.md §5.3, "Companion behaviour: the
/// contacts list for the Contacts app"). An explicit fetch of every id (`fetch_ids` [1, 2^63 - 1]), then from the last
/// id + 1, page after page, until a page has no `has_more`. Only a complete read is handed to `ProvidedContactsPlanner`:
/// an `ErrorReport` (PERMISSION_REVOKED: Android's contacts permission revoked), the end of the session, or a malformed
/// answer drop it, and the stored list stays as it is. `reconcile_request` is not used for contacts: it sees no edits,
/// and an aggregate id that Android moved would read as a deletion.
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

    /// A re-read is due (switch turned on, `dataset_changed(CONTACTS)`, pull to refresh, a stale list at session start,
    /// a read cut by the end of a session).
    public private(set) var wanted = false
    private var request: Data?
    private var from: UInt64 = 1
    private var collected: [SCv1_Contact] = []

    public init() {}

    public var reading: Bool { request != nil }

    public mutating func want() { wanted = true }

    /// Switch off or Unpair: nothing wanted, nothing in flight (a late answer is ignored).
    public mutating func reset() {
        wanted = false
        request = nil
        collected = []
    }

    /// Whether a session's start should read the list again: none stored, older than `staleAfterMs`, or the clock went
    /// back since it was read.
    public static func dueAtSessionStart(_ list: ProvidedContactList?, nowMs: UInt64) -> Bool {
        guard let list else { return true }
        return nowMs < list.readAtMs || nowMs - list.readAtMs >= staleAfterMs
    }

    /// Sends the first request when a re-read is wanted and none is running. [fetch] sends `sync_request.fetch_ids` with
    /// one range and returns its message id, nil when nothing was sent (no session; the gateway does not serve contacts):
    /// the re-read then stays wanted.
    @discardableResult
    public mutating func startIfWanted(fetch: (ClosedRange<UInt64>) -> Data?) -> Bool {
        guard wanted, request == nil, let id = fetch(1...Self.lastID) else { return false }
        wanted = false
        request = id
        from = 1
        collected = []
        return true
    }

    /// A gateway envelope, before the command client. Returns the outcome when the read in flight ended.
    public mutating func observe(_ e: SCv1_Envelope, fetch: (ClosedRange<UInt64>) -> Data?) -> Outcome? {
        if case .datasetChanged(let d)? = e.body, d.dataset == .contacts { wanted = true }
        guard let r = request, !e.correlationID.isEmpty, e.correlationID == r else { return nil }
        switch e.body {
        case .contactsPage(let p)?:
            collected += p.contacts
            if !p.hasMore_p || collected.count >= ProvidedContactsPlanner.maxItems {
                let read = collected
                request = nil
                collected = []
                return .complete(read)
            }
            guard let last = p.contacts.map(\.id).max(), last >= from, last < Self.lastID else { return fail(.malformed) }
            from = last + 1
            guard let next = fetch(from...Self.lastID) else { return fail(.interrupted, again: true) }
            request = next
            return nil
        case .error?:
            return fail(.refused)
        default:
            return nil
        }
    }

    /// The session ended: a read in flight is dropped and wanted again for the next session.
    public mutating func sessionEnded() -> Outcome? {
        guard request != nil else { return nil }
        return fail(.interrupted, again: true)
    }

    private mutating func fail(_ f: Failure, again: Bool = false) -> Outcome {
        request = nil
        collected = []
        if again { wanted = true }
        return .failed(f)
    }
}
