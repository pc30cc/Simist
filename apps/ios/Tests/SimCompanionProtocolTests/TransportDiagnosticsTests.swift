import Testing
@testable import SimCompanionProtocol

/// EV-B04-BG-3 F12 option E: the iPhone transport's diagnostics that stay few, once per event (pure parts, Linux-tested).
@Suite struct TransportDiagnosticsTests {
    @Test func aSendWaitIsReportedOnceAtItsEndFromHalfASecondOn() {
        var m = SendWaitMeter()
        #expect(m.pumped(queued: 0, nowMs: 1_000) == nil, "no wait")
        // A wait shorter than 500 ms says nothing.
        #expect(m.pumped(queued: 2, nowMs: 1_000) == nil)
        #expect(m.pumped(queued: 0, nowMs: 1_499) == nil)
        // A longer one, over several pumps, says so once when the queue drains: from its start, with the most queued.
        #expect(m.pumped(queued: 1, nowMs: 2_000) == nil)
        #expect(m.pumped(queued: 3, nowMs: 2_200) == nil)
        #expect(m.pumped(queued: 2, nowMs: 2_400) == nil)
        #expect(m.pumped(queued: 0, nowMs: 2_500) == "BLE send waiting 500 ms (at most 3 unit(s) queued), then sent")
        #expect(m.pumped(queued: 0, nowMs: 3_000) == nil, "once per wait")
        #expect(m.linkEnded(queued: 0, nowMs: 3_000) == nil, "no wait in progress")
    }

    @Test func aSendWaitInProgressIsReportedOnceWhenTheLinkEnds() {
        var m = SendWaitMeter()
        #expect(m.pumped(queued: 4, nowMs: 10_000) == nil)
        #expect(m.pumped(queued: 5, nowMs: 10_050) == nil)
        // Also a short one: units were left unsent.
        #expect(m.linkEnded(queued: 5, nowMs: 10_120) == "BLE send waiting 120 ms (5 unit(s) still queued) when the link ended")
        #expect(m.linkEnded(queued: 0, nowMs: 10_200) == nil, "once")
        #expect(m.pumped(queued: 0, nowMs: 11_000) == nil, "the next link starts without a wait")
        #expect(m.pumped(queued: 1, nowMs: 12_000) == nil)
        #expect(m.pumped(queued: 0, nowMs: 12_700) == "BLE send waiting 700 ms (at most 1 unit(s) queued), then sent")
    }

    @Test func theRestartSummarySaysYesOrNoOnly() {
        #expect(CentralLinkRules.restartSummary(restored: true, readyOnRestored: true, restoredConnectsEnded: 2, cpuMs: 830)
            == "restart summary (first authenticated READY of this process): iOS restored Bluetooth state yes, "
            + "READY on a restored peripheral yes, restored connects ended before link up 2, process CPU 830 ms")
        #expect(CentralLinkRules.restartSummary(restored: true, readyOnRestored: false, restoredConnectsEnded: 0, cpuMs: nil)
            == "restart summary (first authenticated READY of this process): iOS restored Bluetooth state yes, "
            + "READY on a restored peripheral no, restored connects ended before link up 0")
        #expect(CentralLinkRules.restartSummary(restored: false, readyOnRestored: false, restoredConnectsEnded: 0, cpuMs: 12)
            == "restart summary (first authenticated READY of this process): iOS restored Bluetooth state no, "
            + "READY on a restored peripheral no, restored connects ended before link up 0, process CPU 12 ms")
        // No peripheral to compare with: said so, never guessed.
        #expect(CentralLinkRules.restartSummary(restored: true, readyOnRestored: nil, restoredConnectsEnded: 1, cpuMs: nil)
            .contains("READY on a restored peripheral unknown,"))
    }

    @Test func theStartDelayProbePlansAControlThenWholeAndFractionalDelays() {
        // EV-B04-BG-3 F12 option D step 2 (DEBUG builds only): which start delays iOS takes, whole seconds or not.
        let plan = StartDelayProbe.plan
        #expect(plan.first == StartDelayProbe.Step(seconds: nil), "a control without a start delay first")
        #expect(plan.dropFirst().map(\.seconds) == [1, 1.25, 2, 2.5, 5, 5.47, 10, 10.25, 16, 16.5])
        #expect(plan.dropFirst().filter { $0.whole }.map(\.seconds) == [1, 2, 5, 10, 16])
        // Each connect is bounded: its delay and a margin, then it is cancelled.
        #expect(plan.map(\.boundMs) == [10_000, 11_000, 11_250, 12_000, 12_500, 15_000, 15_470, 20_000, 20_250, 26_000, 26_500])
        #expect(StartDelayProbe.mode("front") == .front)
        #expect(StartDelayProbe.mode("background") == .background)
        #expect(StartDelayProbe.mode(nil) == nil)
        #expect(StartDelayProbe.mode("YES") == nil, "only a named mode starts it")
    }

    @Test func theStartDelayProbeWaitsForACancelsDisconnectBeforeTheNextStep() {
        // Review of option D step 2: CoreBluetooth reports a cancelled pending connect with a late didDisconnect, which the
        // next step took for its own outcome a few ms after its connect. Every outcome but a didDisconnect is cancelled,
        // and the next step waits for the cancel's didDisconnect, bounded by settleMs.
        #expect(StartDelayProbe.then(after: .noOutcome) == .cancelThenAwaitDisconnect)
        #expect(StartDelayProbe.then(after: .failed("One or more parameters were invalid. (CBErrorDomain 1)")) == .cancelThenAwaitDisconnect)
        #expect(StartDelayProbe.then(after: .connected) == .cancelThenAwaitDisconnect)
        #expect(StartDelayProbe.then(after: .disconnected("unknown")) == .next, "no second cancel after a didDisconnect")
        #expect(StartDelayProbe.settleMs == 5_000)
        #expect(StartDelayProbe.settleLine(afterStep: 3, of: 11)
            == "PROBE start delay: no disconnect within 5000 ms of the cancel after step 3/11; the next step starts "
            + "(a later disconnect would be taken for its outcome)")
    }

    @Test func theStartDelayProbeLogsOutcomesOnlyUnderItsOwnPrefix() {
        let control = StartDelayProbe.plan[0]
        let fractional = StartDelayProbe.Step(seconds: 2.5)
        let whole = StartDelayProbe.Step(seconds: 10)
        #expect(StartDelayProbe.line(step: 1, of: 11, control, .connected, afterMs: 312)
            == "PROBE start delay 1/11 none (control): connected after 312 ms")
        #expect(StartDelayProbe.line(step: 5, of: 11, fractional, .failed("The specified parameters are invalid. (CBErrorDomain 1)"), afterMs: 4)
            == "PROBE start delay 5/11 2.5 s (fractional): failed after 4 ms: The specified parameters are invalid. (CBErrorDomain 1)")
        #expect(StartDelayProbe.line(step: 8, of: 11, whole, .disconnected("unknown"), afterMs: 10_020)
            == "PROBE start delay 8/11 10 s (whole): disconnected after 10020 ms: unknown")
        #expect(StartDelayProbe.line(step: 8, of: 11, whole, .noOutcome, afterMs: 20_003)
            == "PROBE start delay 8/11 10 s (whole): no outcome after 20003 ms: cancelled")
        for l in [StartDelayProbe.started(.background), StartDelayProbe.foundGateway, StartDelayProbe.done,
                  StartDelayProbe.settleLine(afterStep: 1, of: 11)] {
            #expect(l.hasPrefix("PROBE start delay"))
        }
        #expect(StartDelayProbe.started(.background)
            == "PROBE start delay: 11 connects (DEBUG build), runs once the app is in the background; the link session is not started")
    }
}
