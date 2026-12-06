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
}
