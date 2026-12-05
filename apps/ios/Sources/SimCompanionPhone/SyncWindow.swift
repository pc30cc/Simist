// The time window of the iPhone's cursor sync (WS-I §8.11): the `min_timestamp_ms` each cursor `sync_request` carries.
// `PhoneCenter.syncIfDue` sends every cursor request through it (`request`) and shows it every gateway envelope before
// the command client does. Gateway timestamps, a request id and flags only: never a number, a text or a name; never logged.

import Foundation
import SimCompanionCommands
import SimCompanionProtocol

/// The 90-day window of the cursor sync (PROPOSED).
///
/// **SMS:** the window is sent until a cursor page with at least one row has arrived since the client's cursor was last
/// absent (a first sync, a relaunch, after `CURSOR_INVALID`). The gateway answers a windowed request whose window holds
/// no row with an empty page, `has_more` false and the cursor where it was (MESSAGES.md §5.3 Paging); the client stores
/// that cursor (still at the start), so without this rule every later sync asked from it without a window and paged the
/// whole pre-window history from id 1 (WS-C §4b). Now such a gateway answers each later sync with one empty page until
/// a message inside the window exists. Older SMS come with "Load older" (`ConversationStore.loadOlder`).
///
/// A gateway built before merge 6c3e2c2 applies the window after its row limit: from the start it reads only the oldest
/// `page_size + 1` rows, so its windowed page can be empty while rows inside the window exist further up, and with the
/// window kept its cursor sync would never reach them. A windowed SMS request sent after an SMS dated inside its window
/// had been seen on this iPhone (a page of any request, or an event) is *armed*; when the answer to that request (by its
/// id: an earlier request's late answer proves nothing) comes back empty, the gateway did not apply the window in its
/// read: the window is dropped for that cursor and the sync is asked again at once (`due`), paging from the start as
/// before this rule. The gateway compares the row's own date with the request's `min_timestamp_ms`, as this check does,
/// so clocks do not matter; only a seen row deleted before the request can trigger it on the fixed gateway (then the sync
/// pages as before this rule). A relaunched process has seen nothing: once its windowed page came back empty,
/// `ConversationStore` asks the row at the notice mark (normally the newest row; the ids just below it when that row was
/// deleted), whose date this window sees like any page's. The window is per pairing: `PhoneCenter.clear()` renews it.
///
/// **Call log:** unchanged (the window only without a stored cursor, none once the person asked for everything). After
/// merge 6c3e2c2 (`c13eb90`) a call-log request from an empty cursor, or from one that never moved, is the gateway's
/// recent-calls read (spec §18): one page of the newest rows, `has_more` false, the cursor then at the call log's
/// highest id. An all-old call log therefore costs one page once (its newest calls, without the window), never a walk.
///
/// **Contacts:** no window (the gateway ignores it).
public struct SyncWindow: Sendable {
    /// The window (PROPOSED: 90 days).
    public static let historyMs: UInt64 = 90 * 24 * 3600 * 1000

    /// SMS: the window is no longer sent for the client's current cursor (a cursor page brought a row, or the gateway
    /// was seen to apply the window after its row limit). Reset when the client's cursor is absent again.
    private var smsOpen = false
    /// The newest gateway timestamp of an SMS row seen on this process's authenticated sessions (any page, any event).
    private var newestSeenMs: UInt64?
    /// The SMS cursor request sent last, if it was armed (windowed, sent after an SMS dated inside its window was seen):
    /// the only answer whose emptiness drops the window. Cleared by its page; the next SMS request sent replaces it.
    private var armedID: Data?
    /// Datasets to ask again at once, whatever the client's `needsSync` says (`PhoneCenter.syncIfDue` adds them).
    public private(set) var due: Set<SCv1_SyncDataset> = []
    /// Call log only: the person asked for everything ("Load older calls"): no window, also without a cursor.
    private var everything: Set<SCv1_SyncDataset> = []

    public init() {}

    /// Sends the cursor request for [d] with its window (`sinceMs`, [wallMs]: this iPhone's wall clock, ms since 1970)
    /// and keeps its id if it is armed. Returns false when nothing was sent (`CommandClient.requestSyncID`).
    public mutating func request(_ d: SCv1_SyncDataset, client: CommandClient, wallMs: UInt64) -> Bool {
        let since = sinceMs(d, client: client, wallMs: wallMs)
        let armed = since > 0 && (newestSeenMs ?? 0) >= since
        guard let id = client.requestSyncID(d, sinceMs: since) else { return false }
        if d == .sms { armedID = armed ? id : nil }
        return true
    }

    /// The `min_timestamp_ms` of the cursor request for [d] about to be sent ([wallMs]: this iPhone's wall clock, ms
    /// since 1970); 0 is no window. `request` calls it once per request.
    public mutating func sinceMs(_ d: SCv1_SyncDataset, client: CommandClient, wallMs: UInt64) -> UInt64 {
        due.remove(d)
        let absent = client.cursors[d] == nil
        let since = wallMs > Self.historyMs ? wallMs - Self.historyMs : 0
        switch d {
        case .sms:
            if absent { smsOpen = false } // a first sync, a relaunch, CURSOR_INVALID: windowed again
            guard !smsOpen, since > 0 else { return 0 }
            return since
        case .callLog:
            return absent && !everything.contains(d) ? since : 0
        default:
            return 0
        }
    }

    /// The person asked for the whole history of [d] (the call log's "Load older calls"): no window from now on.
    public mutating func askEverything(_ d: SCv1_SyncDataset) { everything.insert(d) }

    /// A gateway envelope, before `CommandClient.receive` (which forgets which request a page answers). Only the stored
    /// pairing's authenticated session counts.
    public mutating func observe(_ e: SCv1_Envelope, client: CommandClient) {
        guard client.connected else { return }
        switch e.body {
        case .smsPage(let p)?:
            if client.syncDataset(answering: e.correlationID) == .sms {
                let armed = e.correlationID == armedID
                if armed { armedID = nil }
                if !p.messages.isEmpty {
                    smsOpen = true // the cursor moved past a row: the sync goes on from it without the window
                } else if armed, !smsOpen {
                    smsOpen = true // a row inside the window exists and the windowed read did not see it
                    due.insert(.sms)
                }
            }
            for m in p.messages { seen(m.timestampMs) }
        case .smsEvent(let ev)? where ev.kind == .received || ev.kind == .changed:
            seen(ev.message.timestampMs)
        default:
            break
        }
    }

    private mutating func seen(_ timestampMs: UInt64) {
        newestSeenMs = max(newestSeenMs ?? 0, timestampMs)
    }
}
