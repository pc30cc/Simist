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
public struct MediaCallCoordinator: Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        case none
        /// Build the pipeline over the bound channel and start the engine on the activated session.
        case startEngine
        /// Stop the engine and drop the pipeline (the channel, the call or the session went away).
        case stopEngine
    }

    public private(set) var callUp = false
    public private(set) var channelBound = false
    public private(set) var audioActive = false
    /// The engine runs (the last action returned was `.startEngine`).
    public private(set) var engineRunning = false

    public init() {}

    /// A MEDIA offer is accepted only while a CallKit call is up.
    public var acceptsMediaOffer: Bool { callUp }

    /// The MEDIA channel is kept in the background only while a CallKit call is up.
    public var keepMediaInBackground: Bool { callUp }

    public mutating func setCallUp(_ up: Bool) -> Action {
        callUp = up
        return evaluate()
    }

    public mutating func channelDidBind() -> Action {
        channelBound = true
        return evaluate()
    }

    public mutating func channelDidClose() -> Action {
        channelBound = false
        return evaluate()
    }

    public mutating func audioSessionActivated() -> Action {
        audioActive = true
        return evaluate()
    }

    public mutating func audioSessionDeactivated() -> Action {
        audioActive = false
        return evaluate()
    }

    private mutating func evaluate() -> Action {
        let want = callUp && channelBound && audioActive
        if want && !engineRunning {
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
