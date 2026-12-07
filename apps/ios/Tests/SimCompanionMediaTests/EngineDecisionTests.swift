// Adapted from Tether 1.3.3 (MIT, d1f97d3; same code as 2tell-old b5998b5): ios/TwoTellCore/Tests/TwoTellCoreTests/AudioRouteMatrixTests.swift
// (the 2tell-old b5998b5 path; lines 83-146) and AudioRouteTests.swift (lines 90-111), from XCTest to Swift Testing;
// the exhaustive "no active session" and negative-rate cases are new.
import Testing
@testable import SimCompanionMedia

/// The iPhone call engine's rebuild decisions (audio r2 U3): a voice-processing engine's own start-up events never
/// rebuild it in a loop, a new route rate does, and nothing happens outside CallKit's activation.
@Suite struct EngineDecisionTests {
    let f48 = EngineFormat(inputRate: 48000, inputChannels: 1, outputRate: 48000, outputChannels: 1)
    let f16 = EngineFormat(inputRate: 16000, inputChannels: 1, outputRate: 16000, outputChannels: 1)

    func decide(changed: Bool, built: EngineFormat?, now: EngineFormat, engineRunning: Bool, rebuilds: Int = 0,
                running: Bool = true) -> EngineRebuild {
        EngineDecision.onRouteEvent(sessionActive: true, running: running, configurationChanged: changed, built: built,
                                    now: now, engineRunning: engineRunning, recentRebuilds: rebuilds)
    }

    /// The same formats never rebuild, whatever the recent rebuild count: a configuration change restarts a stopped
    /// engine and keeps a running one; a plain route event keeps it.
    @Test func sameFormatsNeverRebuild() {
        for rebuilds in 0...10 {
            #expect(decide(changed: true, built: f48, now: f48, engineRunning: false, rebuilds: rebuilds) == .restart)
            #expect(decide(changed: true, built: f48, now: f48, engineRunning: true, rebuilds: rebuilds) == .keep)
            #expect(decide(changed: false, built: f48, now: f48, engineRunning: false, rebuilds: rebuilds) == .keep)
            #expect(decide(changed: false, built: f48, now: f48, engineRunning: true, rebuilds: rebuilds) == .keep)
        }
    }

    /// Past `maxRebuilds` (4) in the window, a configuration change or a still-running engine never builds a new
    /// engine; one below the cap, a new rate does.
    @Test func theRebuildCap() {
        let cap = EngineDecision.maxRebuilds
        #expect(cap == 4)
        #expect(decide(changed: true, built: f48, now: f16, engineRunning: true, rebuilds: cap) == .keep)
        #expect(decide(changed: false, built: f48, now: f16, engineRunning: true, rebuilds: cap) == .keep)
        #expect(decide(changed: true, built: f48, now: f16, engineRunning: false, rebuilds: cap) == .restart)
        #expect(decide(changed: true, built: f48, now: f16, engineRunning: false, rebuilds: cap - 1) == .rebuild)
        #expect(decide(changed: true, built: f48, now: f16, engineRunning: true, rebuilds: cap - 1) == .rebuild)
        // A route change (no configuration change) to new formats with the engine stopped still rebuilds.
        #expect(decide(changed: false, built: f48, now: f16, engineRunning: false, rebuilds: cap) == .rebuild)
        // No engine built for the call at all: one is always built.
        #expect(decide(changed: true, built: nil, now: f48, engineRunning: false, rebuilds: 99, running: false) == .rebuild)
    }

    /// No usable input or output (zero or negative rate, no input channel) is never a rebuild: retry later.
    @Test func unusableFormatsRetryLater() {
        let bad = [EngineFormat(inputRate: 0, inputChannels: 1, outputRate: 48000, outputChannels: 1),
                   EngineFormat(inputRate: -1, inputChannels: 1, outputRate: 48000, outputChannels: 1),
                   EngineFormat(inputRate: 48000, inputChannels: 0, outputRate: 48000, outputChannels: 1),
                   EngineFormat(inputRate: 48000, inputChannels: 1, outputRate: 0, outputChannels: 1),
                   EngineFormat(inputRate: 48000, inputChannels: 1, outputRate: -8000, outputChannels: 1)]
        for now in bad {
            for running in [true, false] {
                for engineRunning in [true, false] {
                    #expect(decide(changed: true, built: f48, now: now, engineRunning: engineRunning, running: running) == .retryLater)
                    #expect(decide(changed: false, built: f48, now: now, engineRunning: engineRunning, running: running) == .retryLater)
                }
            }
        }
    }

    /// Without CallKit's activation nothing is ever started, restarted or rebuilt, whatever the other inputs.
    @Test func noActiveSessionAlwaysKeeps() {
        let formats = [f48, f16, EngineFormat(inputRate: 0, inputChannels: 0, outputRate: 0, outputChannels: 0)]
        for running in [true, false] { for changed in [true, false] { for engineRunning in [true, false] {
            for built in [nil, f48, f16] { for now in formats { for rebuilds in [0, 4, 9] {
                #expect(EngineDecision.onRouteEvent(sessionActive: false, running: running, configurationChanged: changed,
                                                    built: built, now: now, engineRunning: engineRunning,
                                                    recentRebuilds: rebuilds) == .keep)
            } } }
            #expect(EngineDecision.onInterruption(began: changed, sessionActive: false, running: running,
                                                  engineRunning: engineRunning) == .keep)
        } } }
        #expect(EngineDecision.onMediaServicesReset(sessionActive: false) == .keep)
    }

    /// Interruptions keep the call and bring its audio back on the end; a media-services reset rebuilds everything.
    @Test func interruptionsAndMediaReset() {
        for running in [false, true] { for engine in [false, true] {
            #expect(EngineDecision.onInterruption(began: true, sessionActive: true, running: running, engineRunning: engine) == .keep,
                    "began: wait for the end")
        } }
        #expect(EngineDecision.onInterruption(began: false, sessionActive: true, running: true, engineRunning: false) == .restart,
                "the same engine again")
        #expect(EngineDecision.onInterruption(began: false, sessionActive: true, running: true, engineRunning: true) == .keep)
        #expect(EngineDecision.onInterruption(began: false, sessionActive: true, running: false, engineRunning: false) == .rebuild)
        #expect(EngineDecision.onMediaServicesReset(sessionActive: true) == .rebuild)
    }

    /// Formats read from the engine the same way at build and at the event: voice processing's channel counts (more
    /// channels than the microphone has, different running and stopped) never rebuild; a new rate (hands-free) does.
    @Test func voiceProcessingChannelCountsAreIgnored() {
        let vp = EngineFormat(inputRate: 48000, inputChannels: 3, outputRate: 48000, outputChannels: 2)
        #expect(vp.sameGraph(f48) && f48.sameGraph(vp))
        #expect(!f48.sameGraph(f16))
        #expect(EngineDecision.onRouteEvent(sessionActive: true, running: true, configurationChanged: true, built: vp, now: vp,
                                            engineRunning: false) == .restart)
        #expect(EngineDecision.onRouteEvent(sessionActive: true, running: true, configurationChanged: false, built: vp, now: vp,
                                            engineRunning: true) == .keep)
        let vpRunning = EngineFormat(inputRate: 48000, inputChannels: 1, outputRate: 48000, outputChannels: 1)
        #expect(EngineDecision.onRouteEvent(sessionActive: true, running: true, configurationChanged: false, built: vp,
                                            now: vpRunning, engineRunning: true) == .keep)
        #expect(EngineDecision.onRouteEvent(sessionActive: true, running: true, configurationChanged: false, built: vp,
                                            now: vpRunning, engineRunning: false) == .keep)
        #expect(EngineDecision.onRouteEvent(sessionActive: true, running: true, configurationChanged: true, built: vp,
                                            now: vpRunning, engineRunning: false) == .restart)
        #expect(EngineDecision.onRouteEvent(sessionActive: true, running: true, configurationChanged: true, built: vp,
                                            now: f16, engineRunning: false) == .rebuild)
    }

    /// The single-call table (2tell-old's AudioRouteTests).
    @Test func engineDecisionTable() {
        let none = EngineFormat(inputRate: 0, inputChannels: 0, outputRate: 16000, outputChannels: 1)
        func route(_ running: Bool, _ changed: Bool, _ built: EngineFormat?, _ now: EngineFormat, engine: Bool = false,
                   rebuilds: Int = 0) -> EngineRebuild {
            EngineDecision.onRouteEvent(sessionActive: true, running: running, configurationChanged: changed, built: built,
                                        now: now, engineRunning: engine, recentRebuilds: rebuilds)
        }
        #expect(route(true, false, f48, f48) == .keep)
        #expect(route(true, false, f48, f16) == .rebuild)
        #expect(route(true, true, f48, f48) == .restart)
        #expect(route(false, false, nil, f48) == .rebuild)
        #expect(route(false, true, f48, none) == .retryLater)
        // A voice-processing engine that still runs after its own start-up events, in the same formats: left alone.
        #expect(route(true, true, f48, f48, engine: true) == .keep)
        #expect(route(true, false, f48, f48, engine: true) == .keep)
        // A real format change (hands-free microphone) still rebuilds while the engine runs.
        #expect(route(true, true, f48, f16, engine: true) == .rebuild)
        // Loop guard: after maxRebuilds a running engine is kept, a stopped one restarted.
        #expect(route(true, true, f48, f16, engine: true, rebuilds: EngineDecision.maxRebuilds) == .keep)
        #expect(route(true, true, f48, f16, engine: false, rebuilds: EngineDecision.maxRebuilds) == .restart)
        #expect(route(true, true, f48, f16, engine: false) == .rebuild)
    }
}
