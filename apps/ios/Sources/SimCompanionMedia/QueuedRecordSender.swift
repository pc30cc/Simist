/// The iPhone's uplink records through `MediaSendQueue` (FRAMING.md 7.7) to the MEDIA channel, whose methods run on one
/// context only (the main queue in the app; review round 1 moved this out of the app glue so it is host-tested).
///
/// `send` runs on the capture side (any thread): it offers the record and schedules one drain on the channel's context
/// with `post`, unless a drain already waits there, however long that context stalls. The drain drops records older
/// than `max_age_ms`, waits while the channel's send backlog is `max_backlog_frames` or more, passes a dropped record's
/// DISCONTINUITY to the next record sent, and hands the rest to `channelSend` (which seals and queues). Queued records
/// leave at the next drain, which the next offered record schedules (FRAMING.md 7.7 rule 3). Nothing is sent after
/// `close()`. Counts only in the queue's log line.
public final class QueuedRecordSender: @unchecked Sendable {
    public let queue: MediaSendQueue
    private let clock: @Sendable () -> Int64
    private let post: @Sendable (@escaping @Sendable () -> Void) -> Void
    private let backlog: () -> Int // on the channel's context only
    private let channelSend: ([UInt8]) -> Bool // on the channel's context only
    private let lock = AudioLock()
    private var drainPosted = false

    /// - Parameters:
    ///   - post: runs a block on the channel's context (the app: `DispatchQueue.main.async`).
    ///   - backlog: the channel's send backlog (`L2capChannel.sendBacklog`), read on that context.
    ///   - send: `L2capChannel.send`, called on that context; false when the channel refused the record.
    public init(queue: MediaSendQueue = MediaSendQueue(), clock: @escaping @Sendable () -> Int64,
                post: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void,
                backlog: @escaping () -> Int, send: @escaping ([UInt8]) -> Bool) {
        self.queue = queue
        self.clock = clock
        self.post = post
        self.backlog = backlog
        self.channelSend = send
    }

    /// The capture side: queues the record (false after `close()`) and schedules a drain unless one already waits.
    @discardableResult
    public func send(_ record: [UInt8]) -> Bool {
        guard queue.offer(record, nowMs: clock()) else { return false }
        let schedule: Bool = lock.with {
            if drainPosted { return false } // one drain waits already: it takes this record too
            drainPosted = true
            return true
        }
        if schedule { post { [self] in drainNow() } }
        return true
    }

    /// Whether a drain is scheduled and has not run yet.
    public var drainPending: Bool { lock.with { drainPosted } }

    /// On the channel's context (the posted block).
    private func drainNow() {
        lock.with { drainPosted = false }
        queue.drain(nowMs: clock(), backlog: backlog, send: channelSend)
    }

    /// Nothing more is queued or sent.
    public func close() { queue.close() }
}
