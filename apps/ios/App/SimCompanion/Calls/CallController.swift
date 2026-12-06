import AVFAudio
import CallKit
import Foundation
import SimCompanionPhone
import UIKit

/// Media hook (WS-A, wired by WS-G): CallKit activates the iPhone's audio session for a call here. `PhoneCenter` sets
/// `CallController.audio` to its `MediaCallAudio`, whose engine runs only while the call's MEDIA channel is bound
/// (G2-MEDIA is open: without a MEDIA channel, as on every non-lab gateway, the call's audio stays on the Android phone).
@MainActor
protocol CallAudioHook: AnyObject {
    /// Before a start or answer action is fulfilled: the audio session's category and mode for a call.
    func prepareCallAudio()
    func callAudioDidActivate(_ session: AVAudioSession)
    func callAudioDidDeactivate(_ session: AVAudioSession)
    /// CXSetMutedCallAction: true only when the media engine carries the call and its uplink follows `muted`.
    func setUplinkMuted(_ muted: Bool) -> Bool
}

extension CallAudioHook {
    func prepareCallAudio() {}
    func setUplinkMuted(_ muted: Bool) -> Bool { false }
}

/// CallKit for the gateway's calls (WS-I). Design adapted from Tether 1.3.3's CallController (MIT, d1f97d3 = 2tell-old
/// b5998b5): its provider configuration (two call groups for hold / swap, DTMF, the "Show calls in the Phone app" switch,
/// here off by default), mirrored actions for what happens on the Android phone, its end reasons, and setting CallKit up
/// again when iOS restarted its call daemon. `CallKitPlanner` (SimCompanionPhone, host-tested) decides; this class talks to
/// CXProvider / CXCallController only. Incoming calls are reported only while the app runs and only for calls the
/// authenticated link reports: no PushKit, no VoIP push, no made-up calls, no silent audio (spec §15, §20).
/// The provider's delegate queue is the main queue, so every callback runs on the main actor.
@MainActor
final class CallController: NSObject {
    private(set) var provider: CXProvider
    private var calls = CXCallController()
    /// The call audio (`MediaCallAudio`, owned by `PhoneCenter`; WS-G).
    weak var audio: CallAudioHook?

    /// Decides what a CallKit action does (the `PhoneCenter`).
    var onAction: ((CallUserAction, UUID) -> Bool)?
    /// CallKit's start action for [uuid] with the number: returns false when it must fail.
    var startCall: ((UUID, String) -> Bool)?
    /// CallKit forgot every call (reset, or set up again): the planner reports them again.
    var onReset: (() -> Void)?
    /// A mirrored action CallKit refused.
    var onMirrorFailed: ((UUID) -> Void)?
    /// Whether any call is up (CallKit is set up again only without one).
    var hasCalls: () -> Bool = { false }
    /// Diagnostic lines: kinds and states only, never a number, a name or a digit.
    var onLog: ((String) -> Void)?
    private var rebuildPending = false

    static let phoneRecentsKey = "callsInPhoneRecents"
    /// Off unless the person turns the switch on (PRIVACY_DATA_MAP RC1, WS-I §2.7): with it on, iOS writes the Android
    /// phone's numbers, contact names and SIM labels into the Phone app's call history, which is in device backups, may
    /// sync through iCloud and outlives Unpair and the app. Only the switch stores a value (an earlier "on" or "off" is
    /// kept); with none stored it is off. Tether turns it on by default since 2026-12-01; not taken.
    static var callsInPhoneRecents: Bool {
        get { UserDefaults.standard.object(forKey: phoneRecentsKey) as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: phoneRecentsKey) }
    }

    override init() {
        provider = CXProvider(configuration: Self.configuration())
        super.init()
        provider.setDelegate(self, queue: nil)
        // An audio-system reset may take CallKit's daemon with it; coming to the front, check that it still knows us.
        NotificationCenter.default.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild("media services were reset") }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkCallKit() }
        }
    }

    private static func configuration() -> CXProviderConfiguration {
        let config = CXProviderConfiguration()
        config.supportsVideo = false
        config.maximumCallGroups = 2
        config.maximumCallsPerCallGroup = 1
        config.supportedHandleTypes = [.phoneNumber]
        config.includesCallsInRecents = callsInPhoneRecents
        return config
    }

    /// The "Show calls in the Phone app" switch: CallKit reads the configuration again when it is replaced.
    func applyRecentsSetting() {
        let config = provider.configuration
        config.includesCallsInRecents = Self.callsInPhoneRecents
        provider.configuration = config
    }

    // MARK: CallKit set up again (iOS restarted its call daemon under the running app)

    nonisolated static func lostProvider(_ error: Error) -> Bool {
        let e = error as NSError
        return e.domain == CXErrorDomainRequestTransaction
            && e.code == CXErrorCodeRequestTransactionError.Code.unknownCallProvider.rawValue
    }

    func rebuild(_ why: String) {
        guard !hasCalls() else {
            rebuildPending = true
            onLog?("CALLKIT \(why); set up again after the call")
            return
        }
        rebuildPending = false
        provider.setDelegate(nil, queue: nil)
        provider.invalidate()
        provider = CXProvider(configuration: Self.configuration())
        provider.setDelegate(self, queue: nil)
        calls = CXCallController()
        onReset?()
        onLog?("CALLKIT \(why); provider set up again")
    }

    /// With no call up: an empty request tells whether CallKit still knows our provider.
    func checkCallKit() {
        if rebuildPending && !hasCalls() { rebuild("pending") }
        guard !hasCalls() else { return }
        calls.request(CXTransaction(actions: [])) { [weak self] error in
            guard let error, Self.lostProvider(error) else { return }
            Task { @MainActor in self?.rebuild("CallKit no longer knew this app's provider") }
        }
    }

    // MARK: Steps from the planner

    /// [callerName]: what CallKit shows for a number (a contact's name or the formatted number, with the SIM's name
    /// when the Android phone has two).
    func apply(_ steps: [CallKitStep], callerName: (String) -> String, send: (CallCommandRequest) -> Void,
               ownDial: (UUID) -> Bool) {
        for step in steps {
            switch step {
            case .reportIncoming(let uuid, let handle):
                let update = Self.update(handle, callerName(handle))
                provider.reportNewIncomingCall(with: uuid, update: update) { [weak self] error in
                    let ok = error == nil
                    Task { @MainActor in self?.onLog?("CALLKIT incoming reported ok=\(ok)") }
                }
            case .mirrorStart(let uuid, let handle):
                let action = CXStartCallAction(call: uuid, handle: CXHandle(type: .phoneNumber, value: handle))
                request(action, mirrored: true)
                provider.reportCall(with: uuid, updated: Self.update(handle, callerName(handle)))
            case .mirrorAnswer(let uuid):
                request(CXAnswerCallAction(call: uuid), mirrored: true)
            case .requestHeld(let uuid, let held):
                request(CXSetHeldCallAction(call: uuid, onHold: held), mirrored: true)
            case .reportOutgoingConnecting(let uuid):
                provider.reportOutgoingCall(with: uuid, startedConnectingAt: Date())
            case .reportOutgoingConnected(let uuid):
                provider.reportOutgoingCall(with: uuid, connectedAt: Date())
                // A call dialled here was answered: one tap of the system's success haptic (Tether's answer cue).
                if ownDial(uuid) { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            case .reportEnded(let uuid, let reason):
                provider.reportCall(with: uuid, endedAt: Date(), reason: Self.reason(reason))
                onLog?("CALLKIT ended reason=\(reason.rawValue)")
                if rebuildPending && !hasCalls() { rebuild("after the call") }
            case .send(let req):
                send(req)
            }
        }
    }

    private static func update(_ handle: String, _ name: String) -> CXCallUpdate {
        let update = CXCallUpdate()
        if !handle.isEmpty { update.remoteHandle = CXHandle(type: .phoneNumber, value: handle) }
        update.localizedCallerName = name
        update.hasVideo = false
        update.supportsDTMF = true
        update.supportsHolding = true
        update.supportsGrouping = false
        update.supportsUngrouping = false
        return update
    }

    // MARK: Requests from the app's own screens

    /// The user dialled in the app: CallKit's start action places the call (`startCall`).
    func startOutgoing(number: String, name: String?) {
        let action = CXStartCallAction(call: UUID(), handle: CXHandle(type: .phoneNumber, value: number))
        action.isVideo = false
        action.contactIdentifier = name
        request(action, mirrored: false)
    }

    /// An action on a call CallKit shows, taken on the app's call screen: through CallKit, so both stay in step.
    func requestAction(_ action: CallUserAction, uuid: UUID) {
        switch action {
        case .answer: request(CXAnswerCallAction(call: uuid), mirrored: false)
        case .end: request(CXEndCallAction(call: uuid), mirrored: false)
        case .setHeld(let held): request(CXSetHeldCallAction(call: uuid, onHold: held), mirrored: false)
        case .dtmf(let digits): request(CXPlayDTMFCallAction(call: uuid, digits: digits, type: .singleTone), mirrored: false)
        }
    }

    private func request(_ action: CXCallAction, mirrored: Bool, retried: Bool = false) {
        let uuid = action.callUUID
        calls.request(CXTransaction(action: action)) { [weak self] error in
            guard let error else { return }
            let lost = Self.lostProvider(error)
            Task { @MainActor in
                guard let self else { return }
                self.onLog?("CALLKIT transaction refused lost_provider=\(lost)")
                if mirrored { self.onMirrorFailed?(uuid) }
                if lost && !retried { self.rebuild("CallKit no longer knew this app's provider") }
            }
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
        guard provider === self.provider else { return }
        onLog?("CALLKIT provider reset")
        onReset?()
    }

    func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        if startCall?(action.callUUID, action.handle.value) == true {
            audio?.prepareCallAudio()
            action.fulfill()
        } else {
            action.fail()
        }
    }

    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        if onAction?(.answer, action.callUUID) == true {
            audio?.prepareCallAudio()
            action.fulfill()
        } else {
            action.fail()
        }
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

    /// Mute is local: honoured only while the media engine carries the call (its uplink is then silence; protocol 1.1
    /// has no mute). Otherwise refused, so the UI never claims it.
    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        if audio?.setUplinkMuted(action.isMuted) == true { action.fulfill() } else { action.fail() }
    }

    func provider(_ provider: CXProvider, perform action: CXSetGroupCallAction) {
        action.fail()
    }

    func provider(_ provider: CXProvider, timedOutPerforming action: CXAction) {
        onLog?("CALLKIT action timed out")
    }

    // MARK: Audio session (media hook)

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        guard provider === self.provider else { return }
        onLog?("CALLKIT audio session activated")
        audio?.callAudioDidActivate(audioSession)
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        guard provider === self.provider else { return }
        onLog?("CALLKIT audio session deactivated")
        audio?.callAudioDidDeactivate(audioSession)
    }
}
