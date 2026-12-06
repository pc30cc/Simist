/// The bounds on the iPhone call engine's own recovery (audio r2 U3), pure and host-tested; `CallAudioEngine` holds one
/// per call on its engine queue and feeds it the times from its injected clock.
///
/// - Rebuilds are counted in a sliding window of `windowMs` (a rebuild exactly `windowMs` old still counts); the count
///   is `EngineDecision.onRouteEvent`'s `recentRebuilds`, which stops a voice-processing engine's own start-up events
///   from rebuilding it in a loop.
/// - A "retry later" (no usable input while the route settles, or a restart or rebuild that threw) gets at most
///   `maxRetries` tries `retryDelayMs` apart. When they are used up, `nextRetry()` answers `.gaveUp` exactly once for the
///   call: the engine then stops for good and tells `MediaCallCoordinator` (`engineGaveUp()`), which never restarts it
///   on its own. An engine running again refills the retry budget.
/// - `reset()` at the start of every call. No timers, no audio, no logging here.
public struct EngineRecovery: Sendable, Equatable {
    public static let windowMs: Int64 = 3000
    public static let maxRetries = 20
    public static let retryDelayMs: Int64 = 100

    public enum Retry: Sendable, Equatable {
        /// Try again after this many milliseconds.
        case after(ms: Int64)
        /// The retry budget is used up: stop the engine for good (answered once per call).
        case gaveUp
        /// Already given up: nothing more to do.
        case none
    }

    private var rebuildTimes: [Int64] = []
    /// Retries used since the engine last ran.
    public private(set) var retriesUsed = 0
    public private(set) var gaveUp = false
    /// Totals for the call's log lines (counts only).
    public private(set) var totalRebuilds = 0
    public private(set) var totalRetries = 0

    public init() {}

    /// A rebuild (a new AVAudioEngine) at `nowMs`.
    public mutating func noteRebuild(nowMs: Int64) {
        prune(nowMs)
        rebuildTimes.append(nowMs)
        totalRebuilds += 1
    }

    /// Rebuilds in the last `windowMs`, `nowMs` included.
    public mutating func recentRebuilds(nowMs: Int64) -> Int {
        prune(nowMs)
        return rebuildTimes.count
    }

    /// The next try after a "retry later" or a failed restart or rebuild.
    public mutating func nextRetry() -> Retry {
        if gaveUp { return .none }
        if retriesUsed < Self.maxRetries {
            retriesUsed += 1
            totalRetries += 1
            return .after(ms: Self.retryDelayMs)
        }
        gaveUp = true
        return .gaveUp
    }

    /// The engine runs again: the retry budget refills (a call that has given up stays given up until `reset()`).
    public mutating func engineRunning() { retriesUsed = 0 }

    /// A new call.
    public mutating func reset() { self = EngineRecovery() }

    private mutating func prune(_ nowMs: Int64) {
        rebuildTimes.removeAll { nowMs - $0 > Self.windowMs }
    }
}
