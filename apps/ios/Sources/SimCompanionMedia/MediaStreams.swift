import Foundation

/// Sending side of one media stream: 20 ms PCM frames in, MF1 records out (FRAMING.md 7.2). The first frame after
/// init or `restart()` carries DISCONTINUITY. Sequence and timestamp advance for every frame offered, also when the
/// encoder fails, so the receiver conceals the gap. Not thread safe. Mirrors Kotlin's MediaSender.
public final class MediaSender {
    private let stream: MediaStream
    private let encoder: VoiceEncoder
    private var sequence: UInt16
    private var timestamp: UInt32
    private var discontinuity = true
    public private(set) var sent: Int64 = 0
    public private(set) var encodeFailures: Int64 = 0
    public private(set) var badFrames: Int64 = 0

    public init(stream: MediaStream, encoder: VoiceEncoder, initialSequence: UInt16 = 0, initialTimestamp: UInt32 = 0) {
        self.stream = stream
        self.encoder = encoder
        sequence = initialSequence
        timestamp = initialTimestamp
    }

    /// One MF1 record for `pcm` (`MediaConstants.frameSamples` samples), or nil (counted).
    public func frame(_ pcm: [Int16]) -> [UInt8]? {
        guard pcm.count == MediaConstants.frameSamples else { badFrames += 1; return nil }
        let seq = sequence, ts = timestamp
        sequence &+= 1
        timestamp &+= MediaConstants.ticksPerFrame
        guard let packet = encoder.encode(pcm) else { encodeFailures += 1; return nil }
        let flags = discontinuity ? MediaConstants.flagDiscontinuity : 0
        guard let record = try? MediaFrame.encode(stream: stream, sequence: seq, timestamp: ts, payload: packet, flags: flags)
        else { encodeFailures += 1; return nil }
        discontinuity = false
        sent += 1
        return record
    }

    public func restart() { discontinuity = true }

    public var logLine: String {
        "tx stream=\(stream.name) sent=\(sent) encode_fail=\(encodeFailures) bad_frames=\(badFrames) next_seq=\(sequence)"
    }
}

/// Receiving side of one media stream: MF1 records in, one 20 ms PCM frame out per playout tick. Invalid records are
/// counted per error and dropped; they never end the channel. Not thread safe. Mirrors Kotlin's MediaReceiver.
public final class MediaReceiver {
    private let expected: MediaStream
    private let decoder: VoiceDecoder
    private var jitter: JitterBuffer<MediaFrame>
    private var frameErrors: [MediaFrameError: Int] = [:]
    public private(set) var decodeFailures: Int64 = 0
    public private(set) var lastAction: PullAction = .buffering

    public init(expected: MediaStream, decoder: VoiceDecoder, config: JitterConfig = JitterConfig()) {
        self.expected = expected
        self.decoder = decoder
        jitter = JitterBuffer(config: config)
    }

    @discardableResult
    public func onRecord(_ record: [UInt8], nowMs: Int64) -> PushResult? {
        let frame: MediaFrame
        do { frame = try MediaFrame.decode(record, expected: expected) } catch {
            frameErrors[error, default: 0] += 1
            return nil
        }
        return jitter.push(sequence: frame.sequence, timestamp: frame.timestamp, flags: frame.flags, frame: frame, nowMs: nowMs)
    }

    /// Exactly `MediaConstants.frameSamples` samples; silence while buffering or when the decoder fails.
    public func pull(nowMs: Int64) -> [Int16] {
        let d = jitter.pull(nowMs: nowMs)
        lastAction = d.action
        let pcm: [Int16]?
        switch d.action {
        case .buffering: pcm = nil
        case .play: pcm = decoder.decode(d.frame!.payload)
        case .fec: pcm = decoder.decodeFec(d.frame!.payload) ?? decoder.conceal()
        case .plc, .stretch: pcm = decoder.conceal()
        }
        if pcm == nil && d.action != .buffering { decodeFailures += 1 }
        if let pcm, pcm.count == MediaConstants.frameSamples { return pcm }
        return [Int16](repeating: 0, count: MediaConstants.frameSamples)
    }

    public var stats: JitterStats { jitter.stats }
    public func frameErrorCount(_ e: MediaFrameError) -> Int { frameErrors[e, default: 0] }

    /// Counts only: never samples or payload bytes.
    public var logLine: String {
        let errs = MediaFrameError.allCases.compactMap { e in frameErrors[e].map { "\(e.rawValue)=\($0)" } }.joined(separator: ",")
        return "rx stream=\(expected.name) \(jitter.stats.logLine) decode_fail=\(decodeFailures) frame_errors=[\(errs)]"
    }

    public func reset() { jitter.clear() }
}
