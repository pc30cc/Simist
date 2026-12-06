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
///
/// Recovery (audio r2 U3), on the engine queue and only while the state is `.running` (which `MediaCallAudio` keeps
/// only while `MediaCallCoordinator`'s three conditions hold): a configuration change of the current AVAudioEngine, a
/// route change, the end of an interruption and a 1 s watchdog each go through `EngineDecision` (whose `sessionActive`
/// is CallKit's activation as the coordinator holds it: set by `start`, cleared by `stop`) and `EngineRecovery`: keep,
/// restart the same engine, rebuild a new AVAudioEngine around the same pipeline (the uplink restarts as a new MF1
/// stream, DISCONTINUITY, on a rebuild only), or retry 100 ms later. When the retries run out the state becomes
/// `.failed` and `onFailed` tells `MediaCallAudio` (main queue), which stops the engine and tells the coordinator.
/// Voice processing that cannot be enabled, or an engine that cannot start with it, is retried once in a new
/// AVAudioEngine with voice processing off (`vp=off`) for the rest of this call; each call tries it again.
final class CallAudioEngine: @unchecked Sendable {
    enum State: String { case idle, running, failed, stopped }
    enum StartError: Error { case alreadyUsed, noInputFormat, converter, voiceProcessing(Error), engine(Error) }

    private let queue = DispatchQueue(label: "com.example.simcompanion.media.engine")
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
    private var pipeline: CallMediaPipeline?
    private var feeder: DispatchSourceTimer?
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
            recovery.engineRunning()
            observeSession()
            startTimers(pipeline)
            log.notice("MEDIA1 engine started vp=\(self.voiceProcessing ? "on" : "off", privacy: .public) \(CallAudioSession.routeSummary(audioSession), privacy: .public)")
        }
    }

    /// Stops audio I/O. Call from `provider(_:didDeactivate:)` and when the call ends. Idempotent.
    func stop() {
        queue.sync {
            guard state == .running || state == .failed else { state = .stopped; return }
            state = .stopped
            callKitActive = false
            stopTimers()
            unobserveSession()
            teardownIO()
            engine = nil
            if let p = pipeline {
                log.notice("MEDIA1 engine stopped \(self.recoveryCounts, privacy: .public) \(p.logLine, privacy: .public) | \(self.statsSuffix?() ?? "", privacy: .public)")
            }
            pipeline = nil
        }
    }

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
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        if let source { engine.detach(source) }
        source = nil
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

    /// The same AVAudioEngine again (it stopped itself with unchanged formats); a failed start rebuilds.
    private func restart(_ why: String) {
        guard let engine else { return rebuild(why) }
        do {
            try engine.start()
            restarts += 1
            recovery.engineRunning()
            log.notice("MEDIA1 engine started again after \(why, privacy: .public) n=\(self.restarts, privacy: .public)")
        } catch {
            log.error("MEDIA1 engine restart failed after \(why, privacy: .public): \(String(describing: error), privacy: .public); rebuilding")
            rebuild(why)
        }
    }

    /// A new AVAudioEngine around the same pipeline; the uplink restarts as a new MF1 stream (DISCONTINUITY) so the
    /// gateway's jitter buffer starts over. A failed rebuild retries later.
    private func rebuild(_ why: String) {
        recovery.noteRebuild(nowMs: clock())
        teardownIO()
        engine = AVAudioEngine()
        pipeline?.restartUplink()
        do {
            try buildWithFallback()
            recovery.engineRunning()
            log.notice("MEDIA1 engine rebuilt after \(why, privacy: .public) n=\(self.recovery.totalRebuilds, privacy: .public) vp=\(self.voiceProcessing ? "on" : "off", privacy: .public)")
        } catch {
            teardownIO()
            log.error("MEDIA1 engine rebuild failed after \(why, privacy: .public): \(String(describing: error), privacy: .public)")
            scheduleRetry(why)
        }
    }

    private func scheduleRetry(_ why: String) {
        switch recovery.nextRetry() {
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
        statsTimer?.cancel(); statsTimer = nil
        watchdog?.cancel(); watchdog = nil
    }
}
