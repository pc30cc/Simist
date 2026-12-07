import Foundation

/// The sender's bounded, age-limited queue in front of the media channel (FRAMING.md 7.7, `media.send`, PROPOSED).
/// Mirrors Kotlin's MediaSendQueue.
///
/// `offer` runs on the audio side (the capture pump): it stores the MF1 record with its time and, past
/// `maxQueuedFrames`, drops the oldest. `drain` runs on the channel's context (the iPhone's main queue), in order: a
/// record older than `maxAgeMs` is dropped, a record waits while the channel's send backlog is at least
/// `maxBacklogFrames`, every other record is handed to `send` (which seals and queues it). A record is never dropped
/// after `send` took it: a sealed record that is lost would break the channel's Noise nonce sequence. A dropped record
/// that carried DISCONTINUITY passes the flag to the next record sent (the MF1 flags byte, ORed before `send`).
/// Thread safe; the clock is injected (monotonic ms). Counts only in `logLine`, never payload bytes.
public final class MediaSendQueue: @unchecked Sendable {
    public struct Counts: Sendable, Equatable {
        public var sent: Int64 = 0
        public var droppedLate: Int64 = 0
        public var droppedOverflow: Int64 = 0
        /// Drains in which the head record had to wait for the channel's backlog.
        public var waits: Int64 = 0
        public var carriedDiscontinuity: Int64 = 0
        /// Records `send` refused (the channel is closing).
        public var refused: Int64 = 0
        public var maxBacklogSeen = 0
    }

    private struct Entry {
        let record: [UInt8]
        let atMs: Int64
    }

    public let maxQueuedFrames: Int
    public let maxAgeMs: Int64
    public let maxBacklogFrames: Int
    private let lock = AudioLock()
    private var entries: [Entry] = []
    private var carry = false
    private var closed = false
    private var counts = Counts()

    public init(maxQueuedFrames: Int = MediaConstants.sendMaxQueuedFrames, maxAgeMs: Int64 = MediaConstants.sendMaxAgeMs,
                maxBacklogFrames: Int = MediaConstants.sendMaxBacklogFrames) {
        precondition(maxQueuedFrames > 0 && maxAgeMs >= 0 && maxBacklogFrames > 0)
        self.maxQueuedFrames = maxQueuedFrames
        self.maxAgeMs = maxAgeMs
        self.maxBacklogFrames = maxBacklogFrames
        entries.reserveCapacity(maxQueuedFrames + 1)
    }

    /// Queues one MF1 record made at `nowMs`; false after `close()`. Past the bound the oldest record is dropped.
    @discardableResult
    public func offer(_ record: [UInt8], nowMs: Int64) -> Bool {
        lock.with {
            guard !closed else { return false }
            if entries.count >= maxQueuedFrames {
                let old = entries.removeFirst()
                counts.droppedOverflow += 1
                noteDropped(old.record)
            }
            entries.append(Entry(record: record, atMs: nowMs))
            return true
        }
    }

    /// On the channel's context: sends what may leave now, in order. `backlog` is read before each record (frames in
    /// the channel's own queue, including the one being written); `send` seals and queues one record and returns
    /// false when the channel refused it.
    public func drain(nowMs: Int64, backlog: () -> Int, send: ([UInt8]) -> Bool) {
        while true {
            let b = backlog()
            let next: [UInt8]? = lock.with {
                guard !closed else { return nil }
                counts.maxBacklogSeen = max(counts.maxBacklogSeen, b)
                while let head = entries.first, nowMs - head.atMs > maxAgeMs {
                    entries.removeFirst()
                    counts.droppedLate += 1
                    noteDropped(head.record)
                }
                guard !entries.isEmpty else { return nil }
                if b >= maxBacklogFrames {
                    counts.waits += 1
                    return nil
                }
                var r = entries.removeFirst().record
                if carry, r.count > 2 {
                    r[2] |= MediaConstants.flagDiscontinuity
                    carry = false
                    counts.carriedDiscontinuity += 1
                }
                return r
            }
            guard let record = next else { return }
            let ok = send(record)
            lock.with { if ok { counts.sent += 1 } else { counts.refused += 1 } }
            if !ok { return }
        }
    }

    /// Nothing is queued or sent after this.
    public func close() {
        lock.with {
            closed = true
            entries.removeAll()
            carry = false
        }
    }

    public var queued: Int { lock.with { entries.count } }
    public var snapshot: Counts { lock.with { counts } }

    /// Counts only: never payload bytes.
    public var logLine: String {
        let c = snapshot
        return "sendq sent=\(c.sent) dropped_late=\(c.droppedLate) dropped_overflow=\(c.droppedOverflow) waits=\(c.waits) "
            + "carried_disc=\(c.carriedDiscontinuity) refused=\(c.refused) max_backlog=\(c.maxBacklogSeen) queued=\(queued)"
    }

    /// Under the lock: a dropped record's DISCONTINUITY flag passes to the next record sent (FRAMING.md 7.7 rule 5).
    private func noteDropped(_ record: [UInt8]) {
        if record.count > 2, record[2] & MediaConstants.flagDiscontinuity != 0 { carry = true }
    }
}
