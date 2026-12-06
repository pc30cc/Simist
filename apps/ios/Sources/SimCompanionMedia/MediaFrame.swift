import Foundation

/// MF1 media frames (packages/protocol/FRAMING.md section 7, PROPOSED): one frame per record on the `media` channel.
/// The record already comes out of the authenticated session; MF1 adds no cryptography. Values mirror
/// constants.json `media` (checked by MediaFrameTests).
public enum MediaConstants {
    public static let version: UInt8 = 1
    public static let headerBytes = 12
    public static let minPayloadBytes = 1
    public static let maxPayloadBytes = 1275
    public static let timestampHz = 48_000
    public static let codecOpus: UInt8 = 1
    public static let flagDiscontinuity: UInt8 = 0x01
    public static let reservedFlagMask: UInt8 = 0xFE

    // Opus profile (media.opus).
    public static let sampleRateHz = 16_000
    public static let channels = 1
    public static let frameMs = 20
    public static let frameSamples = 320
    public static let ticksPerFrame: UInt32 = 960
    public static let bitrateBps = 32_000
    public static let complexity = 5
    public static let inbandFec = true
    public static let expectedPacketLossPercent = 10
    public static let dtx = false
    public static let maxDecodedSamples = 1920

    // Sending (media.send, FRAMING.md 7.7).
    public static let sendMaxQueuedFrames = 5
    public static let sendMaxAgeMs: Int64 = 60
    public static let sendMaxBacklogFrames = 4
}

/// `media.streams`.
public enum MediaStream: UInt8, CaseIterable, Sendable {
    /// Gateway → companion: the far end's voice.
    case downlink = 1
    /// Companion → gateway: the iPhone user's voice.
    case uplink = 2

    public var name: String { self == .downlink ? "downlink" : "uplink" }
}

/// `media.frame_errors`, in the decoder's check order.
public enum MediaFrameError: String, Error, CaseIterable, Sendable {
    case tooShort = "TOO_SHORT"
    case badVersion = "BAD_VERSION"
    case unknownCodec = "UNKNOWN_CODEC"
    case reservedFlags = "RESERVED_FLAGS"
    case badStream = "BAD_STREAM"
    case wrongStream = "WRONG_STREAM"
    case emptyPayload = "EMPTY_PAYLOAD"
    case payloadTooLong = "PAYLOAD_TOO_LONG"
    case lengthMismatch = "LENGTH_MISMATCH"
}

/// One decoded MF1 frame. `payload` is the Opus packet; it is never logged.
public struct MediaFrame: Sendable, Equatable, CustomStringConvertible {
    public let codec: UInt8
    public let flags: UInt8
    public let stream: MediaStream
    public let sequence: UInt16
    public let timestamp: UInt32
    public let payload: [UInt8]

    public var discontinuity: Bool { flags & MediaConstants.flagDiscontinuity != 0 }

    /// Counts only: never the payload bytes.
    public var description: String {
        "MediaFrame(stream=\(stream.name), seq=\(sequence), ts=\(timestamp), flags=\(flags), bytes=\(payload.count))"
    }

    static let codecs: Set<UInt8> = [MediaConstants.codecOpus]

    /// FRAMING.md 7.2: refusals in this order; nothing is produced on a refusal.
    public static func encode(codec: UInt8, flags: UInt8, stream: UInt8, sequence: UInt16, timestamp: UInt32,
                              payload: [UInt8]) throws(MediaFrameError) -> [UInt8] {
        guard codecs.contains(codec) else { throw .unknownCodec }
        guard flags & MediaConstants.reservedFlagMask == 0 else { throw .reservedFlags }
        guard MediaStream(rawValue: stream) != nil else { throw .badStream }
        guard payload.count >= MediaConstants.minPayloadBytes else { throw .emptyPayload }
        guard payload.count <= MediaConstants.maxPayloadBytes else { throw .payloadTooLong }
        var out = [UInt8]()
        out.reserveCapacity(MediaConstants.headerBytes + payload.count)
        out.append(MediaConstants.version)
        out.append(codec)
        out.append(flags)
        out.append(stream)
        out.append(UInt8(sequence >> 8)); out.append(UInt8(truncatingIfNeeded: sequence))
        out.append(UInt8(timestamp >> 24)); out.append(UInt8(truncatingIfNeeded: timestamp >> 16))
        out.append(UInt8(truncatingIfNeeded: timestamp >> 8)); out.append(UInt8(truncatingIfNeeded: timestamp))
        out.append(UInt8(payload.count >> 8)); out.append(UInt8(truncatingIfNeeded: payload.count))
        out.append(contentsOf: payload)
        return out
    }

    public static func encode(stream: MediaStream, sequence: UInt16, timestamp: UInt32, payload: [UInt8],
                              flags: UInt8 = 0) throws(MediaFrameError) -> [UInt8] {
        try encode(codec: MediaConstants.codecOpus, flags: flags, stream: stream.rawValue, sequence: sequence,
                   timestamp: timestamp, payload: payload)
    }

    /// FRAMING.md 7.3: checks in this order; the first failing check is thrown.
    public static func decode(_ record: [UInt8], expected: MediaStream? = nil) throws(MediaFrameError) -> MediaFrame {
        guard record.count >= MediaConstants.headerBytes else { throw .tooShort }
        guard record[0] == MediaConstants.version else { throw .badVersion }
        let codec = record[1]
        guard codecs.contains(codec) else { throw .unknownCodec }
        let flags = record[2]
        guard flags & MediaConstants.reservedFlagMask == 0 else { throw .reservedFlags }
        guard let stream = MediaStream(rawValue: record[3]) else { throw .badStream }
        if let expected, stream != expected { throw .wrongStream }
        let length = Int(record[10]) << 8 | Int(record[11])
        guard length >= MediaConstants.minPayloadBytes else { throw .emptyPayload }
        guard length <= MediaConstants.maxPayloadBytes else { throw .payloadTooLong }
        guard record.count - MediaConstants.headerBytes == length else { throw .lengthMismatch }
        let seq = UInt16(record[4]) << 8 | UInt16(record[5])
        let ts = UInt32(record[6]) << 24 | UInt32(record[7]) << 16 | UInt32(record[8]) << 8 | UInt32(record[9])
        return MediaFrame(codec: codec, flags: flags, stream: stream, sequence: seq, timestamp: ts,
                          payload: Array(record[MediaConstants.headerBytes...]))
    }
}
