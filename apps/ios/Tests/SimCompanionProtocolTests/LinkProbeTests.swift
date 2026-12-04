import Testing
@testable import SimCompanionProtocol

// LT1 link probe and the bounded send queue (packages/protocol/LINK.md sections 5 and 8).

/// Loopback whose delivery is either synchronous (re-entrant, like the RecordLink tests) or
/// deferred until `drain()` (asynchronous, like a real radio). `mutate` lets a test corrupt,
/// drop or redirect units on their way from the echo side back to the probe.
private final class LoopTransport: UnitTransport {
    let maxUnitBytes: Int
    let deferred: Bool
    weak var peer: LoopTransport?
    private var handler: (([UInt8]) -> Void)?
    private var pending: [[UInt8]] = []
    var mutate: (([UInt8]) -> [UInt8]?)?

    init(mtu: Int, deferred: Bool) {
        maxUnitBytes = mtu
        self.deferred = deferred
    }

    func send(_ unit: [UInt8]) {
        guard let out = mutate.map({ $0(unit) }) ?? unit else { return }
        if deferred { peer?.pending.append(out) } else { peer?.handler?(out) }
    }

    func onReceive(_ handler: @escaping ([UInt8]) -> Void) { self.handler = handler }
    func close() { handler = nil }

    /// Deliver queued units on both ends until nothing is left (deferred mode).
    static func drain(_ a: LoopTransport, _ b: LoopTransport) {
        while !a.pending.isEmpty || !b.pending.isEmpty {
            for t in [a, b] where !t.pending.isEmpty {
                let unit = t.pending.removeFirst()
                t.handler?(unit)
            }
        }
    }
}

private final class Rig {
    let probeSide: LoopTransport
    let echoSide: LoopTransport
    let probeLink: RecordLink
    let echoLink: RecordLink
    let probe: LinkProbe
    var started: [Int] = []
    var finished: [LinkProbeResult]?

    init(mtu: Int, deferred: Bool, steps: [LinkProbeStep] = LinkProbePlan.standard) {
        probeSide = LoopTransport(mtu: mtu, deferred: deferred)
        echoSide = LoopTransport(mtu: mtu, deferred: deferred)
        probeSide.peer = echoSide
        echoSide.peer = probeSide
        probeLink = RecordLink(transport: probeSide)
        echoLink = RecordLink(transport: echoSide)
        let clock = ClockBox()
        probe = LinkProbe(link: probeLink, steps: steps, clock: { clock.tick() })
        let echo = echoLink
        echoLink.onRecord = { channel, bytes in try? echo.send(channel, bytes) }
        probe.onStepStarted = { [unowned self] i in self.started.append(i) }
        probe.onFinished = { [unowned self] r in self.finished = r }
    }

    func run() {
        probe.start()
        if probeSide.deferred { LoopTransport.drain(probeSide, echoSide) }
    }
}

/// A monotonic fake clock: every read advances 1 ms.
private final class ClockBox {
    private var t: UInt64 = 0
    func tick() -> UInt64 { t += 1_000_000; return t }
}

@Suite struct LinkProbeTests {
    @Test(arguments: [20, 182, 512])
    func standardPlanPassesOverSynchronousLoopback(mtu: Int) throws {
        let rig = Rig(mtu: mtu, deferred: false)
        rig.run()
        let results = try #require(rig.finished)
        #expect(results.count == LinkProbePlan.standard.count)
        #expect(results.allSatisfy { $0.passed })
        #expect(rig.started == Array(0..<LinkProbePlan.standard.count))
        #expect(!rig.probe.isRunning)
        #expect(results.map(\.bytes).reduce(0, +) == LinkProbePlan.standard.flatMap(\.sizes).reduce(0, +))
    }

    @Test func standardPlanPassesOverDeferredLoopback() throws {
        let rig = Rig(mtu: 182, deferred: true)
        rig.run()
        let results = try #require(rig.finished)
        #expect(results.count == LinkProbePlan.standard.count)
        #expect(results.allSatisfy { $0.passed })
    }

    @Test func elapsedTimeComesFromTheInjectedClock() throws {
        let rig = Rig(mtu: 182, deferred: false, steps: [LinkProbeStep(.control, [5])])
        rig.run()
        let r = try #require(rig.finished?.first)
        #expect(r.passed)
        #expect(r.elapsedNanos == 1_000_000)   // one clock read at the start, one at the end
    }

    @Test func corruptedEchoIsAMismatchAndStopsTheProbe() throws {
        let rig = Rig(mtu: 182, deferred: false)
        // Flip the last byte of every unit the echo side sends back (LF1 headers stay valid).
        rig.echoSide.mutate = { unit in var u = unit; u[u.count - 1] ^= 0xFF; return u }
        rig.run()
        let results = try #require(rig.finished)
        #expect(results.count == 1)
        #expect(results[0].outcome == .mismatch(record: 0))
        #expect(!rig.probe.isRunning)
    }

    @Test func echoOnAnotherChannelIsReported() throws {
        let rig = Rig(mtu: 182, deferred: false, steps: [LinkProbeStep(.bulk, [8])])
        let echo = rig.echoLink
        echo.onRecord = { _, bytes in try? echo.send(.media, bytes) }
        rig.run()
        #expect(rig.finished?.first?.outcome == .wrongChannel(record: 0))
    }

    @Test func droppedEchoTimesOutAndStaleTimersAreIgnored() throws {
        let rig = Rig(mtu: 182, deferred: false, steps: [LinkProbeStep(.control, [1, 2, 3])])
        var n = 0
        let echo = rig.echoLink
        echo.onRecord = { channel, bytes in   // echo only the first record of the burst
            n += 1
            if n == 1 { try? echo.send(channel, bytes) }
        }
        rig.run()
        #expect(rig.finished == nil)
        #expect(rig.probe.currentStep == 0)
        rig.probe.timeout(step: 7)            // not the current step: ignored
        #expect(rig.probe.isRunning)
        rig.probe.timeout(step: 0)
        #expect(rig.finished?.first?.outcome == .timedOut(received: 1))
        rig.probe.timeout(step: 0)            // after the end: ignored
        #expect(rig.finished?.count == 1)
    }

    @Test func malformedUnitFromPeerIsALinkError() throws {
        let rig = Rig(mtu: 182, deferred: false)
        rig.echoSide.mutate = { unit in var u = unit; u[0] = 0x23; return u }   // wrong LF1 version
        rig.run()
        #expect(rig.finished?.first?.outcome == .linkError("UNSUPPORTED_VERSION"))
    }

    @Test func transportFailureEndsTheProbe() throws {
        let rig = Rig(mtu: 182, deferred: true)
        rig.probe.start()   // records are queued, not yet delivered
        rig.probe.transportFailed("disconnected")
        #expect(rig.finished?.first?.outcome == .linkError("disconnected"))
        #expect(!rig.probe.isRunning)
    }

    @Test func payloadIsDeterministicAndSeedSensitive() {
        let a = LinkProbe.payload(size: 64, seed: LinkProbe.seed(step: 3, record: 1))
        #expect(a == LinkProbe.payload(size: 64, seed: LinkProbe.seed(step: 3, record: 1)))
        #expect(a != LinkProbe.payload(size: 64, seed: LinkProbe.seed(step: 3, record: 2)))
        #expect(LinkProbe.payload(size: 0, seed: 1).isEmpty)
        // Golden prefix: the low byte of each of the first four SplitMix64 outputs from seed 0
        // (0xE220A8397B1DCDAF, 0x6E789E6AA1B965F4, 0x06C45D188009454F, 0xF88BB8A8724C81EC).
        #expect(LinkProbe.payload(size: 4, seed: 0) == [0xAF, 0xF4, 0x4F, 0xEC])
    }
}

@Suite struct BoundedUnitQueueTests {
    @Test func fifoOrderAndAccounting() {
        var q = BoundedUnitQueue(maxUnits: 4, maxBytes: 100)
        #expect(q.isEmpty && q.peek() == nil && q.poll() == nil)
        try? q.offer([1]); try? q.offer([2, 2]); try? q.offer([3, 3, 3])
        #expect(q.count == 3 && q.queuedBytes == 6)
        #expect(q.peek() == [1])
        #expect(q.count == 3)               // peek does not remove
        #expect(q.poll() == [1])
        #expect(q.poll() == [2, 2])
        #expect(q.queuedBytes == 3)
        #expect(q.poll() == [3, 3, 3])
        #expect(q.isEmpty && q.queuedBytes == 0)
    }

    @Test func unitLimitRejectsWithoutChangingTheQueue() throws {
        var q = BoundedUnitQueue(maxUnits: 2, maxBytes: 100)
        try q.offer([1])
        try q.offer([2])
        #expect(throws: BoundedUnitQueue.Overflow.tooManyUnits(limit: 2)) { try q.offer([3]) }
        #expect(q.count == 2 && q.queuedBytes == 2)
        q.poll()
        try q.offer([3])                    // room again after draining
        #expect(q.poll() == [2] && q.poll() == [3])
    }

    @Test func byteLimitRejectsWithoutChangingTheQueue() throws {
        var q = BoundedUnitQueue(maxUnits: 10, maxBytes: 5)
        try q.offer([1, 1, 1])
        #expect(throws: BoundedUnitQueue.Overflow.tooManyBytes(limit: 5)) { try q.offer([2, 2, 2]) }
        #expect(q.count == 1 && q.queuedBytes == 3)
        try q.offer([2, 2])                 // exactly at the limit is allowed
        #expect(q.queuedBytes == 5)
    }

    @Test func orderSurvivesCompactionOverManyOperations() throws {
        var q = BoundedUnitQueue(maxUnits: 50, maxBytes: 10_000)
        var next = 0, expect = 0
        for round in 0..<2_000 {
            let adds = (round % 3) + 1
            for _ in 0..<adds where q.count < 50 { try q.offer([UInt8(next & 0xFF), UInt8(next >> 8 & 0xFF)]); next += 1 }
            let takes = (round % 2) + 1
            for _ in 0..<takes {
                guard let u = q.poll() else { break }
                #expect(u == [UInt8(expect & 0xFF), UInt8(expect >> 8 & 0xFF)])
                expect += 1
            }
        }
        while let u = q.poll() {
            #expect(u == [UInt8(expect & 0xFF), UInt8(expect >> 8 & 0xFF)])
            expect += 1
        }
        #expect(expect == next && q.queuedBytes == 0)
    }

    @Test func clearEmptiesEverything() throws {
        var q = BoundedUnitQueue(maxUnits: 3, maxBytes: 30)
        try q.offer([1]); try q.offer([2])
        q.clear()
        #expect(q.isEmpty && q.queuedBytes == 0 && q.peek() == nil)
        try q.offer([9])
        #expect(q.poll() == [9])
    }
}
