import AVFoundation
import SimCompanionMedia

/// The engine behind the CallKit controller's audio hook (WS-I's `CallAudioHook`: `callAudioDidActivate(_:)` /
/// `callAudioDidDeactivate(_:)`, called from `provider(_:didActivate:)` / `didDeactivate`). The method signatures match
/// that protocol, so the coordinator adds `extension MediaCallAudio: CallAudioHook {}` at merge and sets
/// `CallController.audio`. The pipeline comes from `makePipeline`, which the coordinator binds to the call's MEDIA
/// channel (WS-W); nil means no media channel, and then the engine stays off (the call's audio stays on the gateway).
@MainActor
final class MediaCallAudio {
    private var engine: CallAudioEngine?
    private let makePipeline: () -> CallMediaPipeline?

    init(makePipeline: @escaping () -> CallMediaPipeline?) { self.makePipeline = makePipeline }

    /// Before fulfilling CXStartCallAction / CXAnswerCallAction.
    func prepareSession() throws { try CallAudioSession.configureForCall() }

    func callAudioDidActivate(_ session: AVAudioSession) {
        engine?.stop()
        guard let pipeline = makePipeline() else { engine = nil; return }
        let e = CallAudioEngine()
        do { try e.start(audioSession: session, pipeline: pipeline); engine = e } catch { engine = nil }
    }

    func callAudioDidDeactivate(_ session: AVAudioSession) {
        engine?.stop()
        engine = nil
    }
}
