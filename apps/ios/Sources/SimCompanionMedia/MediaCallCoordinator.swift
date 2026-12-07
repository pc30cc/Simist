/// When the iPhone's call audio engine runs (WS-G glue, ADR-0008 MEDIA channel). Pure and host-tested: the app feeds it
/// the three conditions and does what the returned action says.
///
/// The engine runs only while all three hold, in whatever order they arrive:
/// - a CallKit call is up (`callUp`),
/// - the call's MEDIA channel is bound (`channelBound`),
/// - CallKit has activated the audio session (`audioActive`).
/// Any of them going away stops it; coming back starts it again (a new channel after a drop, a session activated again
/// after an interruption). The coordinator also says whether a MEDIA offer may be accepted and whether the channel
/// should be kept while the app is in the background: both only while a CallKit call is up (ADR-0008 decision 7,
/// amendment 2026-12-04). No timers, no audio, no logging here.
///
/// A start that fails (audio r2 U3) clears `engineRunning` and asks for a retry (`.retryStartLater`): the app calls
/// `retryStart()` `startRetryDelayMs` later, at most `maxStartRetries` times while all three conditions hold; after that
/// `engineFailed` is set and only a change of a condition starts the engine again. The engine's own recovery giving up
/// (`engineGaveUp()`) stops it the same way. The failure count resets when a condition changes or the engine starts.
public struct MediaCallCoordinator: Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        case none
        /// Build the pipeline over the bound channel and start the engine on the activated session.
        case startEngine
        /// Stop the engine and drop the pipeline (the channel, the call or the session went away).
        case stopEngine
        /// The start failed: call `retryStart()` after `startRetryDelayMs`.
        case retryStartLater
    }

    /// Retries after a failed start, `startRetryDelayMs` apart (scheduled by the app).
    public static let maxStartRetries = 3
    public static let startRetryDelayMs: Int64 = 500

    public private(set) var callUp = false
    public private(set) var channelBound = false
    public private(set) var audioActive = false
    /// The engine runs (the last action returned was `.startEngine`).
    public private(set) var engineRunning = false
    /// Failed starts since a condition last changed or the engine last started.
    public private(set) var startFailures = 0
    /// The engine could not be started (or its recovery gave up) under the current conditions; for the UI later.
    public private(set) var engineFailed = false

    public init() {}

    /// A MEDIA offer is accepted only while a CallKit call is up.
    public var acceptsMediaOffer: Bool { callUp }

    /// The MEDIA channel is kept in the background only while a CallKit call is up.
    public var keepMediaInBackground: Bool { callUp }

    public mutating func setCallUp(_ up: Bool) -> Action {
        if up != callUp { conditionChanged() }
        callUp = up
        return evaluate()
    }

    public mutating func channelDidBind() -> Action {
        if !channelBound { conditionChanged() }
        channelBound = true
        return evaluate()
    }

    public mutating func channelDidClose() -> Action {
        if channelBound { conditionChanged() }
        channelBound = false
        return evaluate()
    }

    public mutating func audioSessionActivated() -> Action {
        if !audioActive { conditionChanged() }
        audioActive = true
        return evaluate()
    }

    public mutating func audioSessionDeactivated() -> Action {
        if audioActive { conditionChanged() }
        audioActive = false
        return evaluate()
    }

    /// The engine answered `.startEngine` by running.
    public mutating func engineStarted() {
        startFailures = 0
        engineFailed = false
    }

    /// The engine answered `.startEngine` by failing to start.
    public mutating func engineStartFailed() -> Action {
        guard engineRunning else { return .none }
        engineRunning = false // the start failed: only a scheduled retry or a condition change starts it again
        if startFailures >= Self.maxStartRetries {
            engineFailed = true
            return .none
        }
        startFailures += 1
        return .retryStartLater
    }

    /// `startRetryDelayMs` after `.retryStartLater`: start again if the conditions still hold and nothing has reset or
    /// started meanwhile.
    public mutating func retryStart() -> Action {
        guard startFailures > 0, !engineFailed else { return .none }
        return evaluate(retry: true)
    }

    /// The running engine's own recovery gave up (`EngineRecovery`): stop it; only a condition change starts it again.
    public mutating func engineGaveUp() -> Action {
        guard engineRunning else { return .none }
        engineRunning = false
        engineFailed = true
        return .stopEngine
    }

    private mutating func conditionChanged() {
        startFailures = 0
        engineFailed = false
    }

    private mutating func evaluate(retry: Bool = false) -> Action {
        let want = callUp && channelBound && audioActive
        if want && !engineRunning {
            // After a failed start only the scheduled retry starts it again; after giving up, only a condition change.
            if engineFailed || (startFailures > 0 && !retry) { return .none }
            engineRunning = true
            return .startEngine
        }
        if !want && engineRunning {
            engineRunning = false
            return .stopEngine
        }
        return .none
    }
}
