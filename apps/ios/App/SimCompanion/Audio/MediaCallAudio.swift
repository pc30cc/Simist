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
@MainActor
final class MediaCallAudio {
    private var coordinator = MediaCallCoordinator()
    private let link = MediaChannelLink()
    private weak var channels: L2capCompanionChannels?
    private var engine: CallAudioEngine?
    private var sender: QueuedRecordSender?
    private var activeSession: AVAudioSession?
    var onLog: ((String) -> Void)?

    init() { link.owner = self }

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
        if !up { link.release() } // no call: no media channel (the gateway releases it too)
    }

    /// Before fulfilling CXStartCallAction / CXAnswerCallAction.
    func prepareSession() throws { try CallAudioSession.configureForCall() }

    func callAudioDidActivate(_ session: AVAudioSession) {
        activeSession = session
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
        }
    }

    private func startEngine() {
        guard let channel = link.channel, let session = activeSession else { return log("MEDIA engine not started: no channel or session") }
        let clock: @Sendable () -> Int64 = { Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000) }
        let s = QueuedRecordSender(channel: channel, clock: clock)
        guard let pipeline = CallMediaPipeline(clock: clock, sendRecord: { record in s.send(record) }) else {
            return log("MEDIA engine not started: Opus unavailable")
        }
        let e = CallAudioEngine()
        e.statsSuffix = { [s] in s.queue.logLine }
        do {
            try e.start(audioSession: session, pipeline: pipeline)
        } catch {
            s.close()
            return log("MEDIA engine not started: \(type(of: error))")
        }
        engine = e
        sender = s
        link.pipeline = pipeline
        log("MEDIA engine started")
    }

    private func stopEngine() {
        link.pipeline = nil
        sender?.close()
        engine?.stop()
        if engine != nil { log("MEDIA engine stopped \(sender?.queue.logLine ?? "")") }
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
