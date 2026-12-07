// Adapted from Tether 1.3.3 (MIT, d1f97d3; same code as 2tell-old b5998b5): ios/TwoTellCore/Sources/TwoTellCore/AudioRoute.swift
// (the 2tell-old b5998b5 path; lines 130-200: EngineFormat, EngineRebuild, EngineDecision). Changes: public API
// without `@_spi`; documentation for this app, where `sessionActive` is CallKit's activation as MediaCallCoordinator
// holds it (`audioActive`), never a guess from AVAudioSession.

/// The I/O formats the engine was built with; a route change that alters them needs a new graph and converters
/// (a hands-free microphone runs at 16 or 8 kHz, the built-in one at 48 kHz). Both sides of a comparison come from the
/// engine itself (its input node's and output node's hardware formats), read the same way when it is built and at
/// every event: the session's formats can differ from what the engine uses, and mixing the two sources made every
/// event look like a change (channel counts differ with voice processing).
public struct EngineFormat: Sendable, Equatable {
    public let inputRate: Double, inputChannels: Int, outputRate: Double, outputChannels: Int
    public init(inputRate: Double, inputChannels: Int, outputRate: Double, outputChannels: Int) {
        self.inputRate = inputRate; self.inputChannels = inputChannels
        self.outputRate = outputRate; self.outputChannels = outputChannels
    }

    /// The same graph will do: the sample rates are unchanged (the converters and the playout rate depend on them).
    /// Channel counts are not compared: a voice-processing input reports more channels than the microphone has, and
    /// the count it reports may differ between a stopped and a running engine; an engine that cannot start again on a
    /// real channel change is rebuilt by the restart's own failure path.
    public func sameGraph(_ o: EngineFormat) -> Bool { inputRate == o.inputRate && outputRate == o.outputRate }
}

public enum EngineRebuild: Sendable, Equatable {
    /// Leave the engine alone.
    case keep
    /// Tear down and build a fresh engine (new graph, new converters), keeping the call's state.
    case rebuild
    /// The engine stopped itself on a configuration change but the formats are the same: start the same engine
    /// again (a fresh voice-processing engine posts another change when it starts, which looped on a real iPhone).
    case restart
    /// No usable input yet (the route is still settling): try again shortly.
    case retryLater
}

public enum EngineDecision {
    /// After `AVAudioEngineConfigurationChange` or a route change while a call's session is active.
    /// - sessionActive: CallKit has activated the call's audio session (the coordinator's `audioActive`).
    /// - running: the call's engine is built; built: the formats it was built with; now: the engine's formats now.
    /// - engineRunning: the audio engine itself still runs. Starting a voice-processing engine posts a configuration
    ///   change and a route change of its own on a real iPhone; rebuilding for those started the next one, in a loop
    ///   (every ~0.4 s, no uplink, seen by 2tell-old on 2026-11-23). An engine that still runs in the same formats is
    ///   left alone.
    /// - recentRebuilds: rebuilds in the last few seconds; past `maxRebuilds` only a stopped engine is rebuilt.
    public static let maxRebuilds = 4

    public static func onRouteEvent(sessionActive: Bool, running: Bool, configurationChanged: Bool,
                                    built: EngineFormat?, now: EngineFormat, engineRunning: Bool = false,
                                    recentRebuilds: Int = 0) -> EngineRebuild {
        guard sessionActive else { return .keep }
        if now.inputRate <= 0 || now.inputChannels <= 0 || now.outputRate <= 0 { return .retryLater }
        if !running { return .rebuild }
        let sameFormats = built.map { $0.sameGraph(now) } ?? false
        if engineRunning && (sameFormats || recentRebuilds >= maxRebuilds) { return .keep }
        if configurationChanged {
            // The engine stopped itself: the same one again when nothing changed, a fresh graph for new formats.
            if sameFormats || recentRebuilds >= maxRebuilds { return engineRunning ? .keep : .restart }
            return .rebuild
        }
        return sameFormats ? .keep : .rebuild
    }

    /// An audio session interruption (Siri, an alarm, another app's audio) while a call's session is active.
    /// - began: iOS stops the engine; the graph and the call's state stay (CallKit holds or ends the call itself).
    /// - ended: the same engine again if it was built and only stopped, a fresh one if it is gone, nothing if it runs.
    public static func onInterruption(began: Bool, sessionActive: Bool, running: Bool, engineRunning: Bool) -> EngineRebuild {
        guard sessionActive, !began else { return .keep }
        if !running { return .rebuild }
        return engineRunning ? .keep : .restart
    }

    /// The media services were reset (mediaserverd restarted): every engine, node and converter is invalid, so a
    /// call's audio is rebuilt from scratch (the call itself stays up). Nothing to do without an active session.
    public static func onMediaServicesReset(sessionActive: Bool) -> EngineRebuild {
        sessionActive ? .rebuild : .keep
    }
}
