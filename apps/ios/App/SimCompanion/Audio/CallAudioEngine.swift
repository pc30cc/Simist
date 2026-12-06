import AVFoundation
import os
import SimCompanionMedia

/// The iPhone's call audio I/O (WS-A): AVAudioEngine with the system's voice processing (echo cancellation, noise
/// suppression, AGC) on the input node, the microphone tapped and converted to 16 kHz mono for the uplink, and the
/// downlink played from `CallMediaPipeline`'s sample ring through an `AVAudioSourceNode`.
///
/// Hook for the CallKit controller (WS-I) and the coordinator:
/// - before fulfilling CXStartCallAction / CXAnswerCallAction: `CallAudioSession.configureForCall()`;
/// - `provider(_:didActivate:)`: `engine.start(audioSession:pipeline:)` with the pipeline bound to the call's MEDIA
///   channel (records in via `pipeline.receive(record:)`, out via its `sendRecord`);
/// - `provider(_:didDeactivate:)` and call end: `engine.stop()`.
/// The engine never activates the audio session and runs only between those two calls; the app's `audio` background
/// mode serves only that active CallKit session (ADR-0008 decision 7, amendment 2026-12-04): no silent audio, no
/// keepalive (spec §15/§20). Logs carry counts and route port types only.
final class CallAudioEngine: @unchecked Sendable {
    enum State: String { case idle, running, stopped }
    enum StartError: Error { case alreadyUsed, noInputFormat, converter, voiceProcessing(Error), engine(Error) }

    private let queue = DispatchQueue(label: "com.example.simcompanion.media.engine")
    private let log = Logger(subsystem: "com.example.simcompanion.companion", category: "media")
    private var engine: AVAudioEngine?
    private var source: AVAudioSourceNode?
    private var pipeline: CallMediaPipeline?
    private var feeder: DispatchSourceTimer?
    private var statsTimer: DispatchSourceTimer?
    private var configObserver: NSObjectProtocol?
    private(set) var state: State = .idle
    private var restarts = 0
    /// More counts for the stats and stop lines (the uplink send queue's); set before `start`.
    var statsSuffix: (@Sendable () -> String)?

    /// Starts audio I/O for the active CallKit call. Call from `provider(_:didActivate:)` only.
    func start(audioSession: AVAudioSession, pipeline: CallMediaPipeline) throws {
        try queue.sync {
            guard state == .idle else { throw StartError.alreadyUsed }
            self.pipeline = pipeline
            do {
                try startIO()
            } catch {
                teardownIO()
                state = .stopped
                log.error("MEDIA1 engine start failed: \(String(describing: error), privacy: .public)")
                throw error
            }
            state = .running
            startTimers(pipeline)
            log.notice("MEDIA1 engine started \(CallAudioSession.routeSummary(audioSession), privacy: .public)")
        }
    }

    /// Stops audio I/O. Call from `provider(_:didDeactivate:)` and when the call ends. Idempotent.
    func stop() {
        queue.sync {
            guard state == .running else { state = .stopped; return }
            state = .stopped
            feeder?.cancel(); feeder = nil
            statsTimer?.cancel(); statsTimer = nil
            if let o = configObserver { NotificationCenter.default.removeObserver(o); configObserver = nil }
            teardownIO()
            if let p = pipeline { log.notice("MEDIA1 engine stopped restarts=\(self.restarts, privacy: .public) \(p.logLine, privacy: .public) | \(self.statsSuffix?() ?? "", privacy: .public)") }
            pipeline = nil
        }
    }

    // MARK: - I/O (on `queue`)

    private func startIO() throws {
        guard let pipeline else { return }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        do { try input.setVoiceProcessingEnabled(true) } catch { throw StartError.voiceProcessing(error) }
        let hw = input.outputFormat(forBus: 0)
        guard hw.sampleRate > 0, hw.channelCount > 0 else { throw StartError.noInputFormat }
        guard let capture = CaptureConverter(from: hw) else { throw StartError.converter }
        // 20 ms of hardware frames per tap call; the system may deliver other sizes, the pipeline re-chunks.
        let tapFrames = AVAudioFrameCount(hw.sampleRate / 50)
        input.installTap(onBus: 0, bufferSize: tapFrames, format: hw) { [capture, pipeline] buffer, _ in
            let samples = capture.convert(buffer)
            if !samples.isEmpty { pipeline.captured(samples) }
        }

        guard let playFormat = AVAudioFormat(standardFormatWithSampleRate: Double(MediaConstants.sampleRateHz),
                                             channels: AVAudioChannelCount(MediaConstants.channels)) else {
            throw StartError.converter
        }
        let ring = pipeline.ring
        let node = AVAudioSourceNode(format: playFormat) { _, _, frameCount, audioBufferList in
            // Real-time thread: copy from the ring only (no allocation, no logging, no decoding).
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            for buffer in abl {
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                ring.read(into: data, Int(frameCount))
            }
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: playFormat)
        pipeline.fillPlayout()
        engine.prepare()
        do { try engine.start() } catch { throw StartError.engine(error) }
        self.engine = engine
        source = node
        if configObserver == nil {
            configObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil
            ) { [weak self] _ in
                guard let engine = self else { return }
                engine.queue.async { [weak engine] in engine?.restartAfterConfigurationChange() }
            }
        }
    }

    private func teardownIO() {
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        if let source { engine.detach(source) }
        source = nil
        self.engine = nil
    }

    /// The route or hardware format changed (headset, Bluetooth, speaker): rebuild the I/O with the new formats. The
    /// uplink restarts as a new MF1 stream (DISCONTINUITY) so the gateway's jitter buffer starts over.
    private func restartAfterConfigurationChange() {
        guard state == .running, let pipeline else { return }
        restarts += 1
        teardownIO()
        pipeline.restartUplink()
        do {
            try startIO()
            log.notice("MEDIA1 engine restarted after configuration change n=\(self.restarts, privacy: .public)")
        } catch {
            log.error("MEDIA1 engine restart failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func startTimers(_ pipeline: CallMediaPipeline) {
        // Playout ticks follow the device: every 10 ms the ring is topped up to two frames (CallMediaPipeline).
        let f = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "com.example.simcompanion.media.playout", qos: .userInteractive))
        f.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(2))
        f.setEventHandler { [pipeline] in pipeline.fillPlayout() }
        f.resume()
        feeder = f
        let s = DispatchSource.makeTimerSource(queue: queue)
        s.schedule(deadline: .now() + 5, repeating: 5)
        let suffix = statsSuffix
        s.setEventHandler { [weak self, pipeline] in
            self?.log.notice("MEDIA1 stats \(pipeline.logLine, privacy: .public) | \(suffix?() ?? "", privacy: .public)")
        }
        s.resume()
        statsTimer = s
    }
}
