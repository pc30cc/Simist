import AVFoundation
import Foundation
import SimCompanionMedia
import SimCompanionProtocol

/// The iPhone side of a call's audio over the L2CAP MEDIA channel (WS-G glue; ADR-0008, FRAMING.md 7).
///
/// `PhoneCenter` owns it strongly and sets it as `CallController.audio` (CallKit's audio hook); `LinkSessionModel`
/// installs it on each new channel manager (`install(on:)`). `MediaCallCoordinator` (SimCompanionMedia, host-tested)
/// decides: the engine starts only while a CallKit call is up, the MEDIA channel is bound and CallKit has activated the
/// audio session, in any order, and stops when any of them goes away. A MEDIA offer is accepted only while a CallKit
/// call is up, and only then is the channel kept while the app is in the background (ADR-0008 decision 7, amendment
/// 2026-12-04: the documented `audio` background mode for an active call only; no keepalive, no silent audio).
/// Main actor only. Logs carry states and counts only, never audio, numbers or keys.
///
/// Audio r2 U3: a start that fails is retried by the coordinator's rule (at most 3 times, 500 ms apart, while the three
/// conditions hold); an engine whose own recovery gave up is stopped and reported (`engineGaveUp`). After a media-services
/// reset, while a call is up and CallKit's activation stands, the category is set again and a new `CallAudioEngine` is
/// built around the same pipeline; if it cannot start, the session is activated once for this reset and the start
/// tried once more.
///
/// Audio r2 U4: local mute (CallKit's CXSetMutedCallAction) is honoured only while the engine carries the call: the
/// uplink is then encoded from zeros (MF1 unchanged), kept across engine restarts and cleared at the call's end. At
/// activation the microphone permission is logged; `micWarning` (for the UI later) follows it and the engine's silence
/// check. Each engine run ends with a counts-only summary line.
@MainActor
final class MediaCallAudio {
    enum MicWarning: String, Sendable { case permissionDenied, captureSilent }

    private var coordinator = MediaCallCoordinator()
    private let link = MediaChannelLink()
    private weak var channels: L2capCompanionChannels?
    private var engine: CallAudioEngine?
    private var sender: QueuedRecordSender?
    private var activeSession: AVAudioSession?
    private var uplinkMuted = false
    /// The microphone looks unusable for this call (for the UI later; nil when fine or unknown).
    private(set) var micWarning: MicWarning?
    var onLog: ((String) -> Void)?

    init() {
        link.owner = self
        NotificationCenter.default.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.mediaServicesWereReset() }
        }
    }

    /// A new channel manager (a new authenticated session): MEDIA acceptor and background flag as of now.
    func install(on ch: L2capCompanionChannels) {
        channels = ch
        link.acceptsOffers = coordinator.acceptsMediaOffer
        link.install(on: ch, keepInBackground: coordinator.keepMediaInBackground)
    }

    /// Whether a CallKit call is up (`CallKitPlanner.hasCalls`), after every plan applied.
    func setCallUp(_ up: Bool) {
        guard up != coordinator.callUp else { return }
        let a = coordinator.setCallUp(up)
        link.acceptsOffers = coordinator.acceptsMediaOffer
        channels?.keepInBackground(.media, coordinator.keepMediaInBackground)
        log("MEDIA call up=\(up)")
        apply(a)
        if !up {
            link.release() // no call: no media channel (the gateway releases it too)
            uplinkMuted = false
            micWarning = nil
        }
    }

    /// CXSetMutedCallAction: true when the engine carries the call and its uplink now follows `muted`; false (the
    /// action fails, as before) otherwise.
    func setUplinkMuted(_ muted: Bool) -> Bool {
        guard coordinator.callUp, engine != nil, let pipeline = link.pipeline else { return false }
        uplinkMuted = muted
        pipeline.setUplinkMuted(muted)
        log("MEDIA uplink muted=\(muted)")
        return true
    }

    /// Before fulfilling CXStartCallAction / CXAnswerCallAction.
    func prepareSession() throws {
        if let note = try CallAudioSession.configureForCall() { log("MEDIA audio session: \(note)") }
    }

    func callAudioDidActivate(_ session: AVAudioSession) {
        activeSession = session
        let permission: String
        switch AVAudioApplication.shared.recordPermission {
        case .granted: permission = "granted"; if micWarning == .permissionDenied { micWarning = nil }
        case .denied: permission = "denied"; micWarning = .permissionDenied
        case .undetermined: permission = "undetermined"
        @unknown default: permission = "unknown"
        }
        log("MEDIA microphone permission=\(permission)")
        apply(coordinator.audioSessionActivated())
    }

    func callAudioDidDeactivate(_ session: AVAudioSession) {
        apply(coordinator.audioSessionDeactivated())
        activeSession = nil
    }

    fileprivate func mediaChannelBound() {
        log("MEDIA channel bound")
        apply(coordinator.channelDidBind())
    }

    fileprivate func mediaChannelClosed() {
        log("MEDIA channel closed")
        apply(coordinator.channelDidClose())
    }

    private func apply(_ action: MediaCallCoordinator.Action) {
        switch action {
        case .none: return
        case .startEngine: startEngine()
        case .stopEngine: stopEngine()
        case .retryStartLater:
            let ms = MediaCallCoordinator.startRetryDelayMs
            log("MEDIA engine start retry in \(ms) ms failures=\(coordinator.startFailures)")
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(ms))
                guard let self else { return }
                self.apply(self.coordinator.retryStart())
            }
        }
    }

    private static let clock: @Sendable () -> Int64 = { Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000) }

    private func startEngine() {
        guard let channel = link.channel, let session = activeSession else { return startFailed("no channel or session") }
        let s = QueuedRecordSender(channel: channel, clock: Self.clock)
        guard let pipeline = CallMediaPipeline(clock: Self.clock, sendRecord: { record in s.send(record) }) else {
            s.close()
            return startFailed("Opus unavailable")
        }
        guard let e = makeEngine(pipeline: pipeline, sender: s, session: session) else {
            s.close()
            return startFailed("engine")
        }
        pipeline.setUplinkMuted(uplinkMuted)
        engine = e
        sender = s
        link.pipeline = pipeline
        coordinator.engineStarted()
        log("MEDIA engine started muted=\(uplinkMuted)")
    }

    /// A new `CallAudioEngine` for the pipeline, started; nil (logged) if it did not start.
    private func makeEngine(pipeline: CallMediaPipeline, sender s: QueuedRecordSender, session: AVAudioSession) -> CallAudioEngine? {
        let e = CallAudioEngine()
        e.statsSuffix = { [s] in s.queue.logLine }
        e.onFailed = { [weak self, weak e] in
            MainActor.assumeIsolated {
                guard let self, let e else { return }
                self.engineGaveUp(e)
            }
        }
        e.onMicEvent = { [weak self, weak e] event in
            MainActor.assumeIsolated {
                guard let self, let e, e === self.engine else { return }
                self.microphoneEvent(event)
            }
        }
        do {
            try e.start(audioSession: session, pipeline: pipeline)
            return e
        } catch {
            log("MEDIA engine did not start: \(type(of: error))")
            return nil
        }
    }

    private func microphoneEvent(_ event: CaptureSilenceCheck.Event) {
        switch event {
        case .silent:
            if micWarning == nil { micWarning = .captureSilent }
            log("MEDIA microphone captured only silence for \(CaptureSilenceCheck.silentAfterSeconds) s")
        case .sound:
            if micWarning == .captureSilent { micWarning = nil }
            log("MEDIA microphone sound")
        }
    }

    private func startFailed(_ why: String) {
        log("MEDIA engine not started: \(why)")
        apply(coordinator.engineStartFailed())
    }

    /// The running engine's own recovery gave up: stop it; only a change of a condition starts it again.
    private func engineGaveUp(_ e: CallAudioEngine) {
        guard e === engine else { return }
        log("MEDIA engine gave up")
        apply(coordinator.engineGaveUp())
    }

    /// mediaserverd restarted: every engine, node and converter is invalid. Only while a call is up and CallKit's
    /// activation stands: the category again (no activation), then a new engine around the same pipeline; if it cannot
    /// start, one `setActive(true)` for this reset (the reset may have deactivated the session; the call is still
    /// CallKit's) and one more try. Otherwise nothing: CallController sets CallKit up again itself.
    private func mediaServicesWereReset() {
        guard coordinator.callUp, coordinator.audioActive,
              EngineDecision.onMediaServicesReset(sessionActive: coordinator.audioActive) == .rebuild else { return }
        log("MEDIA media services were reset")
        do {
            if let note = try CallAudioSession.configureForCall() { log("MEDIA audio session: \(note)") }
        } catch {
            log("MEDIA audio session not configured after the reset: \(type(of: error))")
        }
        guard let old = engine, let s = sender, let pipeline = link.pipeline else { return }
        old.stop()
        engine = nil
        pipeline.restartUplink()
        pipeline.resetDownlink()
        let session = activeSession ?? AVAudioSession.sharedInstance()
        if let e = makeEngine(pipeline: pipeline, sender: s, session: session) {
            engine = e
            return log("MEDIA engine rebuilt after the reset")
        }
        guard coordinator.callUp, coordinator.audioActive else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            log("MEDIA audio session not activated after the reset: code=\((error as NSError).code)")
        }
        if let e = makeEngine(pipeline: pipeline, sender: s, session: session) {
            engine = e
            return log("MEDIA engine rebuilt after the reset and an activation")
        }
        log("MEDIA engine not rebuilt after the reset")
        // Nothing runs: stop the rest (pipeline, sender) the same way as a recovery that gave up.
        engine = old
        apply(coordinator.engineGaveUp())
    }

    private func stopEngine() {
        link.pipeline = nil
        sender?.close()
        let summary = engine?.stop()
        if engine != nil { log("MEDIA engine stopped \(sender?.queue.logLine ?? "")") }
        if let summary { log("MEDIA engine summary \(summary)") }
        engine = nil
        sender = nil
    }

    private func log(_ line: String) { onLog?(line) }
}

/// CallKit's audio hook (WS-I's `CallAudioHook`) is the media audio.
extension MediaCallAudio: CallAudioHook {
    func prepareCallAudio() {
        do { try prepareSession() } catch { log("MEDIA audio session not configured: \(type(of: error))") }
    }
}

/// The MEDIA channel side: acceptor and `ChannelHandler` for `L2capCompanionChannels`, on the main queue like the
/// manager (non-isolated, as `L2capProbeEcho`). Records go straight to the running pipeline (any thread); bind and
/// close go to `MediaCallAudio` on the main actor.
final class MediaChannelLink: ChannelHandler {
    weak var owner: MediaCallAudio?
    /// Mirrors `MediaCallCoordinator.acceptsMediaOffer` (set by the owner).
    var acceptsOffers = false
    private(set) var channel: L2capChannel?
    /// The running engine's pipeline (nil while the engine is off: records are then dropped).
    var pipeline: CallMediaPipeline?

    func install(on channels: L2capCompanionChannels, keepInBackground: Bool) {
        channels.keepInBackground(.media, keepInBackground)
        channels.setAcceptor(.media) { [weak self] _ in
            guard let self, self.acceptsOffers else { return nil }
            return self
        }
    }

    /// Ends the channel (`l2cap_release{NOT_NEEDED}`); `channelClosed` follows.
    func release() { channel?.release() }

    func channelBound(_ channel: L2capChannel) {
        self.channel = channel
        let o = owner
        MainActor.assumeIsolated { o?.mediaChannelBound() }
    }

    func channelRecord(_ channel: L2capChannel, _ record: [UInt8]) {
        guard channel === self.channel else { return }
        pipeline?.receive(record: record)
    }

    func channelClosed(_ channel: L2capChannel, _ end: ChannelEnd) {
        guard channel === self.channel else { return }
        self.channel = nil
        let o = owner
        MainActor.assumeIsolated { o?.mediaChannelClosed() }
    }
}

/// The pipeline's uplink records (capture side) through `MediaSendQueue` (FRAMING.md 7.7) to `L2capChannel.send` on
/// the main queue, the channel's context: an offered record schedules a drain there (at most one waits, however long
/// the main queue stalls), which drops records older than 60 ms and waits while the channel's send backlog is 4 frames
/// or more, so a Bluetooth hold-up drops stale frames before sealing instead of filling the transport (whose overflow
/// would close the channel). Nothing is sent after `close()`.
final class QueuedRecordSender: @unchecked Sendable {
    let queue = MediaSendQueue()
    private let channel: L2capChannel // used on the main queue only
    private let clock: @Sendable () -> Int64
    private let lock = AudioLock()
    private var drainPosted = false

    init(channel: L2capChannel, clock: @escaping @Sendable () -> Int64) {
        self.channel = channel
        self.clock = clock
    }

    func send(_ record: [UInt8]) {
        guard queue.offer(record, nowMs: clock()) else { return }
        let post: Bool = lock.with {
            if drainPosted { return false }
            drainPosted = true
            return true
        }
        guard post else { return }
        DispatchQueue.main.async { [self] in
            lock.with { drainPosted = false }
            queue.drain(nowMs: clock(), backlog: { channel.sendBacklog }, send: { channel.send($0) })
        }
    }

    func close() { queue.close() }
}
