import AVFoundation
import SimCompanionMedia

/// Converts the capture pump's mono Float32 buffers at the hardware rate (channel 0 after voice processing) to the
/// media format: 16 kHz mono 16-bit (FRAMING.md 7.4). Its output buffer and input hand-over are allocated once and
/// reused (audio r2 U4). Used only from the capture pump (the engine queue), never from a real-time thread.
final class CaptureConverter: @unchecked Sendable {
    /// The pump's buffer format: mono Float32 at the hardware rate.
    let inputFormat: AVAudioFormat
    private let converter: AVAudioConverter
    private let out: AVAudioPCMBuffer
    private let source = OneShot()

    /// `rate`: the hardware rate; `maxFrames`: the largest buffer the pump hands over.
    init?(rate: Double, maxFrames: AVAudioFrameCount) {
        guard rate > 0, maxFrames > 0,
              let input = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(MediaConstants.sampleRateHz),
                                            channels: AVAudioChannelCount(MediaConstants.channels), interleaved: true),
              let conv = AVAudioConverter(from: input, to: outFormat) else { return nil }
        let capacity = AVAudioFrameCount(Double(maxFrames) * outFormat.sampleRate / rate) + 32
        guard let buffer = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return nil }
        inputFormat = input
        converter = conv
        out = buffer
    }

    /// The input block hands the converter one buffer, then reports no more data for this call.
    private final class OneShot: @unchecked Sendable {
        var buffer: AVAudioPCMBuffer?
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> [Int16] {
        guard buffer.frameLength > 0 else { return [] }
        out.frameLength = 0
        source.buffer = buffer
        let source = self.source
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            guard let b = source.buffer else { inputStatus.pointee = .noDataNow; return nil }
            source.buffer = nil
            inputStatus.pointee = .haveData
            return b
        }
        source.buffer = nil
        guard status != .error, let channels = out.int16ChannelData, out.frameLength > 0 else { return [] }
        return Array(UnsafeBufferPointer(start: channels[0], count: Int(out.frameLength)))
    }
}
