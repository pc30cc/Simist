import Testing
@testable import SimCompanionMedia

/// The iPhone engine's start/stop decision (WS-G): the engine runs only while a CallKit call is up, the MEDIA channel
/// is bound and CallKit has activated the audio session, whatever the order; any of them going away stops it.
@Suite struct MediaCallCoordinatorTests {
    typealias A = MediaCallCoordinator.Action

    /// Every order of the three conditions starts the engine exactly once, on the last one.
    @Test func everyOrderStartsTheEngineOnTheLastCondition() {
        let steps: [(inout MediaCallCoordinator) -> A] = [
            { $0.setCallUp(true) }, { $0.channelDidBind() }, { $0.audioSessionActivated() },
        ]
        for order in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
            var c = MediaCallCoordinator()
            var actions: [A] = []
            for i in order { actions.append(steps[i](&c)) }
            #expect(actions == [.none, .none, .startEngine], "order \(order)")
            #expect(c.engineRunning)
        }
    }

    @Test func anyConditionGoingAwayStopsTheEngine() {
        let stops: [(inout MediaCallCoordinator) -> A] = [
            { $0.setCallUp(false) }, { $0.channelDidClose() }, { $0.audioSessionDeactivated() },
        ]
        for stop in stops {
            var c = MediaCallCoordinator()
            _ = c.setCallUp(true)
            _ = c.channelDidBind()
            #expect(c.audioSessionActivated() == .startEngine)
            #expect(stop(&c) == .stopEngine)
            #expect(!c.engineRunning)
            // Nothing more to stop.
            #expect(c.setCallUp(false) == .none)
            #expect(c.channelDidClose() == .none)
            #expect(c.audioSessionDeactivated() == .none)
        }
    }

    @Test func aNewChannelAfterADropStartsTheEngineAgain() {
        var c = MediaCallCoordinator()
        _ = c.setCallUp(true)
        _ = c.audioSessionActivated()
        #expect(c.channelDidBind() == .startEngine)
        #expect(c.channelDidClose() == .stopEngine)
        #expect(c.channelDidBind() == .startEngine)
    }

    @Test func anInterruptedAudioSessionRestartsTheEngine() {
        var c = MediaCallCoordinator()
        _ = c.setCallUp(true)
        _ = c.channelDidBind()
        #expect(c.audioSessionActivated() == .startEngine)
        #expect(c.audioSessionDeactivated() == .stopEngine)
        #expect(c.audioSessionActivated() == .startEngine)
    }

    @Test func repeatedInputsDoNotStartTwice() {
        var c = MediaCallCoordinator()
        _ = c.setCallUp(true)
        _ = c.channelDidBind()
        #expect(c.audioSessionActivated() == .startEngine)
        #expect(c.audioSessionActivated() == .none)
        #expect(c.channelDidBind() == .none)
        #expect(c.setCallUp(true) == .none)
    }

    @Test func offersAndBackgroundKeepFollowTheCall() {
        var c = MediaCallCoordinator()
        #expect(!c.acceptsMediaOffer && !c.keepMediaInBackground)
        _ = c.channelDidBind()
        _ = c.audioSessionActivated()
        #expect(!c.acceptsMediaOffer && !c.keepMediaInBackground, "no call: no offer accepted, nothing kept")
        #expect(!c.engineRunning)
        #expect(c.setCallUp(true) == .startEngine)
        #expect(c.acceptsMediaOffer && c.keepMediaInBackground)
        #expect(c.setCallUp(false) == .stopEngine)
        #expect(!c.acceptsMediaOffer && !c.keepMediaInBackground)
    }

    // MARK: - a failed start (audio r2 U3)

    private func ready() -> MediaCallCoordinator {
        var c = MediaCallCoordinator()
        _ = c.setCallUp(true)
        _ = c.channelDidBind()
        #expect(c.audioSessionActivated() == .startEngine)
        return c
    }

    @Test func aFailedStartClearsEngineRunningAndAsksForARetry() {
        var c = ready()
        #expect(c.engineStartFailed() == .retryStartLater)
        #expect(!c.engineRunning)
        #expect(c.startFailures == 1 && !c.engineFailed)
        #expect(c.retryStart() == .startEngine)
        #expect(c.engineRunning)
        c.engineStarted()
        #expect(c.startFailures == 0 && !c.engineFailed)
        // Running: a late retry does nothing; stopping still works.
        #expect(c.retryStart() == .none)
        #expect(c.channelDidClose() == .stopEngine)
    }

    @Test func atMostThreeRetriesThenTheEngineHasFailed() {
        #expect(MediaCallCoordinator.maxStartRetries == 3)
        #expect(MediaCallCoordinator.startRetryDelayMs == 500)
        var c = ready()
        var starts = 1
        while c.engineStartFailed() == .retryStartLater {
            #expect(c.retryStart() == .startEngine)
            starts += 1
            #expect(starts <= 10, "runaway retries")
            if starts > 10 { break }
        }
        #expect(starts == 4, "the first start and 3 retries")
        #expect(c.engineFailed && !c.engineRunning)
        #expect(c.retryStart() == .none)
        // A repeated input under the same conditions does not start a failed engine.
        #expect(c.audioSessionActivated() == .none)
        #expect(c.channelDidBind() == .none)
        #expect(c.setCallUp(true) == .none)
    }

    /// A change of any condition resets the failures: the engine starts again on the next full set.
    @Test func aConditionChangeResetsTheFailures() {
        let changes: [(inout MediaCallCoordinator) -> (A, A)] = [
            { ($0.channelDidClose(), $0.channelDidBind()) },
            { ($0.audioSessionDeactivated(), $0.audioSessionActivated()) },
            { ($0.setCallUp(false), $0.setCallUp(true)) },
        ]
        for change in changes {
            var c = ready()
            while c.engineStartFailed() == .retryStartLater { _ = c.retryStart() }
            #expect(c.engineFailed)
            let (off, on) = change(&c)
            #expect(off == .none, "the engine is not running")
            #expect(!c.engineFailed && c.startFailures == 0)
            #expect(on == .startEngine)
        }
    }

    /// No retry starts the engine while a condition is missing; the scheduled retry is void after the change.
    @Test func noRetryWhileAConditionIsMissing() {
        var c = ready()
        #expect(c.engineStartFailed() == .retryStartLater)
        #expect(c.channelDidClose() == .none)
        #expect(c.retryStart() == .none)
        #expect(!c.engineRunning)
        var d = ready()
        #expect(d.engineStartFailed() == .retryStartLater)
        #expect(d.audioSessionDeactivated() == .none)
        #expect(d.retryStart() == .none)
        #expect(d.audioSessionActivated() == .startEngine, "a fresh start on the condition coming back")
    }

    /// While a retry waits, a repeated input does not start the engine early.
    @Test func aRepeatedInputDoesNotJumpTheRetry() {
        var c = ready()
        #expect(c.engineStartFailed() == .retryStartLater)
        #expect(c.audioSessionActivated() == .none)
        #expect(c.channelDidBind() == .none)
        #expect(!c.engineRunning)
        #expect(c.retryStart() == .startEngine)
    }

    /// The engine's own recovery giving up stops it; only a condition change starts it again.
    @Test func engineGaveUpStopsUntilAConditionChanges() {
        var c = ready()
        c.engineStarted()
        #expect(c.engineGaveUp() == .stopEngine)
        #expect(!c.engineRunning && c.engineFailed)
        #expect(c.engineGaveUp() == .none)
        #expect(c.retryStart() == .none)
        #expect(c.audioSessionActivated() == .none)
        #expect(c.audioSessionDeactivated() == .none)
        #expect(c.audioSessionActivated() == .startEngine)
        #expect(!c.engineFailed)
    }

    @Test func nothingToFailWhenNotStarting() {
        var c = MediaCallCoordinator()
        #expect(c.engineStartFailed() == .none)
        #expect(c.retryStart() == .none)
        #expect(c.engineGaveUp() == .none)
        #expect(c.startFailures == 0 && !c.engineFailed)
    }
}
