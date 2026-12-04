// LS1 stream framing for L2CAP CoC channels (FRAMING.md section 5; ADR-0008 PROPOSED).
// Frame = u32 big-endian length || record, 1 <= length <= limit. Mirrors StreamFraming.kt and the Python reference
// packages/test-vectors/generator/gen_stream_framing_vectors.py.

/// constants.json `l2cap`. The tests fail if they drift.
public enum L2capConstants {
    public static let lengthPrefixBytes = 4
    public static let minRecordBytes = 1
    public static let maxChannelHandshakeRecordBytes = 256
    public static let channelMode: UInt8 = 3
    public static let bindingMarker = "L2"
    public static let offerIdBytes = 16
    public static let prologueBytes = 61
    public static let maxTrackedOffers = 32
}

/// constants.json `l2cap.stream_errors`, in order.
public enum StreamFramingError: String, CaseIterable, Error, Sendable {
    case zeroLength = "ZERO_LENGTH"
    case tooLong = "TOO_LONG"
    case truncatedHeader = "TRUNCATED_HEADER"
    case truncatedRecord = "TRUNCATED_RECORD"
    case afterEnd = "AFTER_END"
    case failed = "FAILED"
}

public enum StreamFraming {
    /// One LS1 frame. Throws for an empty record or one longer than `limit`.
    public static func encode(_ record: [UInt8], limit: Int) throws(StreamFramingError) -> [UInt8] {
        if record.count < L2capConstants.minRecordBytes { throw .zeroLength }
        if record.count > limit { throw .tooLong }
        let n = UInt32(record.count)
        var out: [UInt8] = [UInt8(n >> 24), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)]
        out.reserveCapacity(L2capConstants.lengthPrefixBytes + record.count)
        out.append(contentsOf: record)
        return out
    }
}

/// Incremental LS1 decoder (FRAMING.md 5.3). Records are delivered synchronously from `feed`; the limit is
/// `handshakeLimit` until `handshakeFinished()`, then `maxRecordBytes`, and it is read when a header completes, so a
/// switch made while a record is delivered applies to the next header in the same chunk. A length is checked before
/// its body is reserved; at most 4 + limit bytes are buffered. The first error ends the decoder (fail-closed).
/// Not thread-safe: the platform adapter feeds it from one queue.
public final class StreamDeframer {
    private enum State { case open, ended, failed }

    private let handshakeLimit: Int
    private let maxRecordBytes: Int
    private var state = State.open
    private var switched = false
    private var header: [UInt8] = []
    private var body: [UInt8]? = nil
    private var bodyNeed = 0

    public init(handshakeLimit: Int = L2capConstants.maxChannelHandshakeRecordBytes,
                maxRecordBytes: Int = ProtocolLimits.maxRecordBytes) {
        self.handshakeLimit = handshakeLimit
        self.maxRecordBytes = maxRecordBytes
        header.reserveCapacity(L2capConstants.lengthPrefixBytes)
    }

    /// The limit the next header is checked against.
    public var limit: Int { switched ? maxRecordBytes : handshakeLimit }

    /// Bytes held for the record in progress (header + reserved body), for tests of the allocation bound.
    public var bufferedCapacity: Int { L2capConstants.lengthPrefixBytes + (body == nil ? 0 : bodyNeed) }

    /// The channel handshake finished: later headers are checked against `maxRecordBytes`.
    public func handshakeFinished() { switched = true }

    /// Consumes `chunk`; calls `onRecord` for each complete record, in order. Returns nil, or the error that ended the
    /// decoder (records delivered before it stay delivered).
    @discardableResult
    public func feed(_ chunk: ArraySlice<UInt8>, onRecord: ([UInt8]) -> Void) -> StreamFramingError? {
        switch state {
        case .failed: return fail(.failed)
        case .ended: return fail(.afterEnd)
        case .open: break
        }
        var i = chunk.startIndex
        let end = chunk.endIndex
        while i < end {
            if body == nil {
                let take = min(L2capConstants.lengthPrefixBytes - header.count, end - i)
                header.append(contentsOf: chunk[i..<(i + take)])
                i += take
                if header.count < L2capConstants.lengthPrefixBytes { break }
                let n = (UInt64(header[0]) << 24) | (UInt64(header[1]) << 16) | (UInt64(header[2]) << 8) | UInt64(header[3])
                if n < UInt64(L2capConstants.minRecordBytes) { return fail(.zeroLength) }
                if n > UInt64(limit) { return fail(.tooLong) }
                bodyNeed = Int(n)
                var b: [UInt8] = []
                b.reserveCapacity(bodyNeed)
                body = b
            } else {
                let take = min(bodyNeed - body!.count, end - i)
                body!.append(contentsOf: chunk[i..<(i + take)])
                i += take
            }
            if let b = body, b.count == bodyNeed {
                body = nil
                header.removeAll(keepingCapacity: true)
                onRecord(b)
                if state != .open { return .failed } // closed from inside onRecord
            }
        }
        return nil
    }

    @discardableResult
    public func feed(_ chunk: [UInt8], onRecord: ([UInt8]) -> Void) -> StreamFramingError? {
        feed(chunk[...], onRecord: onRecord)
    }

    /// The stream ended. Returns nil at a frame boundary, else the error.
    @discardableResult
    public func end() -> StreamFramingError? {
        switch state {
        case .failed: return fail(.failed)
        case .ended: return fail(.afterEnd)
        case .open: break
        }
        if body != nil { return fail(.truncatedRecord) }
        if !header.isEmpty { return fail(.truncatedHeader) }
        state = .ended
        return nil
    }

    /// Ends the decoder without an error (the channel closed locally); later input answers `.failed`.
    public func close() {
        state = .failed
        body = nil
        header.removeAll()
    }

    private func fail(_ e: StreamFramingError) -> StreamFramingError {
        state = .failed
        body = nil
        header.removeAll()
        return e
    }
}
