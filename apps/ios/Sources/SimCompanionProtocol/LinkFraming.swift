// LF1 link framing — see packages/protocol/FRAMING.md (normative).
// Bytes handled here are untrusted; nothing in this file may trigger side effects beyond
// bounded buffering. Mirrors the Kotlin implementation; both are checked against the
// shared Python-generated vectors.

public enum LinkFraming {
    public static let version: UInt8 = 1
    public static let firstHeaderBytes = 10
    public static let continuationHeaderBytes = 6
    public static let minUnitBytes = 11
    public static let flagFirst: UInt8 = 0x1
    public static let flagLast: UInt8 = 0x2
    public static let reservedFlagMask: UInt8 = 0xC
    public static let maxFragmentIndex = 0xFFFF

    /// Valid LF1 channel bytes. Raw values mirror the proto `Channel` enum numbers.
    public enum Channel: UInt8, CaseIterable, Sendable {
        case control = 1
        case bulk = 2
        case media = 3
    }

    public enum EncodeError: Error, Equatable {
        case recordSeqOutOfRange
        case unitSizeTooSmall
        case recordLengthOutOfRange
        case tooManyFragments
    }

    /// Encodes `record` into link units no larger than `maxUnitSize`.
    public static func encode(
        channel: Channel,
        recordSeq: Int,
        record: [UInt8],
        maxUnitSize: Int,
        maxRecordBytes: Int = ProtocolLimits.maxRecordBytes
    ) throws -> [[UInt8]] {
        guard (0...0xFFFF).contains(recordSeq) else { throw EncodeError.recordSeqOutOfRange }
        guard maxUnitSize >= minUnitBytes else { throw EncodeError.unitSizeTooSmall }
        guard !record.isEmpty, record.count <= maxRecordBytes else { throw EncodeError.recordLengthOutOfRange }

        var units: [[UInt8]] = []
        var pos = 0
        var index = 0
        while pos < record.count {
            let first = index == 0
            let header = first ? firstHeaderBytes : continuationHeaderBytes
            let take = min(maxUnitSize - header, record.count - pos)
            guard index <= maxFragmentIndex else { throw EncodeError.tooManyFragments }
            let last = pos + take == record.count
            let flags: UInt8 = (first ? flagFirst : 0) | (last ? flagLast : 0)
            var unit: [UInt8] = []
            unit.reserveCapacity(header + take)
            unit.append((version << 4) | flags)
            unit.append(channel.rawValue)
            appendU16(&unit, recordSeq)
            appendU16(&unit, index)
            if first { appendU32(&unit, UInt32(record.count)) }
            unit.append(contentsOf: record[pos..<(pos + take)])
            units.append(unit)
            pos += take
            index += 1
        }
        return units
    }

    static func appendU16(_ b: inout [UInt8], _ v: Int) {
        b.append(UInt8((v >> 8) & 0xFF))
        b.append(UInt8(v & 0xFF))
    }

    static func appendU32(_ b: inout [UInt8], _ v: UInt32) {
        b.append(UInt8((v >> 24) & 0xFF))
        b.append(UInt8((v >> 16) & 0xFF))
        b.append(UInt8((v >> 8) & 0xFF))
        b.append(UInt8(v & 0xFF))
    }

    static func u16(_ b: [UInt8], _ off: Int) -> Int {
        (Int(b[off]) << 8) | Int(b[off + 1])
    }

    static func u32(_ b: [UInt8], _ off: Int) -> UInt32 {
        (UInt32(b[off]) << 24) | (UInt32(b[off + 1]) << 16) | (UInt32(b[off + 2]) << 8) | UInt32(b[off + 3])
    }
}

public enum LinkFramingError: String, CaseIterable, Error, Sendable {
    case truncatedHeader = "TRUNCATED_HEADER"
    case unsupportedVersion = "UNSUPPORTED_VERSION"
    case reservedFlags = "RESERVED_FLAGS"
    case unknownChannel = "UNKNOWN_CHANNEL"
    case badFragmentIndex = "BAD_FRAGMENT_INDEX"
    case emptyRecord = "EMPTY_RECORD"
    case recordTooLarge = "RECORD_TOO_LARGE"
    case emptyFragment = "EMPTY_FRAGMENT"
    case lengthOverflow = "LENGTH_OVERFLOW"
    case lengthMismatch = "LENGTH_MISMATCH"
    case orphanContinuation = "ORPHAN_CONTINUATION"
    case unexpectedRecordSeq = "UNEXPECTED_RECORD_SEQ"
    case interleavedFirst = "INTERLEAVED_FIRST"
    case tooManyIncomplete = "TOO_MANY_INCOMPLETE"
    case reassemblyBudget = "REASSEMBLY_BUDGET"
    case failed = "FAILED"
}

public enum ReassemblyEvent: Equatable, Sendable {
    case record(channel: LinkFraming.Channel, recordSeq: Int, bytes: [UInt8])
    case pending
    case error(LinkFramingError)
}

/// Fail-closed LF1 receiver for ONE link session. Not thread-safe: the connection owner
/// (an actor) serializes calls. Discard the instance when the link session ends.
public struct LinkReassembler: Sendable {
    private struct Partial: Sendable {
        let seq: Int
        let length: Int
        var lastIndex: Int
        var buffer: [UInt8]
    }

    private let maxRecordBytes: Int
    private let maxReassemblyBytes: Int
    private let maxConcurrentIncomplete: Int
    private var expectedSeq: [LinkFraming.Channel: Int] = [.control: 0, .bulk: 0, .media: 0]
    private var partials: [LinkFraming.Channel: Partial] = [:]
    public private(set) var reservedByteCount = 0
    public private(set) var failed = false
    public var incompleteCount: Int { partials.count }

    public init(
        maxRecordBytes: Int = ProtocolLimits.maxRecordBytes,
        maxReassemblyBytes: Int = ProtocolLimits.maxReassemblyBytesPerPeer,
        maxConcurrentIncomplete: Int = ProtocolLimits.maxConcurrentIncompleteRecords
    ) {
        self.maxRecordBytes = maxRecordBytes
        self.maxReassemblyBytes = maxReassemblyBytes
        self.maxConcurrentIncomplete = maxConcurrentIncomplete
    }

    public mutating func accept(_ unit: [UInt8]) -> ReassemblyEvent {
        do {
            return try acceptOrThrow(unit)
        } catch let e as LinkFramingError {
            failed = true
            partials.removeAll()
            reservedByteCount = 0
            return .error(e)
        } catch {
            preconditionFailure("unexpected error type")
        }
    }

    private mutating func acceptOrThrow(_ u: [UInt8]) throws -> ReassemblyEvent {
        if failed { throw LinkFramingError.failed }
        if u.count < LinkFraming.continuationHeaderBytes { throw LinkFramingError.truncatedHeader }
        let vf = u[0]
        if vf >> 4 != LinkFraming.version { throw LinkFramingError.unsupportedVersion }
        let flags = vf & 0x0F
        if flags & LinkFraming.reservedFlagMask != 0 { throw LinkFramingError.reservedFlags }
        guard let channel = LinkFraming.Channel(rawValue: u[1]) else { throw LinkFramingError.unknownChannel }
        let seq = LinkFraming.u16(u, 2)
        let index = LinkFraming.u16(u, 4)
        let first = flags & LinkFraming.flagFirst != 0
        let last = flags & LinkFraming.flagLast != 0

        if first {
            if u.count < LinkFraming.firstHeaderBytes { throw LinkFramingError.truncatedHeader }
            if index != 0 { throw LinkFramingError.badFragmentIndex }
            if partials[channel] != nil { throw LinkFramingError.interleavedFirst }
            if seq != expectedSeq[channel] { throw LinkFramingError.unexpectedRecordSeq }
            let declared = LinkFraming.u32(u, 6)
            if declared == 0 { throw LinkFramingError.emptyRecord }
            if UInt64(declared) > UInt64(maxRecordBytes) { throw LinkFramingError.recordTooLarge }
            let length = Int(declared)
            let dataLen = u.count - LinkFraming.firstHeaderBytes
            if dataLen == 0 { throw LinkFramingError.emptyFragment }
            if dataLen > length { throw LinkFramingError.lengthOverflow }
            if !last {
                if partials.count >= maxConcurrentIncomplete { throw LinkFramingError.tooManyIncomplete }
                if reservedByteCount + length > maxReassemblyBytes { throw LinkFramingError.reassemblyBudget }
            }
            if last != (dataLen == length) { throw LinkFramingError.lengthMismatch }
            let data = Array(u[LinkFraming.firstHeaderBytes...])
            if last {
                expectedSeq[channel] = (seq + 1) & 0xFFFF
                return .record(channel: channel, recordSeq: seq, bytes: data)
            }
            // Bounded by maxRecordBytes and the reassembly budget checked above.
            var buffer = data
            buffer.reserveCapacity(length)
            partials[channel] = Partial(seq: seq, length: length, lastIndex: 0, buffer: buffer)
            reservedByteCount += length
            return .pending
        }

        guard var p = partials[channel] else { throw LinkFramingError.orphanContinuation }
        if seq != p.seq { throw LinkFramingError.unexpectedRecordSeq }
        if index != p.lastIndex + 1 { throw LinkFramingError.badFragmentIndex }
        let dataLen = u.count - LinkFraming.continuationHeaderBytes
        if dataLen == 0 { throw LinkFramingError.emptyFragment }
        if p.buffer.count + dataLen > p.length { throw LinkFramingError.lengthOverflow }
        p.buffer.append(contentsOf: u[LinkFraming.continuationHeaderBytes...])
        p.lastIndex = index
        let complete = p.buffer.count == p.length
        if last != complete { throw LinkFramingError.lengthMismatch }
        if !last {
            partials[channel] = p
            return .pending
        }
        partials[channel] = nil
        reservedByteCount -= p.length
        expectedSeq[channel] = (seq + 1) & 0xFFFF
        return .record(channel: channel, recordSeq: seq, bytes: p.buffer)
    }
}
