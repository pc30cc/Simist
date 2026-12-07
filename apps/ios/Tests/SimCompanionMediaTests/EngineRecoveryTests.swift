import Testing
@testable import SimCompanionMedia

/// The call engine's recovery bounds (audio r2 U3, review round 1): a 3 s rebuild window; one budget of 20 steps for
/// retries (100 ms apart), restarts and rebuilds, refilled only by a 10 s run; then exactly one "gave up" per call,
/// reset for each call.
@Suite struct EngineRecoveryTests {
    @Test func constants() {
        #expect(EngineRecovery.windowMs == 3000)
        #expect(EngineRecovery.maxRetries == 20)
        #expect(EngineRecovery.retryDelayMs == 100)
        #expect(EngineRecovery.stableMs == 10_000)
    }

    /// A rebuild exactly 3000 ms old still counts; at 3001 ms it has left the window.
    @Test func windowExpiryAt3000And3001Ms() {
        var r = EngineRecovery()
        r.noteRebuild(nowMs: 10_000)
        #expect(r.recentRebuilds(nowMs: 10_000) == 1)
        #expect(r.recentRebuilds(nowMs: 13_000) == 1)
        #expect(r.recentRebuilds(nowMs: 13_001) == 0)
        #expect(r.totalRebuilds == 1)
    }

    @Test func theWindowSlides() {
        var r = EngineRecovery()
        for t: Int64 in [0, 1000, 2000, 2500] { r.noteRebuild(nowMs: t) }
        #expect(r.recentRebuilds(nowMs: 3000) == 4)
        #expect(r.recentRebuilds(nowMs: 3001) == 3)
        #expect(r.recentRebuilds(nowMs: 5000) == 2)
        #expect(r.recentRebuilds(nowMs: 5500) == 1)
        #expect(r.recentRebuilds(nowMs: 5501) == 0)
        #expect(r.totalRebuilds == 4)
    }

    /// Exactly 20 retries 100 ms apart, then one `.gaveUp`, then nothing.
    @Test func exactlyTwentyRetriesThenOneGaveUp() {
        var r = EngineRecovery()
        for i in 1...20 {
            #expect(r.nextRetry(nowMs: Int64(i) * 100) == .after(ms: 100), "retry \(i)")
            #expect(!r.gaveUp)
        }
        #expect(r.nextRetry(nowMs: 2100) == .gaveUp)
        #expect(r.gaveUp)
        for _ in 0..<5 { #expect(r.nextRetry(nowMs: 2200) == .none) }
        #expect(r.beginStep(nowMs: 2200, rebuild: false) == .none)
        r.engineRunning(nowMs: 3000)
        #expect(r.nextRetry(nowMs: 60_000) == .none, "a call that gave up stays given up until reset")
        #expect(r.totalRetries == 20)
    }

    /// The engine starts and iOS stops it again within a second, over and over: the 1 s watchdog restarts it each time
    /// (each restart "succeeds"). The restarts use the budget, so the 21st ends in exactly one `.gaveUp`.
    @Test func aStartThenStopLoopEndsInGaveUp() {
        var r = EngineRecovery()
        r.engineRunning(nowMs: 0)
        var t: Int64 = 0
        for i in 1...20 {
            t += 1000
            #expect(r.beginStep(nowMs: t, rebuild: false) == .go, "restart \(i)")
            r.engineRunning(nowMs: t)
        }
        t += 1000
        #expect(r.beginStep(nowMs: t, rebuild: false) == .gaveUp)
        #expect(r.beginStep(nowMs: t + 1000, rebuild: false) == .none)
        #expect(r.totalRestarts == 20 && r.totalRetries == 0 && r.totalRebuilds == 0)
    }

    /// Restarts, rebuilds and retries share the one budget; a rebuild also enters the rebuild window.
    @Test func restartsRebuildsAndRetriesShareTheBudget() {
        var r = EngineRecovery()
        for i in 0..<7 { #expect(r.beginStep(nowMs: Int64(i) * 10, rebuild: true) == .go) }
        #expect(r.recentRebuilds(nowMs: 100) == 7 && r.totalRebuilds == 7)
        for i in 0..<7 { #expect(r.beginStep(nowMs: 100 + Int64(i), rebuild: false) == .go) }
        for i in 0..<6 { #expect(r.nextRetry(nowMs: 200 + Int64(i) * 100) == .after(ms: 100)) }
        #expect(r.retriesUsed == 20)
        #expect(r.beginStep(nowMs: 900, rebuild: true) == .gaveUp)
        #expect(r.totalRebuilds == 7, "a rebuild that was not tried is not counted")
    }

    /// Only a run of `stableMs` with no recovery step refills the budget; a shorter one does not.
    @Test func onlyAStableRunRefillsTheBudget() {
        var r = EngineRecovery()
        for i in 0..<15 { _ = r.nextRetry(nowMs: Int64(i) * 100) }
        r.engineRunning(nowMs: 2000)
        #expect(r.runningSinceMs == 2000)
        r.engineRunning(nowMs: 5000)
        #expect(r.runningSinceMs == 2000, "the run began at its first start")
        #expect(r.beginStep(nowMs: 2000 + 9_999, rebuild: false) == .go)
        #expect(r.retriesUsed == 16, "9 999 ms of running is not enough")
        #expect(r.runningSinceMs == nil, "a step ends the run")
        r.engineRunning(nowMs: 20_000)
        #expect(r.nextRetry(nowMs: 30_000) == .after(ms: 100))
        #expect(r.retriesUsed == 1, "a 10 000 ms run refilled the budget")
        for i in 1...19 { #expect(r.nextRetry(nowMs: 30_000 + Int64(i) * 100) == .after(ms: 100)) }
        #expect(r.nextRetry(nowMs: 32_000) == .gaveUp)
        #expect(r.totalRetries == 35)
    }

    /// Route changes now and then in a long call (each after a stable run) never give up.
    @Test func stableRunsBetweenStepsNeverGiveUp() {
        var r = EngineRecovery()
        r.engineRunning(nowMs: 0)
        for i in 1...100 {
            let t = Int64(i) * 10_000
            #expect(r.beginStep(nowMs: t, rebuild: i % 2 == 0) == .go, "step \(i)")
            r.engineRunning(nowMs: t)
        }
        #expect(!r.gaveUp)
        #expect(r.totalRestarts == 50 && r.totalRebuilds == 50)
    }

    /// A new call starts afresh.
    @Test func resetPerCall() {
        var r = EngineRecovery()
        r.noteRebuild(nowMs: 0)
        for i in 0...20 { _ = r.nextRetry(nowMs: Int64(i)) }
        #expect(r.gaveUp)
        r.reset()
        #expect(r == EngineRecovery())
        #expect(!r.gaveUp && r.retriesUsed == 0 && r.totalRebuilds == 0 && r.totalRetries == 0 && r.totalRestarts == 0)
        #expect(r.recentRebuilds(nowMs: 1) == 0)
        #expect(r.nextRetry(nowMs: 1) == .after(ms: 100))
    }
}
