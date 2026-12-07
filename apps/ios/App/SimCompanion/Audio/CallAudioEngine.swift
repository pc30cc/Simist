import AVFoundation
import os
import SimCompanionMedia

/// The iPhone's call audio I/O (WS-A): AVAudioEngine with the system's voice processing (echo cancellation, noise
/// suppression, AGC) on the input node, and the downlink played from `CallMediaPipeline`'s sample ring through an
/// `AVAudioSourceNode`. Capture (audio r2 U4): an `AVAudioSinkNode` on the input copies channel 0 of each I/O buffer
/// into a capture ring (1 s at the hardware rate; a stride for an interleaved input; no allocation, no logging), and a
/// 5 ms pump on the engine queue reads it into a preallocated mono buffer, runs the microphone silence check, converts
/// to 16 kHz and hands the samples to the pipeline (whose records go through the send queue of FRAMING.md 7.7). The
/// playout feeder tops the ring up every 5 ms.
///
/// Hook for the CallKit controller (WS-I) and the coordinator:
/// - before fulfilling CXStartCallAction / CXAnswerCallAction: `CallAudioSession.configureForCall()`;
/// - `provider(_:didActivate:)`: `engine.start(audioSession:pipeline:)` with the pipeline bound to the call's MEDIA
///   channel (records in via `pipeline.receive(record:)`, out via its `sendRecord`);
/// - `provider(_:didDeactivate:)` and call end: `engine.stop()`.
/// The engine never activates the audio session and runs only between those two calls; the app's `audio` background
/// mode serves only that active CallKit session (ADR-0008 decision 7, amendment 2026-12-04): no silent audio, no
/// keepalive (spec §15/§20). Logs carry counts and route port types only.
///
/// Recovery (audio r2 U3), on the engine queue and only while the state is `.running` (which `MediaCallAudio` keeps
/// only while `MediaCallCoordinator`'s three conditions hold): a configuration change of the current AVAudioEngine, a
/// route change, the end of an interruption and a 1 s watchdog each go through `EngineDecision` (whose `sessionActive`
/// is CallKit's activation as the coordinator holds it: set by `start`, cleared by `stop`) and `EngineRecovery`: keep,
/// restart the same engine, rebuild a new AVAudioEngine around the same pipeline (the uplink restarts as a new MF1
/// stream, DISCONTINUITY, on a rebuild only; the playout low-water mark forgets the old engine's render sizes), or
/// retry 100 ms later. Restarts, rebuilds and retries share one budget of 20 steps, refilled only after 10 s of
/// running with no step (review round 1). When it runs out the state becomes `.failed` and `onFailed` tells
/// `MediaCallAudio` (main queue), which stops the engine and tells the coordinator.
/// Voice processing that cannot be enabled, or an engine that cannot start with it, is retried once in a new
/// AVAudioEngine with voice processing off (`vp=off`) for the rest of this call; each call tries it again.
final class CallAudioEngine: @unchecked Sendable {
    enum State: String { case idle, running, failed, stopped }
    enum StartError: Error { case alreadyUsed, noInputFormat, converter, voiceProcessing(Error), engine(Error) }

    /// The engine queue: recovery, the capture pump and the stats (user-interactive: the pump carries the uplink).
    private let queue = DispatchQueue(label: "com.example.simcompanion.media.engine", qos: .userInteractive)
    private let log = Logger(subsystem: "com.example.simcompanion.companion", category: "media")
    private let clock: @Sendable () -> Int64
    // Everything below is used on `queue` only.
    /// The call's current AVAudioEngine, from `start` to `stop` (a fresh one replaces it on a rebuild).
    private var engine: AVAudioEngine?
    /// The graph of `engine` is built and was started (EngineDecision's `running`).
    private var ioUp = false
    /// The formats `engine` was built with, read from its own nodes.
    private var built: EngineFormat?
    private var source: AVAudioSourceNode?
    private var sink: AVAudioSinkNode?
    /// Capture state of the current graph (hardware rate): the sink node's ring, the pump's buffer, the converter.
    private var captureRing: SampleRing?
    private var captureBuffer: AVAudioPCMBuffer?
    private var captureConverter: CaptureConverter?
    /// For the whole call (its rate follows the graph).
    private var silence: CaptureSilenceCheck?
    private var pipeline: CallMediaPipeline?
    private var feeder: DispatchSourceTimer?
    private var pump: DispatchSourceTimer?
    private var statsTimer: DispatchSourceTimer?
    private var watchdog: DispatchSourceTimer?
    /// `AVAudioEngineConfigurationChange` of the current AVAudioEngine only (registered again for each new one).
    private var configObserver: NSObjectProtocol?
    private var routeObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    /// CallKit's activation as `MediaCallCoordinator` holds it (`audioActive`): `start` is called only on the
    /// coordinator's `.startEngine`, which needs it, and `stop` on its `.stopEngine`, which every deactivation gives.
    private var callKitActive = false
    private var interrupted = false
    private var retryPending = false
    private var recovery = EngineRecovery()
    /// Voice processing for this call (off after the fallback).
    private var voiceProcessing = true
    private var restarts = 0
    private(set) var state: State = .idle
    /// More counts for the stats and stop lines (the uplink send queue's); set before `start`.
    var statsSuffix: (@Sendable () -> String)?
    /// The engine's recovery gave up (state `.failed`); called on the main queue. Set before `start`.
    var onFailed: (@Sendable () -> Void)?
    /// The microphone silence check's events (`CaptureSilenceCheck`); called on the main queue. Set before `start`.
    var onMicEvent: (@Sendable (CaptureSilenceCheck.Event) -> Void)?
    /// Latency components at the start (I/O buffer, input and output latency), for the summary line.
    private var latencyLine = ""

    init(clock: @escaping @Sendable () -> Int64 = { Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000) }) {
        self.clock = clock
    }

    /// Starts audio I/O for the active CallKit call. Call from `provider(_:didActivate:)` only.
    func start(audioSession: AVAudioSession, pipeline: CallMediaPipeline) throws {
        try queue.sync {
            guard state == .idle else { throw StartError.alreadyUsed }
            self.pipeline = pipeline
            recovery.reset()
            do {
                try buildWithFallback()
            } catch {
                teardownIO()
                engine = nil
                state = .stopped
                log.error("MEDIA1 engine start failed: \(String(describing: error), privacy: .public)")
                throw error
            }
            callKitActive = true
            state = .running
            recovery.engineRunning(nowMs: clock())
            observeSession()
            startTimers(pipeline)
            let s = audioSession
            latencyLine = "io_ms=\(Self.ms(s.ioBufferDuration)) in_lat_ms=\(Self.ms(s.inputLatency)) out_lat_ms=\(Self.ms(s.outputLatency))"
            let f = built.map { "hw_rate=\(Int($0.inputRate)) hw_ch=\($0.inputChannels)" } ?? "hw_rate=0 hw_ch=0"
            log.notice("MEDIA1 engine started vp=\(self.voiceProcessing ? "on" : "off", privacy: .public) \(f, privacy: .public) \(self.latencyLine, privacy: .public) \(CallAudioSession.routeSummary(audioSession), privacy: .public)")
        }
    }

    /// Stops audio I/O. Call from `provider(_:didDeactivate:)` and when the call ends. Idempotent. Returns the
    /// summary line of this engine's run (counts only), nil if it never ran.
    @discardableResult
    func stop() -> String? {
        queue.sync { () -> String? in
            guard state == .running || state == .failed else { state = .stopped; return nil }
            state = .stopped
            callKitActive = false
            stopTimers()
            unobserveSession()
            teardownIO()
            engine = nil
            var summary: String?
            if let p = pipeline {
                log.notice("MEDIA1 engine stopped \(self.recoveryCounts, privacy: .public) \(p.logLine, privacy: .public) | \(self.statsSuffix?() ?? "", privacy: .public)")
                let mic = silence?.logLine ?? "mic=none"
                let line = "\(p.summary.logLine) \(mic) \(latencyLine) \(recoveryCounts) | \(statsSuffix?() ?? "")"
                log.notice("MEDIA1 call summary \(line, privacy: .public)")
                summary = line
            }
            pipeline = nil
            silence = nil
            return summary
        }
    }

    private static func ms(_ seconds: TimeInterval) -> String { String(format: "%.1f", seconds * 1000) }

    // MARK: - I/O (on `queue`)

    /// Builds and starts `engine` (a fresh AVAudioEngine if there is none); with voice processing on, a failure to
    /// enable it or to start is retried once in a new AVAudioEngine with it off, for the rest of the call.
    private func buildWithFallback() throws {
        if engine == nil { engine = AVAudioEngine() }
        do {
            try buildIO(voiceProcessing: voiceProcessing)
        } catch let error as StartError {
            guard voiceProcessing else { throw error }
            switch error {
            case .voiceProcessing, .engine: break
            default: throw error
            }
            teardownIO()
            engine = AVAudioEngine()
            voiceProcessing = false
            log.notice("MEDIA1 voice processing failed (\(String(describing: error), privacy: .public)): trying vp=off")
            try buildIO(voiceProcessing: false)
        }
    }

    private func buildIO(voiceProcessing vp: Bool) throws {
        guard let pipeline, let engine else { return }
        let input = engine.inputNode
        if vp {
            do { try input.setVoiceProcessingEnabled(true) } catch { throw StartError.voiceProcessing(error) }
        }
        let hw = input.outputFormat(forBus: 0)
        guard hw.sampleRate > 0, hw.channelCount > 0 else { throw StartError.noInputFormat }
        guard hw.commonFormat == .pcmFormatFloat32 else { throw StartError.converter }
        // Capture: 1 s of hardware frames between the sink node and the 5 ms pump.
        let ringFrames = Int(hw.sampleRate.rounded())
        guard let capture = CaptureConverter(rate: hw.sampleRate, maxFrames: AVAudioFrameCount(ringFrames)),
              let mono = AVAudioPCMBuffer(pcmFormat: capture.inputFormat, frameCapacity: AVAudioFrameCount(ringFrames))
        else { throw StartError.converter }
        let captureRing = SampleRing(capacity: ringFrames)
        let stride = hw.isInterleaved ? Int(hw.channelCount) : 1
        let sinkNode = AVAudioSinkNode { _, frameCount, audioBufferList -> OSStatus in
            // Real-time thread: copy channel 0 into the capture ring only (no allocation, no logging).
            let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: audioBufferList))
            guard let first = abl.first, let data = first.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            captureRing.write(from: data, count: Int(frameCount), stride: stride)
            return noErr
        }
        engine.attach(sinkNode)
        sink = sinkNode
        engine.connect(input, to: sinkNode, format: hw)
        self.captureRing = captureRing
        captureBuffer = mono
        captureConverter = capture
        if silence == nil { silence = CaptureSilenceCheck(rate: Int(hw.sampleRate)) } else { silence?.setRate(Int(hw.sampleRate)) }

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
        source = node
        engine.connect(node, to: engine.mainMixerNode, format: playFormat)
        pipeline.fillPlayout()
        engine.prepare()
        do { try engine.start() } catch { throw StartError.engine(error) }
        built = Self.format(of: engine)
        ioUp = true
        observeConfiguration(of: engine)
    }

    /// Stops and empties the current graph; the AVAudioEngine object stays (its nodes still answer format reads).
    private func teardownIO() {
        if let o = configObserver { NotificationCenter.default.removeObserver(o); configObserver = nil }
        ioUp = false
        built = nil
        captureRing = nil
        captureBuffer = nil
        captureConverter = nil
        guard let engine else { return }
        engine.stop()
        if let source { engine.detach(source) }
        if let sink { engine.detach(sink) }
        source = nil
        sink = nil
    }

    /// Every 5 ms on the engine queue: the sink node's samples, then the silence check, 16 kHz, the pipeline.
    private func pumpCapture() {
        guard state == .running, ioUp, let ring = captureRing, let mono = captureBuffer, let capture = captureConverter,
              let pipeline, let data = mono.floatChannelData?[0] else { return }
        let n = ring.readAvailable(into: data, max: Int(mono.frameCapacity))
        guard n > 0 else { return }
        mono.frameLength = AVAudioFrameCount(n)
        if let event = silence?.feed(data, count: n) {
            log.notice("MEDIA1 microphone \(event == .silent ? "only silence for 6 s" : "sound", privacy: .public)")
            if let cb = onMicEvent { DispatchQueue.main.async { cb(event) } }
        }
        let samples = capture.convert(mono)
        if !samples.isEmpty { pipeline.captured(samples) }
    }

    /// The formats the engine itself uses (its input node's output, its output node's hardware side). No input on the
    /// route (a hands-free device still connecting): input 0, which EngineDecision answers with a retry.
    private static func format(of engine: AVAudioEngine) -> EngineFormat {
        let o = engine.outputNode.outputFormat(forBus: 0)
        guard AVAudioSession.sharedInstance().isInputAvailable else {
            return EngineFormat(inputRate: 0, inputChannels: 0, outputRate: o.sampleRate, outputChannels: Int(o.channelCount))
        }
        let i = engine.inputNode.outputFormat(forBus: 0)
        return EngineFormat(inputRate: i.sampleRate, inputChannels: Int(i.channelCount), outputRate: o.sampleRate,
                            outputChannels: Int(o.channelCount))
    }

    // MARK: - recovery (on `queue`, only while `.running`)

    private func observeConfiguration(of engine: AVAudioEngine) {
        if let o = configObserver { NotificationCenter.default.removeObserver(o) }
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.queue.async { self.routeEvent(configurationChanged: true, why: "configuration change") }
        }
    }

    private func observeSession() {
        let session = AVAudioSession.sharedInstance()
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: session, queue: nil
        ) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) ?? 0
            guard let self else { return }
            self.queue.async {
                guard self.state == .running else { return }
                let route = CallAudioSession.routeSummary(AVAudioSession.sharedInstance())
                self.log.notice("MEDIA1 route change reason=\(reason, privacy: .public) \(route, privacy: .public)")
                self.routeEvent(configurationChanged: false, why: "route change")
            }
        }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: session, queue: nil
        ) { [weak self] note in
            let raw = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) ?? 0
            let began = AVAudioSession.InterruptionType(rawValue: raw) == .began
            guard let self else { return }
            self.queue.async { self.interruption(began: began) }
        }
    }

    private func unobserveSession() {
        if let o = routeObserver { NotificationCenter.default.removeObserver(o); routeObserver = nil }
        if let o = interruptionObserver { NotificationCenter.default.removeObserver(o); interruptionObserver = nil }
    }

    private func routeEvent(configurationChanged: Bool, why: String) {
        guard state == .running, !interrupted, !retryPending, let engine else { return }
        let now = Self.format(of: engine)
        let decision = EngineDecision.onRouteEvent(
            sessionActive: callKitActive, running: ioUp, configurationChanged: configurationChanged, built: built,
            now: now, engineRunning: ioUp && engine.isRunning, recentRebuilds: recovery.recentRebuilds(nowMs: clock()))
        apply(decision, why: why)
    }

    /// Began: iOS stopped the engine; wait for the end (CallKit holds or ends the call itself). Ended: what queued
    /// up for playout is stale, so the downlink starts afresh; then the same engine again, or a fresh one.
    private func interruption(began: Bool) {
        guard state == .running else { return }
        log.notice("MEDIA1 interruption \(began ? "began" : "ended", privacy: .public)")
        if began { interrupted = true; return }
        interrupted = false
        pipeline?.resetDownlink()
        let engineRunning = ioUp && (engine?.isRunning ?? false)
        apply(EngineDecision.onInterruption(began: false, sessionActive: callKitActive, running: ioUp,
                                            engineRunning: engineRunning), why: "interruption ended")
    }

    private func apply(_ decision: EngineRebuild, why: String) {
        guard state == .running else { return }
        switch decision {
        case .keep: return
        case .restart: restart(why)
        case .rebuild: rebuild(why)
        case .retryLater:
            if ioUp { teardownIO() } // no usable route: the next try rebuilds
            scheduleRetry(why)
        }
    }

    /// The same AVAudioEngine again (it stopped itself with unchanged formats); a failed start rebuilds. Each restart
    /// takes a step of the recovery budget (review round 1), so an engine that keeps stopping ends in `fail`.
    private func restart(_ why: String) {
        guard let engine else { return rebuild(why) }
        switch recovery.beginStep(nowMs: clock(), rebuild: false) {
        case .go: break
        case .gaveUp: return fail(why)
        case .none: return
        }
        do {
            try engine.start()
            restarts += 1
            recovery.engineRunning(nowMs: clock())
            log.notice("MEDIA1 engine started again after \(why, privacy: .public) n=\(self.restarts, privacy: .public)")
        } catch {
            log.error("MEDIA1 engine restart failed after \(why, privacy: .public): \(String(describing: error), privacy: .public); rebuilding")
            rebuild(why)
        }
    }

    /// A new AVAudioEngine around the same pipeline; the uplink restarts as a new MF1 stream (DISCONTINUITY) so the
    /// gateway's jitter buffer starts over. A failed rebuild retries later.
    private func rebuild(_ why: String) {
        switch recovery.beginStep(nowMs: clock(), rebuild: true) {
        case .go: break
        case .gaveUp: return fail(why)
        case .none: return
        }
        teardownIO()
        engine = AVAudioEngine()
        pipeline?.restartUplink()
        pipeline?.resetRenderSize() // the new engine's render requests set the low-water mark again
        do {
            try buildWithFallback()
            recovery.engineRunning(nowMs: clock())
            log.notice("MEDIA1 engine rebuilt after \(why, privacy: .public) n=\(self.recovery.totalRebuilds, privacy: .public) vp=\(self.voiceProcessing ? "on" : "off", privacy: .public)")
        } catch {
            teardownIO()
            log.error("MEDIA1 engine rebuild failed after \(why, privacy: .public): \(String(describing: error), privacy: .public)")
            scheduleRetry(why)
        }
    }

    private func scheduleRetry(_ why: String) {
        switch recovery.nextRetry(nowMs: clock()) {
        case .after(let ms):
            retryPending = true
            queue.asyncAfter(deadline: .now() + .milliseconds(Int(ms))) { [weak self] in
                guard let self else { return }
                self.retryPending = false
                self.routeEvent(configurationChanged: false, why: "retry")
            }
        case .gaveUp:
            fail(why)
        case .none:
            return
        }
    }

    /// The retries ran out: stop everything and tell `MediaCallAudio`, which stops this engine and tells the
    /// coordinator (`engineGaveUp()`, no automatic restart).
    private func fail(_ why: String) {
        state = .failed
        stopTimers()
        unobserveSession()
        teardownIO()
        engine = nil
        log.error("MEDIA1 engine gave up after \(why, privacy: .public) \(self.recoveryCounts, privacy: .public)")
        if let cb = onFailed { DispatchQueue.main.async { cb() } }
    }

    private var recoveryCounts: String {
        "restarts=\(restarts) rebuilds=\(recovery.totalRebuilds) retries=\(recovery.totalRetries) vp=\(voiceProcessing ? "on" : "off")"
    }

    // MARK: - timers

    private func startTimers(_ pipeline: CallMediaPipeline) {
        // Playout ticks follow the device: every 5 ms the ring is topped up to its low-water mark (CallMediaPipeline).
        let f = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "com.example.simcompanion.media.playout", qos: .userInteractive))
        f.schedule(deadline: .now(), repeating: .milliseconds(5), leeway: .milliseconds(1))
        f.setEventHandler { [pipeline] in pipeline.fillPlayout() }
        f.resume()
        feeder = f
        // Capture pump: frames leave at most about 5 ms after the sink node stored them.
        let c = DispatchSource.makeTimerSource(queue: queue)
        c.schedule(deadline: .now() + .milliseconds(5), repeating: .milliseconds(5), leeway: .milliseconds(1))
        c.setEventHandler { [weak self] in self?.pumpCapture() }
        c.resume()
        pump = c
        let s = DispatchSource.makeTimerSource(queue: queue)
        s.schedule(deadline: .now() + 5, repeating: 5)
        let suffix = statsSuffix
        s.setEventHandler { [weak self, pipeline] in
            self?.log.notice("MEDIA1 stats \(pipeline.logLine, privacy: .public) | \(suffix?() ?? "", privacy: .public)")
        }
        s.resume()
        statsTimer = s
        // Watchdog: an engine that stopped without a notification (seen after interruptions) is fed to the same
        // decision as a configuration change: the same engine again, or a new one for new formats.
        let w = DispatchSource.makeTimerSource(queue: queue)
        w.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(100))
        w.setEventHandler { [weak self] in
            guard let self, self.state == .running, self.ioUp, let engine = self.engine, !engine.isRunning else { return }
            self.routeEvent(configurationChanged: true, why: "watchdog")
        }
        w.resume()
        watchdog = w
    }

    private func stopTimers() {
        feeder?.cancel(); feeder = nil
        pump?.cancel(); pump = nil
        statsTimer?.cancel(); statsTimer = nil
        watchdog?.cancel(); watchdog = nil
    }
}
