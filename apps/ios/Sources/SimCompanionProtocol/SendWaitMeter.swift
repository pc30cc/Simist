/// The iPhone transport's waits for the Bluetooth stack to take more writes (EV-B04-BG-3 F12 option E, LINK.md 5.1
/// "Logs"). A wait starts when a drain leaves units queued (`canSendWriteWithoutResponse` false) and ends when a drain
/// empties the queue. One line per wait, never more: at its end when it lasted at least `reportFromMs`, or when the
/// link ends while it is in progress (units were left unsent, so also a short one). Pure, so it is tested on Linux;
/// `BLECentralTransport` feeds it.
public struct SendWaitMeter: Sendable {
    /// A wait that ends sooner says nothing.
    public static let reportFromMs: Int64 = 500

    private var waitStartMs: Int64?
    private var mostQueued = 0

    public init() {}

    /// After a drain, with `queued` units still waiting for the stack. The line to log when a long wait just ended.
    public mutating func pumped(queued: Int, nowMs: Int64) -> String? {
        if queued > 0 {
            if waitStartMs == nil { waitStartMs = nowMs }
            mostQueued = max(mostQueued, queued)
            return nil
        }
        guard let start = waitStartMs else { return nil }
        let waited = nowMs - start
        let most = mostQueued
        waitStartMs = nil
        mostQueued = 0
        return waited >= Self.reportFromMs ? "BLE send waiting \(waited) ms (at most \(most) unit(s) queued), then sent" : nil
    }

    /// The link ended with `queued` units unsent. The line to log when a wait was in progress.
    public mutating func linkEnded(queued: Int, nowMs: Int64) -> String? {
        guard let inProgressSince = waitStartMs else { return nil }
        waitStartMs = nil
        mostQueued = 0
        return "BLE send waiting \(nowMs - inProgressSince) ms (\(queued) unit(s) still queued) when the link ended"
    }
}
