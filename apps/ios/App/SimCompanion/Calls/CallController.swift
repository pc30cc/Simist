import AVFAudio
import CallKit
import Foundation
import SimCompanionPhone

/// Media hook (WS-A): CallKit activates the iPhone's audio session for a call here. This build has no call audio
/// engine (G2-MEDIA is open): the call's audio stays on the Android phone. The media workstream sets
/// `CallController.audio` and starts/stops its engine in these two calls; nothing else in this file changes for it.
@MainActor
protocol CallAudioHook: AnyObject {
    func callAudioDidActivate(_ session: AVAudioSession)
    func callAudioDidDeactivate(_ session: AVAudioSession)
}

/// CallKit for the gateway's calls (WS-I). `CallKitPlanner` (SimCompanionPhone, host-tested) decides; this class only
/// talks to CXProvider / CXCallController. Incoming calls are reported only while the app runs and only for calls the
/// authenticated link reports: no PushKit, no VoIP push, no made-up calls, no silent audio (spec §15, §20).
/// The provider's delegate queue is the main queue, so every callback runs on the main actor.
@MainActor
final class CallController: NSObject {
    private let provider: CXProvider
    private let calls = CXCallController()
    /// Set by the media workstream (WS-A). Nil in this build.
    weak var audio: CallAudioHook?

    /// Decides what a CallKit action does (the `PhoneCenter`).
    var onAction: ((CallUserAction, UUID) -> Bool)?
    /// Places the call for a `CXStartCallAction`: returns false when the dial command was refused locally.
    var startCall: ((UUID, String) -> Bool)?
    /// Diagnostic lines: kinds and states only, never a number or a digit.
    var onLog: ((String) -> Void)?

    override init() {
        let config = CXProviderConfiguration()
        config.supportsVideo = false
        config.maximumCallGroups = 2
        config.maximumCallsPerCallGroup = 1
        config.supportedHandleTypes = [.phoneNumber]
        // Numbers of the Android phone's calls are not copied into the iPhone's Recents (PROPOSED; WS-I.md Q3).
        config.includesCallsInRecents = false
        provider = CXProvider(configuration: config)
        super.init()
        provider.setDelegate(self, queue: nil)
    }

    // MARK: Steps from the planner

    func apply(_ steps: [CallKitStep], send: (CallCommandRequest) -> Void) {
        for step in steps {
            switch step {
            case .reportIncoming(let uuid, let handle):
                let update = CXCallUpdate()
                if !handle.isEmpty { update.remoteHandle = CXHandle(type: .phoneNumber, value: handle) }
                update.hasVideo = false
                update.supportsDTMF = true
                update.supportsHolding = true
                update.supportsGrouping = false
                update.supportsUngrouping = false
                provider.reportNewIncomingCall(with: uuid, update: update) { [weak self] error in
                    let ok = error == nil
                    Task { @MainActor in self?.onLog?("CALLKIT incoming reported ok=\(ok)") }
                }
            case .reportOutgoingConnecting(let uuid):
                provider.reportOutgoingCall(with: uuid, startedConnectingAt: nil)
            case .reportOutgoingConnected(let uuid):
                provider.reportOutgoingCall(with: uuid, connectedAt: nil)
            case .reportEnded(let uuid, let reason):
                provider.reportCall(with: uuid, endedAt: nil, reason: Self.reason(reason))
                onLog?("CALLKIT ended reason=\(reason.rawValue)")
            case .requestHeld(let uuid, let held):
                request(CXSetHeldCallAction(call: uuid, onHold: held))
            case .send(let req):
                send(req)
            }
        }
    }

    // MARK: Requests from the app's own screens

    /// The user dialled in the app: CallKit's start action places the call (`startCall`).
    func startOutgoing(number: String) {
        let uuid = UUID()
        let action = CXStartCallAction(call: uuid, handle: CXHandle(type: .phoneNumber, value: number))
        action.isVideo = false
        request(action)
    }

    /// An action on a call CallKit shows, taken on the app's in-call screen: through CallKit, so both stay in step.
    func requestAction(_ action: CallUserAction, uuid: UUID) {
        switch action {
        case .answer: request(CXAnswerCallAction(call: uuid))
        case .end: request(CXEndCallAction(call: uuid))
        case .setHeld(let held): request(CXSetHeldCallAction(call: uuid, onHold: held))
        case .dtmf(let digits): request(CXPlayDTMFCallAction(call: uuid, digits: digits, type: .singleTone))
        }
    }

    private func request(_ action: CXCallAction) {
        calls.request(CXTransaction(action: action)) { [weak self] error in
            let ok = error == nil
            Task { @MainActor in self?.onLog?("CALLKIT transaction ok=\(ok)") }
        }
    }

    static func reason(_ r: CallEndReason) -> CXCallEndedReason {
        switch r {
        case .failed: return .failed
        case .remoteEnded: return .remoteEnded
        case .unanswered: return .unanswered
        case .answeredElsewhere: return .answeredElsewhere
        case .declinedElsewhere: return .declinedElsewhere
        }
    }
}

extension CallController: @preconcurrency CXProviderDelegate {
    func providerDidReset(_ provider: CXProvider) {
        onLog?("CALLKIT provider reset")
    }

    func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        if startCall?(action.callUUID, action.handle.value) == true { action.fulfill() } else { action.fail() }
    }

    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        if onAction?(.answer, action.callUUID) == true { action.fulfill() } else { action.fail() }
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        if onAction?(.end, action.callUUID) == true { action.fulfill() } else { action.fail() }
    }

    func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
        if onAction?(.setHeld(action.isOnHold), action.callUUID) == true { action.fulfill() } else { action.fail() }
    }

    func provider(_ provider: CXProvider, perform action: CXPlayDTMFCallAction) {
        if onAction?(.dtmf(action.digits), action.callUUID) == true { action.fulfill() } else { action.fail() }
    }

    /// Mute needs the call audio (media workstream); not offered by protocol 1.1. Refused, so the UI never claims it.
    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        action.fail()
    }

    func provider(_ provider: CXProvider, perform action: CXSetGroupCallAction) {
        action.fail()
    }

    func provider(_ provider: CXProvider, timedOutPerforming action: CXAction) {
        onLog?("CALLKIT action timed out")
    }

    // MARK: Audio session (media hook)

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        onLog?("CALLKIT audio session activated (no media engine in this build)")
        audio?.callAudioDidActivate(audioSession)
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        onLog?("CALLKIT audio session deactivated")
        audio?.callAudioDidDeactivate(audioSession)
    }
}
