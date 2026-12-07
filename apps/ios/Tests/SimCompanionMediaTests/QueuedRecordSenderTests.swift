import Testing
@testable import SimCompanionMedia

/// The iPhone's uplink sender in front of the MEDIA channel (review round 1): one drain waits on the channel's context
/// however many records come, the DISCONTINUITY carry on real MF1 records, the backlog wait and the age drop through
/// the drain, a refused send, and nothing after close. Synthetic records and a fake context only.
@Suite struct QueuedRecordSenderTests {
    /// The channel's context and the channel, as fakes: posted blocks run only when the test says so.
    final class Rig: @unchecked Sendable {
        var now: Int64 = 0
        var posted: [@Sendable () -> Void] = []
        var backlog = 0
        var accept = true
        var sent: [[UInt8]] = []
        lazy var sender = QueuedRecordSender(
            clock: { [unowned self] in self.now },
            post: { [unowned self] block in self.posted.append(block) },
            backlog: { [unowned self] in self.backlog },
            send: { [unowned self] r in
                guard self.accept else { return false }
                self.sent.append(r)
                return true
            })

        /// Runs what was posted to the channel's context, in order.
        func runContext() {
            while !posted.isEmpty { posted.removeFirst()() }
        }
    }

    private func record(_ seq: UInt16, flags: UInt8 = 0) -> [UInt8] {
        try! MediaFrame.encode(stream: .uplink, sequence: seq, timestamp: UInt32(seq) * MediaConstants.ticksPerFrame,
                               payload: [UInt8(truncatingIfNeeded: seq), 0x5A, 0xA5, 0x3C], flags: flags)
    }

    private func frames(_ records: [[UInt8]]) -> [MediaFrame] { records.map { try! MediaFrame.decode($0, expected: .uplink) } }

    /// Eight records while the context is stalled: one drain waits, the newest five go out in order.
    @Test func oneDrainWaitsHoweverManyRecordsCome() {
        let rig = Rig()
        for s: UInt16 in 1...8 { #expect(rig.sender.send(record(s))) }
        #expect(rig.posted.count == 1, "a single drain waits on the channel's context")
        #expect(rig.sender.drainPending)
        #expect(rig.sent.isEmpty, "nothing is sent off the channel's context")
        rig.runContext()
        #expect(!rig.sender.drainPending)
        #expect(frames(rig.sent).map(\.sequence) == [4, 5, 6, 7, 8])
        #expect(rig.sender.queue.snapshot.droppedOverflow == 3)
        // The next record schedules the next drain.
        #expect(rig.sender.send(record(9)))
        #expect(rig.posted.count == 1)
        rig.runContext()
        #expect(frames(rig.sent).map(\.sequence) == [4, 5, 6, 7, 8, 9])
    }

    /// A new stream's first record (DISCONTINUITY) is dropped by the overflow: the first record sent carries the flag,
    /// and every other byte (header and payload) is as it was offered.
    @Test func aDroppedDiscontinuityPassesToTheNextRecordSent() throws {
        let rig = Rig()
        let first = record(0, flags: MediaConstants.flagDiscontinuity)
        let offered = (0..<7).map { $0 == 0 ? first : record(UInt16($0)) }
        for r in offered { rig.sender.send(r) }
        rig.runContext()
        let out = frames(rig.sent)
        #expect(out.map(\.sequence) == [2, 3, 4, 5, 6])
        #expect(out.map(\.discontinuity) == [true, false, false, false, false])
        var expected = offered[2]
        expected[2] |= MediaConstants.flagDiscontinuity
        #expect(rig.sent[0] == expected, "only the flags byte changed")
        #expect(rig.sent[0].count > 12)
        #expect(Array(rig.sent[1...]) == Array(offered[3...]))
        #expect(rig.sender.queue.snapshot.carriedDiscontinuity == 1)
    }

    /// A full backlog makes the record wait for a later drain; a record that waited more than 60 ms is dropped there
    /// (and its DISCONTINUITY carried), so only fresh records reach the channel once the backlog falls.
    @Test func theBacklogWaitsAndStaleRecordsAreDroppedAtTheNextDrain() {
        let rig = Rig()
        rig.backlog = 4
        rig.sender.send(record(0, flags: MediaConstants.flagDiscontinuity))
        rig.runContext()
        #expect(rig.sent.isEmpty)
        #expect(rig.sender.queue.snapshot.waits == 1)
        rig.now = 20
        rig.sender.send(record(1))
        rig.runContext()
        #expect(rig.sent.isEmpty, "still waiting")
        rig.backlog = 0
        rig.now = 61
        rig.sender.send(record(2))
        rig.runContext()
        let out = frames(rig.sent)
        #expect(out.map(\.sequence) == [1, 2], "record 0 was 61 ms old")
        #expect(out.map(\.discontinuity) == [true, false])
        #expect(rig.sender.queue.snapshot.droppedLate == 1)
    }

    /// A refused record ends the drain (the channel is closing); after close nothing is queued, and a drain that
    /// was already posted sends nothing.
    @Test func refusedAndClosed() {
        let rig = Rig()
        rig.accept = false
        rig.sender.send(record(1))
        rig.sender.send(record(2))
        rig.runContext()
        #expect(rig.sent.isEmpty)
        #expect(rig.sender.queue.snapshot.refused == 1)
        rig.accept = true
        rig.sender.send(record(3))
        rig.sender.close()
        #expect(!rig.sender.send(record(4)))
        rig.runContext()
        #expect(rig.sent.isEmpty)
        #expect(rig.posted.isEmpty)
    }
}
