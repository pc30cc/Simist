import AVFoundation
import SimCompanionMedia

/// Converts the microphone tap's buffers (hardware format, after voice processing) to the media format: 16 kHz mono
/// 16-bit (FRAMING.md 7.4). Used only from the tap's thread.
final class CaptureConverter: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let outFormat: AVAudioFormat

    init?(from input: AVAudioFormat) {
        guard let out = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(MediaConstants.sampleRateHz),
                                      channels: AVAudioChannelCount(MediaConstants.channels), interleaved: true),
              let conv = AVAudioConverter(from: input, to: out) else { return nil }
        outFormat = out
        converter = conv
    }

    /// The input block hands the converter one buffer, then reports no more data for this call.
    private final class OneShot: @unchecked Sendable {
        var buffer: AVAudioPCMBuffer?
        init(_ b: AVAudioPCMBuffer) { buffer = b }
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> [Int16] {
        let ratio = outFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return [] }
        let source = OneShot(buffer)
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            guard let b = source.buffer else { inputStatus.pointee = .noDataNow; return nil }
            source.buffer = nil
            inputStatus.pointee = .haveData
            return b
        }
        guard status != .error, let channels = out.int16ChannelData, out.frameLength > 0 else { return [] }
        return Array(UnsafeBufferPointer(start: channels[0], count: Int(out.frameLength)))
    }
}
