import Foundation
import Testing
@testable import SimCompanionProtocol

// LF1 records end to end over a UnitTransport (packages/protocol/LINK.md section 6).

/// Synchronous in-memory loopback: `send` on one end delivers the unit to the other end's
/// handler. Test-only; it records every unit size it carries so tests can check MTU compliance.
private final class InMemoryUnitTransport: UnitTransport {
    let maxUnitBytes: Int
    private var handler: (([UInt8]) -> Void)?
    weak var peer: InMemoryUnitTransport?
    var sentSizes: [Int] = []

    init(maxUnitBytes: Int) { self.maxUnitBytes = maxUnitBytes }

    func send(_ unit: [UInt8]) {
        sentSizes.append(unit.count)
        peer?.handler?(unit)
    }

    func onReceive(_ handler: @escaping ([UInt8]) -> Void) { self.handler = handler }
    func close() { handler = nil }

    static func pair(_ mtu: Int) -> (InMemoryUnitTransport, InMemoryUnitTransport) {
        let a = InMemoryUnitTransport(maxUnitBytes: mtu)
        let b = InMemoryUnitTransport(maxUnitBytes: mtu)
        a.peer = b
        b.peer = a
        return (a, b)
    }
}

private final class Sink {
    var records: [(channel: LinkFraming.Channel, bytes: [UInt8])] = []
    var errors: [LinkFramingError] = []
}

/// Keeps both links and transports alive for the test (RecordLink holds its handler weakly).
private struct Harness {
    let a: RecordLink
    let b: RecordLink
    let ta: InMemoryUnitTransport
    let tb: InMemoryUnitTransport
    let atB: Sink
    let atA: Sink
}

private func harness(mtu: Int) -> Harness {
    let (ta, tb) = InMemoryUnitTransport.pair(mtu)
    let a = RecordLink(transport: ta)
    let b = RecordLink(transport: tb)
    let atB = Sink()
    let atA = Sink()
    b.onRecord = { ch, bytes in atB.records.append((ch, bytes)) }
    b.onError = { e in atB.errors.append(e) }
    a.onRecord = { ch, bytes in atA.records.append((ch, bytes)) }
    a.onError = { e in atA.errors.append(e) }
    return Harness(a: a, b: b, ta: ta, tb: tb, atB: atB, atA: atA)
}

/// Deterministic bytes (SplitMix64) so the tests are reproducible on every platform.
private func bytes(_ n: Int, seed: UInt64) -> [UInt8] {
    var s = seed
    var out: [UInt8] = []
    out.reserveCapacity(n)
    for _ in 0..<n {
        s &+= 0x9E37_79B9_7F4A_7C15
        var z = s
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        out.append(UInt8(truncatingIfNeeded: z ^ (z >> 31)))
    }
    return out
}

@Suite struct RecordLinkTests {
    @Test func smallRecordFitsOneUnit() throws {
        let h = harness(mtu: 185)
        let rec = bytes(40, seed: 1)
        try h.a.send(.control, rec)
        #expect(h.ta.sentSizes.count == 1)
        #expect(h.atB.errors.isEmpty)
        #expect(h.atB.records.count == 1)
        #expect(h.atB.records.first?.channel == .control)
        #expect(h.atB.records.first?.bytes == rec)
    }

    @Test func largeRecordFragmentsToMtuAndReassembles() throws {
        let mtu = 32
        let h = harness(mtu: mtu)
        let rec = bytes(5_000, seed: 2)
        try h.a.send(.bulk, rec)
        #expect(h.ta.sentSizes.count > 1)
        #expect(h.ta.sentSizes.allSatisfy { $0 <= mtu })
        #expect(h.atB.errors.isEmpty)
        #expect(h.atB.records.map(\.bytes) == [rec])
    }

    @Test func sequentialRecordsArriveInOrder() throws {
        let h = harness(mtu: 64)
        let recs = (0..<50).map { bytes(1 + $0 * 7, seed: UInt64(100 + $0)) }
        for r in recs { try h.a.send(.control, r) }
        #expect(h.atB.errors.isEmpty)
        #expect(h.atB.records.map(\.bytes) == recs)
    }

    @Test func everyChannelIsCarried() throws {
        let h = harness(mtu: 48)
        var sent: [LinkFraming.Channel: [UInt8]] = [:]
        for ch in LinkFraming.Channel.allCases {
            let rec = bytes(300, seed: UInt64(ch.rawValue))
            sent[ch] = rec
            try h.a.send(ch, rec)
        }
        #expect(h.atB.errors.isEmpty)
        #expect(h.atB.records.count == sent.count)
        for r in h.atB.records { #expect(sent[r.channel] == r.bytes) }
    }

    @Test func bothDirectionsAreIndependent() throws {
        let h = harness(mtu: 40)
        let ab = bytes(400, seed: 7)
        let ba = bytes(250, seed: 8)
        try h.a.send(.control, ab)
        try h.b.send(.control, ba)
        #expect(h.atB.records.map(\.bytes) == [ab])
        #expect(h.atA.records.map(\.bytes) == [ba])
        #expect(h.atA.errors.isEmpty && h.atB.errors.isEmpty)
    }

    /// The sender's per-channel sequence must wrap at 0xFFFF exactly as the reassembler expects.
    @Test func sequenceWrapsWithoutDesync() throws {
        let h = harness(mtu: 64)
        let n = 0x10000 + 3
        for i in 0..<n { try h.a.send(.control, [UInt8(truncatingIfNeeded: i)]) }
        #expect(h.atB.errors.isEmpty)
        #expect(h.atB.records.count == n)
        #expect(h.atB.records.last?.bytes == [UInt8(truncatingIfNeeded: n - 1)])
    }

    /// A rejected record sends nothing and must not advance the sequence (else the next record desyncs).
    @Test func rejectedRecordDoesNotDesyncTheSequence() throws {
        let h = harness(mtu: 64)
        try h.a.send(.control, bytes(10, seed: 1))
        let sentBefore = h.ta.sentSizes.count
        #expect(throws: LinkFraming.EncodeError.self) { try h.a.send(.control, []) }
        #expect(throws: LinkFraming.EncodeError.self) {
            try h.a.send(.control, [UInt8](repeating: 0, count: ProtocolLimits.maxRecordBytes + 1))
        }
        #expect(h.ta.sentSizes.count == sentBefore)
        let next = bytes(20, seed: 2)
        try h.a.send(.control, next)
        #expect(h.atB.errors.isEmpty)
        #expect(h.atB.records.count == 2)
        #expect(h.atB.records.last?.bytes == next)
    }

    @Test func malformedUnitSurfacesAnLf1Error() {
        let h = harness(mtu: 64)
        // A unit with an unsupported LF1 version nibble (0x2_) delivered straight to B.
        h.ta.send([0x23, 1, 0, 0, 0, 0, 0, 0, 0, 1, 0x7F])
        #expect(h.atB.errors == [.unsupportedVersion])
    }
}
