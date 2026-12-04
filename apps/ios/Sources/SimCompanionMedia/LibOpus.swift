// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): ios/TwoTellCore/Sources/TwoTellCore/LibOpus.swift
import COpus
import Foundation

/// Encodes one 20 ms mono PCM16 frame (`MediaConstants.frameSamples`) to one Opus packet.
public protocol VoiceEncoder: AnyObject {
    /// One packet of 1...`maxPayloadBytes` bytes, or nil when the codec failed (counted, not sent).
    func encode(_ pcm: [Int16]) -> [UInt8]?
}

/// Decodes Opus packets to 20 ms mono PCM16 frames; every call returns exactly one frame or nil.
public protocol VoiceDecoder: AnyObject {
    func decode(_ packet: [UInt8]) -> [Int16]?
    /// Rebuilds the frame before `nextPacket` from its in-band FEC (FRAMING.md 7.5 FEC).
    func decodeFec(_ nextPacket: [UInt8]) -> [Int16]?
    /// Packet-loss concealment for one missing frame.
    func conceal() -> [Int16]?
}

/// Mono Opus encoder on the vendored libopus 1.5.2 with the media.opus profile: VOIP, voice signal, wideband,
/// 32 kbit/s constrained VBR, complexity 5, in-band FEC at 10 % expected loss, no DTX. Not thread safe.
public final class LibOpusEncoder: VoiceEncoder {
    private let state: OpaquePointer
    private var out = [UInt8](repeating: 0, count: MediaConstants.maxPayloadBytes)

    public init?(bitrate: Int = MediaConstants.bitrateBps, complexity: Int = MediaConstants.complexity) {
        var err: Int32 = 0
        guard let st = opus_encoder_create(Int32(MediaConstants.sampleRateHz), Int32(MediaConstants.channels),
                                           OPUS_APPLICATION_VOIP, &err), err == OPUS_OK else { return nil }
        state = st
        guard copus_encoder_set_bitrate(st, Int32(bitrate)) == OPUS_OK,
              copus_encoder_set_complexity(st, Int32(min(max(complexity, 0), 10))) == OPUS_OK,
              copus_encoder_set_signal_voice(st) == OPUS_OK,
              copus_encoder_set_max_bandwidth_wideband(st) == OPUS_OK,
              copus_encoder_set_vbr(st, 1) == OPUS_OK,
              copus_encoder_set_vbr_constraint(st, 1) == OPUS_OK,
              copus_encoder_set_dtx(st, MediaConstants.dtx ? 1 : 0) == OPUS_OK,
              copus_encoder_set_inband_fec(st, MediaConstants.inbandFec ? 1 : 0) == OPUS_OK,
              copus_encoder_set_packet_loss_perc(st, Int32(MediaConstants.expectedPacketLossPercent)) == OPUS_OK
        else { opus_encoder_destroy(st); return nil }
    }

    deinit { opus_encoder_destroy(state) }

    public func encode(_ pcm: [Int16]) -> [UInt8]? {
        guard pcm.count == MediaConstants.frameSamples else { return nil }
        let cap = Int32(out.count)
        let n = out.withUnsafeMutableBufferPointer { o in
            pcm.withUnsafeBufferPointer { p in opus_encode(state, p.baseAddress!, Int32(pcm.count), o.baseAddress!, cap) }
        }
        guard n >= Int32(MediaConstants.minPayloadBytes), n <= cap else { return nil }
        return Array(out.prefix(Int(n)))
    }
}

/// Mono Opus decoder on libopus. Not thread safe: use from one queue.
public final class LibOpusDecoder: VoiceDecoder {
    private let state: OpaquePointer
    private let frame = MediaConstants.frameSamples

    public init?() {
        var err: Int32 = 0
        guard let st = opus_decoder_create(Int32(MediaConstants.sampleRateHz), Int32(MediaConstants.channels), &err),
              err == OPUS_OK else { return nil }
        state = st
    }

    deinit { opus_decoder_destroy(state) }

    public func decode(_ packet: [UInt8]) -> [Int16]? {
        guard !packet.isEmpty else { return nil }
        var pcm = [Int16](repeating: 0, count: MediaConstants.maxDecodedSamples)
        let cap = Int32(pcm.count)
        let n = pcm.withUnsafeMutableBufferPointer { o in
            packet.withUnsafeBufferPointer { p in opus_decode(state, p.baseAddress, Int32(packet.count), o.baseAddress!, cap, 0) }
        }
        guard n == Int32(frame) else { return nil }
        return Array(pcm.prefix(frame))
    }

    public func decodeFec(_ nextPacket: [UInt8]) -> [Int16]? {
        guard !nextPacket.isEmpty else { return nil }
        var pcm = [Int16](repeating: 0, count: frame)
        let n = pcm.withUnsafeMutableBufferPointer { o in
            nextPacket.withUnsafeBufferPointer { p in
                opus_decode(state, p.baseAddress, Int32(nextPacket.count), o.baseAddress!, Int32(frame), 1)
            }
        }
        return n == Int32(frame) ? pcm : nil
    }

    public func conceal() -> [Int16]? {
        var pcm = [Int16](repeating: 0, count: frame)
        let n = pcm.withUnsafeMutableBufferPointer { o in opus_decode(state, nil, 0, o.baseAddress!, Int32(frame), 0) }
        return n == Int32(frame) ? pcm : nil
    }
}
