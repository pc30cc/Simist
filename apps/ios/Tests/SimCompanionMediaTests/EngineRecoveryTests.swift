import Testing
@testable import SimCompanionMedia

/// The call engine's recovery bounds (audio r2 U3): a 3 s rebuild window, 20 retries 100 ms apart, then exactly one
/// "gave up" per call, reset for each call.
@Suite struct EngineRecoveryTests {
    @Test func constants() {
        #expect(EngineRecovery.windowMs == 3000)
        #expect(EngineRecovery.maxRetries == 20)
        #expect(EngineRecovery.retryDelayMs == 100)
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
            #expect(r.nextRetry() == .after(ms: 100), "retry \(i)")
            #expect(!r.gaveUp)
        }
        #expect(r.nextRetry() == .gaveUp)
        #expect(r.gaveUp)
        for _ in 0..<5 { #expect(r.nextRetry() == .none) }
        r.engineRunning()
        #expect(r.nextRetry() == .none, "a call that gave up stays given up until reset")
        #expect(r.totalRetries == 20)
    }

    /// An engine running again refills the budget.
    @Test func runningAgainRefillsTheBudget() {
        var r = EngineRecovery()
        for _ in 0..<15 { _ = r.nextRetry() }
        r.engineRunning()
        #expect(r.retriesUsed == 0)
        for _ in 0..<20 { #expect(r.nextRetry() == .after(ms: 100)) }
        #expect(r.nextRetry() == .gaveUp)
        #expect(r.totalRetries == 35)
    }

    /// A new call starts afresh.
    @Test func resetPerCall() {
        var r = EngineRecovery()
        r.noteRebuild(nowMs: 0)
        for _ in 0...20 { _ = r.nextRetry() }
        #expect(r.gaveUp)
        r.reset()
        #expect(r == EngineRecovery())
        #expect(!r.gaveUp && r.retriesUsed == 0 && r.totalRebuilds == 0 && r.totalRetries == 0)
        #expect(r.recentRebuilds(nowMs: 1) == 0)
        #expect(r.nextRetry() == .after(ms: 100))
    }
}
