/// The bounds on the iPhone call engine's own recovery (audio r2 U3), pure and host-tested; `CallAudioEngine` holds one
/// per call on its engine queue and feeds it the times from its injected clock.
///
/// - Rebuilds are counted in a sliding window of `windowMs` (a rebuild exactly `windowMs` old still counts); the count
///   is `EngineDecision.onRouteEvent`'s `recentRebuilds`, which stops a voice-processing engine's own start-up events
///   from rebuilding it in a loop.
/// - One budget of `maxRetries` steps covers every recovery step (review round 1): a "retry later" (`nextRetry`, no
///   usable input while the route settles, or a restart or rebuild that threw; `retryDelayMs` apart), and each restart
///   or rebuild itself (`beginStep`). When it is used up, the step answers `.gaveUp` exactly once for the call: the
///   engine then stops for good and tells `MediaCallCoordinator` (`engineGaveUp()`), which never restarts it on its
///   own. So an engine that starts and stops again and again (restarted by the 1 s watchdog each time) ends in
///   `engineGaveUp` instead of restarting forever.
/// - The budget refills only after the engine has run for `stableMs` with no recovery step (`engineRunning` marks the
///   start of a run; any step ends it).
/// - `reset()` at the start of every call. No timers, no audio, no logging here.
public struct EngineRecovery: Sendable, Equatable {
    public static let windowMs: Int64 = 3000
    public static let maxRetries = 20
    public static let retryDelayMs: Int64 = 100
    /// A run this long with no recovery step refills the budget.
    public static let stableMs: Int64 = 10_000

    public enum Retry: Sendable, Equatable {
        /// Try again after this many milliseconds.
        case after(ms: Int64)
        /// The budget is used up: stop the engine for good (answered once per call).
        case gaveUp
        /// Already given up: nothing more to do.
        case none
    }

    public enum Step: Sendable, Equatable {
        /// Try the restart or rebuild now.
        case go
        /// The budget is used up: stop the engine for good (answered once per call).
        case gaveUp
        /// Already given up: nothing more to do.
        case none
    }

    private var rebuildTimes: [Int64] = []
    /// Budget used (retries, restarts and rebuilds) since the engine last ran for `stableMs`.
    public private(set) var retriesUsed = 0
    public private(set) var gaveUp = false
    /// When the current run began (nil while a recovery step is under way).
    public private(set) var runningSinceMs: Int64?
    /// Totals for the call's log lines (counts only).
    public private(set) var totalRebuilds = 0
    public private(set) var totalRetries = 0
    public private(set) var totalRestarts = 0

    public init() {}

    /// A rebuild (a new AVAudioEngine) at `nowMs`, for the window only; `beginStep(nowMs:rebuild: true)` calls it.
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

    /// A restart of the same engine, or a rebuild, about to be tried at `nowMs`: it takes one step of the budget.
    public mutating func beginStep(nowMs: Int64, rebuild: Bool) -> Step {
        if gaveUp { return .none }
        refillIfStable(nowMs)
        guard take() else { return .gaveUp } // a restart or rebuild uses the budget too
        if rebuild { noteRebuild(nowMs: nowMs) } else { totalRestarts += 1 }
        return .go
    }

    /// The next try after a "retry later" or a failed restart or rebuild: one step of the budget.
    public mutating func nextRetry(nowMs: Int64) -> Retry {
        if gaveUp { return .none }
        refillIfStable(nowMs)
        guard take() else { return .gaveUp }
        totalRetries += 1
        return .after(ms: Self.retryDelayMs)
    }

    /// The engine runs (its start, a restart or a rebuild succeeded) at `nowMs`. The budget refills at the next step
    /// if the run has lasted `stableMs` by then (a call that has given up stays given up until `reset()`).
    public mutating func engineRunning(nowMs: Int64) {
        if runningSinceMs == nil { runningSinceMs = nowMs }
    }

    /// A new call.
    public mutating func reset() { self = EngineRecovery() }

    /// One step of the budget; false (and given up) when none is left. Any step ends the current run.
    private mutating func take() -> Bool {
        runningSinceMs = nil
        if retriesUsed < Self.maxRetries {
            retriesUsed += 1
            return true
        }
        gaveUp = true
        return false
    }

    private mutating func refillIfStable(_ nowMs: Int64) {
        if let since = runningSinceMs, nowMs - since >= Self.stableMs { retriesUsed = 0 }
    }

    private mutating func prune(_ nowMs: Int64) {
        rebuildTimes.removeAll { nowMs - $0 > Self.windowMs }
    }
}
