import Testing
@testable import SimCompanionMedia

/// FRAMING.md 7.7: the sender's bounded, age-limited queue (drop before sealing, DISCONTINUITY carry). Synthetic
/// records only. Mirrors MediaSendQueueTest.kt.
@Suite struct MediaSendQueueTests {
    private func record(_ seq: UInt16, flags: UInt8 = 0) -> [UInt8] {
        try! MediaFrame.encode(stream: .uplink, sequence: seq, timestamp: UInt32(seq) * MediaConstants.ticksPerFrame,
                               payload: [UInt8(truncatingIfNeeded: seq), 0x5A], flags: flags)
    }

    private func seqs(_ records: [[UInt8]]) -> [UInt16] { records.map { try! MediaFrame.decode($0).sequence } }

    @Test func constantsAreTheDefaults() {
        let q = MediaSendQueue()
        #expect(q.maxQueuedFrames == 5 && q.maxAgeMs == 60 && q.maxBacklogFrames == 4)
    }

    @Test func ageBoundaryAt60And61Ms() {
        let q = MediaSendQueue()
        var out: [[UInt8]] = []
        q.offer(record(1), nowMs: 1000)
        q.drain(nowMs: 1060, backlog: { 0 }, send: { out.append($0); return true })
        #expect(seqs(out) == [1], "exactly max_age_ms old is still sent")
        q.offer(record(2), nowMs: 2000)
        q.drain(nowMs: 2061, backlog: { 0 }, send: { out.append($0); return true })
        #expect(seqs(out) == [1], "one ms older is dropped")
        #expect(q.snapshot.droppedLate == 1 && q.snapshot.sent == 1)
    }

    @Test func aFullBacklogMakesRecordsWaitThenTheyAgeOut() {
        let q = MediaSendQueue()
        var out: [[UInt8]] = []
        var backlog = 4
        for i in 0..<3 { q.offer(record(UInt16(i)), nowMs: 1000 + Int64(i) * 20) }
        q.drain(nowMs: 1040, backlog: { backlog }, send: { out.append($0); return true })
        #expect(out.isEmpty && q.queued == 3 && q.snapshot.waits == 1)
        q.drain(nowMs: 1061, backlog: { backlog }, send: { out.append($0); return true })
        #expect(out.isEmpty && q.queued == 2 && q.snapshot.droppedLate == 1, "the oldest aged out while waiting")
        backlog = 3
        q.drain(nowMs: 1080, backlog: { backlog }, send: { out.append($0); backlog += 1; return true })
        #expect(seqs(out) == [1], "one leaves, then the backlog is full again")
        #expect(q.queued == 1 && q.snapshot.maxBacklogSeen == 4)
    }

    @Test func overflowDropsTheOldestAndOrderIsKept() {
        let q = MediaSendQueue()
        for i in 0..<8 { #expect(q.offer(record(UInt16(i)), nowMs: 1000)) }
        #expect(q.queued == 5 && q.snapshot.droppedOverflow == 3)
        var out: [[UInt8]] = []
        q.drain(nowMs: 1000, backlog: { 0 }, send: { out.append($0); return true })
        #expect(seqs(out) == [3, 4, 5, 6, 7])
        #expect(q.queued == 0 && q.snapshot.sent == 5)
    }

    @Test func aDroppedDiscontinuityPassesToTheNextRecordSent() throws {
        let q = MediaSendQueue()
        q.offer(record(0, flags: MediaConstants.flagDiscontinuity), nowMs: 0)
        q.offer(record(1), nowMs: 50)
        var out: [[UInt8]] = []
        q.drain(nowMs: 100, backlog: { 0 }, send: { out.append($0); return true })
        #expect(out.count == 1)
        let f = try MediaFrame.decode(out[0], expected: .uplink)
        #expect(f.discontinuity, "the flag moved to the next record sent")
        #expect(f.sequence == 1 && f.timestamp == MediaConstants.ticksPerFrame, "that record keeps its own numbers")
        #expect(f.payload == [1, 0x5A])
        #expect(q.snapshot.carriedDiscontinuity == 1)
        // Once carried, later records go out unflagged.
        q.offer(record(2), nowMs: 100)
        q.drain(nowMs: 100, backlog: { 0 }, send: { out.append($0); return true })
        #expect(try !MediaFrame.decode(out[1]).discontinuity)
    }

    @Test func aDiscontinuityDroppedOnOverflowIsCarriedToo() throws {
        let q = MediaSendQueue(maxQueuedFrames: 2)
        q.offer(record(0, flags: MediaConstants.flagDiscontinuity), nowMs: 0)
        q.offer(record(1), nowMs: 0)
        q.offer(record(2), nowMs: 0)
        var out: [[UInt8]] = []
        q.drain(nowMs: 0, backlog: { 0 }, send: { out.append($0); return true })
        #expect(seqs(out) == [1, 2])
        #expect(try MediaFrame.decode(out[0]).discontinuity && !MediaFrame.decode(out[1]).discontinuity)
    }

    @Test func nothingIsSentAfterClose() {
        let q = MediaSendQueue()
        q.offer(record(1), nowMs: 0)
        q.close()
        var out: [[UInt8]] = []
        q.drain(nowMs: 0, backlog: { 0 }, send: { out.append($0); return true })
        #expect(out.isEmpty && q.queued == 0)
        #expect(!q.offer(record(2), nowMs: 0))
        q.drain(nowMs: 0, backlog: { 0 }, send: { out.append($0); return true })
        #expect(out.isEmpty)
    }

    @Test func aRefusedSendStopsTheDrain() {
        let q = MediaSendQueue()
        for i in 0..<3 { q.offer(record(UInt16(i)), nowMs: 0) }
        var calls = 0
        q.drain(nowMs: 0, backlog: { 0 }, send: { _ in calls += 1; return false })
        #expect(calls == 1 && q.snapshot.refused == 1 && q.snapshot.sent == 0 && q.queued == 2)
    }

    @Test func logLineCarriesCountsOnly() {
        let q = MediaSendQueue()
        let secret: [UInt8] = [0xC0, 0xFF, 0xEE, 0x42]
        q.offer(try! MediaFrame.encode(stream: .uplink, sequence: 7, timestamp: 0, payload: secret), nowMs: 0)
        q.drain(nowMs: 100, backlog: { 0 }, send: { _ in true })
        let line = q.logLine
        #expect(line.hasPrefix("sendq "))
        #expect(!line.contains("c0ff") && !line.contains("C0FF") && !line.contains("192"))
        let fields = line.dropFirst("sendq ".count).split(separator: " ")
        #expect(fields.allSatisfy { f in
            let kv = f.split(separator: "=")
            return kv.count == 2 && Int(kv[1]) != nil
        }, "every field is a name and a number")
    }
}
