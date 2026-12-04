// When to ask the gateway for the next page of SMS or call log (WS-I). The command client marks datasets that need a
// sync (`needsSync`); the pacer turns that into at most one request per dataset in flight, a time-out, and a cap on
// automatic pages per session, so a long history does not hold the link (call traffic first, spec §10).

import Foundation
import SimCompanionProtocol

public struct SyncPacer: Sendable {
    /// A request without a page or error after this long may be asked again.
    public var timeoutMs: UInt64 = 15_000
    /// Automatic pages per session and dataset (50 messages each). More history waits for a later session or a
    /// person's "load more" (`allowMore`).
    public var maxPagesPerSession = 20

    private var inFlight: [SCv1_SyncDataset: UInt64] = [:]
    private var pages: [SCv1_SyncDataset: Int] = [:]

    public init() {}

    /// The datasets to request now, among [wanted] (the ones this screen uses) that [needs] lists and the gateway
    /// [serves]. Marks them in flight; the caller sends exactly one `requestSync` for each.
    public mutating func due(needs: Set<SCv1_SyncDataset>, wanted: [SCv1_SyncDataset], nowMs: UInt64,
                             serves: (SCv1_SyncDataset) -> Bool) -> [SCv1_SyncDataset] {
        var out: [SCv1_SyncDataset] = []
        for d in wanted where needs.contains(d) && serves(d) {
            if let t = inFlight[d], nowMs < t + timeoutMs { continue }
            if pages[d, default: 0] >= maxPagesPerSession { continue }
            inFlight[d] = nowMs
            pages[d, default: 0] += 1
            out.append(d)
        }
        return out
    }

    /// The request was not handed to the link: not in flight, and it does not count.
    public mutating func notSent(_ d: SCv1_SyncDataset) {
        inFlight[d] = nil
        pages[d] = max(0, pages[d, default: 0] - 1)
    }

    /// A page (or an error) for [d] arrived.
    public mutating func answered(_ d: SCv1_SyncDataset) { inFlight[d] = nil }

    /// The person asked for more history of [d].
    public mutating func allowMore(_ d: SCv1_SyncDataset) { pages[d] = 0 }

    public func reachedCap(_ d: SCv1_SyncDataset) -> Bool { pages[d, default: 0] >= maxPagesPerSession }

    /// A new session: nothing in flight, counts start again.
    public mutating func reset() {
        inFlight.removeAll()
        pages.removeAll()
    }
}
