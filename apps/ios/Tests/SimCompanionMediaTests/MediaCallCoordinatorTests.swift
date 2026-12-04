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
}
