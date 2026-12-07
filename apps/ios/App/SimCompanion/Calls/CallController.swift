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

/// CallKit for the gateway's calls (WS-I; D22, ADR-0010 Recommendation A). Design adapted from Tether 1.3.3's
/// CallController (MIT, d1f97d3 = 2tell-old b5998b5): its provider configuration (two call groups for hold / swap, DTMF,
/// the "Show calls in the Phone app" switch, here off by default), its end reasons, and setting CallKit up again when iOS
/// restarted its call daemon. Not taken: mirroring calls started or answered on the Android phone. `CallKitPlanner`
/// (SimCompanionPhone, host-tested) decides; this class talks to CXProvider / CXCallController only. It is used only while
/// switch 1 is on: an incoming call is reported for the ring and its CallKit call ends at the answer by a report
/// (`answeredElsewhere`); a call keeps CallKit after the answer only with a media route (Amendment 1). Incoming calls are
/// reported only while the app runs and only for calls the authenticated link reports: no PushKit, no VoIP push, no
/// made-up calls, no silent audio (spec §15, §20). The provider's delegate queue is the main queue, so every callback
/// runs on the main actor. Log lines carry kinds, states and the `NSError` domain and code of a refusal: never a number,
/// a name or a digit.
@MainActor
final class CallController: NSObject {
    private(set) var provider: CXProvider
    private var calls = CXCallController()
    /// The call audio (`MediaCallAudio`, owned by `PhoneCenter`; WS-G).
    weak var audio: CallAudioHook?

    /// Decides what a CallKit action does (the `PhoneCenter`).
    var onAction: ((CallUserAction, UUID) -> Bool)?
    /// CallKit's answer action for [uuid] was fulfilled (after the action, on the next main-actor turn).
    var onAnswered: ((UUID) -> Void)?
    /// CallKit refused to report the incoming call [uuid].
    var onReportRefused: ((UUID, CallKitRefusal) -> Void)?
    /// CallKit refused the transaction of a tap on the app's call screen (NF-1): the tap goes to the gateway directly.
    var onActionRefused: ((CallUserAction, UUID) -> Void)?
    /// CallKit refused a transaction with `missingVoIPBackgroundMode` (NF-1): no CallKit for the calls that follow.
    var onCallKitUnavailable: (() -> Void)?
    /// CallKit's start action for [uuid] with the number: returns false when it must fail.
    var startCall: ((UUID, String) -> Bool)?
    /// CallKit refused the start transaction of a dial from the app: [uuid] and the number, to dial without CallKit.
    var onStartRefused: ((UUID, String) -> Void)?
    /// A call's audio can run on this iPhone (ADR-0010 Amendment 1): only then is the call audio prepared at the answer.
    var mediaRoute: () -> Bool = { false }
    /// CallKit forgot every call (reset, or set up again): the planner reports them again.
    var onReset: (() -> Void)?
    /// A mirrored action CallKit refused.
    var onMirrorFailed: ((UUID) -> Void)?
    /// Whether any call is up (CallKit is set up again only without one).
    var hasCalls: () -> Bool = { false }
    /// Diagnostic lines: kinds and states only, never a number, a name or a digit.
    var onLog: ((String) -> Void)?
    private var rebuildPending = false

    /// D22 switch 2, "Show calls in the Phone app" (`IntegrationSettings.phoneRecents`; PRIVACY_DATA_MAP C3, C16), off
    /// unless the person turns it on, and only while switch 1 is on. With it on, iOS writes the numbers, contact names and
    /// SIM labels of the calls that rang here into the Phone app's call history, which may sync to the person's other
    /// Apple devices through iCloud, may show in Spotlight and outlives Unpair and the app; whether it is in device
    /// backups is UNKNOWN. Calls started or answered on the Android phone are never put there (no mirroring). Tether turns
    /// it on by default since 2026-12-01; not taken.
    private var recents: Bool

    init(recents: Bool) {
        self.recents = recents
        provider = CXProvider(configuration: Self.configuration(recents: recents))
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

    private static func configuration(recents: Bool) -> CXProviderConfiguration {
        let config = CXProviderConfiguration()
        config.supportsVideo = false
        config.maximumCallGroups = 2
        config.maximumCallsPerCallGroup = 1
        config.supportedHandleTypes = [.phoneNumber]
        config.includesCallsInRecents = recents
        config.iconTemplateImageData = iconTemplate // NF-1 (d): the app's mark on the system call screen
        return config
    }

    /// The system call screen's icon for this app (NF-1 (d), `iconTemplateImageData`): a SIM card outline drawn here,
    /// 40 by 40 points; CallKit uses only its alpha. A placeholder until the brand (owner decision D01).
    private static let iconTemplate: Data? = {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { _ in
            let card = UIBezierPath()
            card.move(to: CGPoint(x: 10, y: 4))
            card.addLine(to: CGPoint(x: 24, y: 4))
            card.addLine(to: CGPoint(x: 31, y: 11))
            card.addLine(to: CGPoint(x: 31, y: 36))
            card.addLine(to: CGPoint(x: 10, y: 36))
            card.close()
            card.lineWidth = 2.5
            card.lineJoinStyle = .round
            UIColor.black.setStroke()
            card.stroke()
            UIColor.black.setFill()
            UIBezierPath(roundedRect: CGRect(x: 14.5, y: 17, width: 12, height: 12), cornerRadius: 2).fill()
        }
        return image.pngData()
    }()

    /// Switch 2 changed: CallKit reads the configuration again when it is replaced.
    func applyRecentsSetting(_ on: Bool) {
        recents = on
        let config = provider.configuration
        config.includesCallsInRecents = on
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
        provider = CXProvider(configuration: Self.configuration(recents: recents))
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
    /// when the Android phone has two). Steps for the notices and the app's own dials are `PhoneCenter`'s.
    func apply(_ steps: [CallKitStep], callerName: (String) -> String, send: (CallCommandRequest) -> Void) {
        for step in steps {
            switch step {
            case .reportIncoming(let uuid, let handle, let caps):
                let update = Self.update(caps)
                if !handle.isEmpty { update.remoteHandle = CXHandle(type: .phoneNumber, value: handle) }
                update.localizedCallerName = callerName(handle)
                provider.reportNewIncomingCall(with: uuid, update: update) { [weak self] error in
                    guard let error else {
                        Task { @MainActor in self?.onLog?("CALLKIT incoming reported ok=true") }
                        return
                    }
                    let why = Self.describe(error)
                    let refusal = Self.refusal(error)
                    Task { @MainActor in
                        self?.onLog?("CALLKIT incoming refused \(why) kind=\(refusal.rawValue)")
                        self?.onReportRefused?(uuid, refusal)
                    }
                }
            case .reportUpdate(let uuid, let caps):
                provider.reportCall(with: uuid, updated: Self.update(caps))
            case .requestHeld(let uuid, let held):
                request(CXSetHeldCallAction(call: uuid, onHold: held), kind: "held_mirror") { [weak self] in
                    self?.onMirrorFailed?(uuid)
                }
            case .reportOutgoingConnecting(let uuid):
                provider.reportOutgoingCall(with: uuid, startedConnectingAt: Date())
            case .reportOutgoingConnected(let uuid):
                provider.reportOutgoingCall(with: uuid, connectedAt: Date())
                // A call dialled here was answered: one tap of the system's success haptic (Tether's answer cue).
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            case .reportEnded(let uuid, let reason):
                provider.reportCall(with: uuid, endedAt: Date(), reason: Self.reason(reason))
                onLog?("CALLKIT ended reason=\(reason.rawValue)")
                if rebuildPending && !hasCalls() { rebuild("after the call") }
            case .send(let req):
                send(req)
            case .dialBound, .dialFailed, .postNotice, .removeNotice:
                break // the app's own call screen and notices (`PhoneCenter`)
            }
        }
    }

    /// What CallKit may offer: Hold and the keypad only when the gateway offers them; never video or grouping. Only the
    /// properties set here change a reported call.
    private static func update(_ caps: CallKitCapabilities) -> CXCallUpdate {
        let update = CXCallUpdate()
        update.hasVideo = false
        update.supportsDTMF = caps.dtmf
        update.supportsHolding = caps.holding
        update.supportsGrouping = false
        update.supportsUngrouping = false
        return update
    }

    /// A refusal for the log: the error's domain and code only (never its text or user info, which may name a handle).
    nonisolated static func describe(_ error: Error) -> String {
        let e = error as NSError
        return "domain=\(e.domain) code=\(e.code)"
    }

    /// Why CallKit refused a report or a transaction: the person's block list, their Focus, a missing VoIP background
    /// mode (NF-1 (e): this app never declares `voip`, ADR-0010), or anything else. The mapping is host-tested
    /// (`CallKitErrorCodes`, review of D22); only CallKit's constants are read here.
    nonisolated static func refusal(_ error: Error) -> CallKitRefusal {
        let e = error as NSError
        return errorCodes.refusal(domain: e.domain, code: e.code)
    }

    nonisolated static let errorCodes = CallKitErrorCodes(
        incomingCallDomain: CXErrorDomainIncomingCall,
        blockList: CXErrorCodeIncomingCallError.Code.filteredByBlockList.rawValue,
        doNotDisturb: CXErrorCodeIncomingCallError.Code.filteredByDoNotDisturb.rawValue,
        generalDomain: CXErrorDomain,
        missingVoIPBackgroundMode: CXError.Code.missingVoIPBackgroundMode.rawValue)

    // MARK: Requests from the app's own screens

    /// The user dialled in the app with a media route: CallKit's start action places the call (`startCall`). If CallKit
    /// refuses the transaction, the call is dialled without CallKit (`onStartRefused`).
    func startOutgoing(number: String) {
        let uuid = UUID()
        let action = CXStartCallAction(call: uuid, handle: CXHandle(type: .phoneNumber, value: number))
        action.isVideo = false
        request(action, kind: "start") { [weak self] in self?.onStartRefused?(uuid, number) }
    }

    /// An action on a call CallKit shows, taken on the app's call screen: through CallKit, so both stay in step. If
    /// CallKit refuses the transaction, the tap goes to the gateway directly (`onActionRefused`, NF-1 (b)).
    func requestAction(_ action: CallUserAction, uuid: UUID) {
        let refused: @MainActor @Sendable () -> Void = { [weak self] in self?.onActionRefused?(action, uuid) }
        switch action {
        case .answer: request(CXAnswerCallAction(call: uuid), kind: "answer", refused: refused)
        case .end: request(CXEndCallAction(call: uuid), kind: "end", refused: refused)
        case .setHeld(let held): request(CXSetHeldCallAction(call: uuid, onHold: held), kind: "held", refused: refused)
        case .dtmf(let digits):
            request(CXPlayDTMFCallAction(call: uuid, digits: digits, type: .singleTone), kind: "dtmf", refused: refused)
        }
    }

    /// [kind]: the action's kind for the log. [refused] runs on the main actor when CallKit refuses the transaction.
    private func request(_ action: CXCallAction, kind: String, retried: Bool = false,
                         refused: (@MainActor @Sendable () -> Void)? = nil) {
        calls.request(CXTransaction(action: action)) { [weak self] error in
            guard let error else { return }
            let lost = Self.lostProvider(error)
            let why = Self.describe(error)
            let unavailable = Self.refusal(error) == .missingVoIPBackgroundMode
            Task { @MainActor in
                guard let self else { return }
                self.onLog?("CALLKIT transaction refused action=\(kind) \(why) lost_provider=\(lost)")
                if unavailable { self.onCallKitUnavailable?() }
                refused?()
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
            audio?.prepareCallAudio() // CallKit dials exist only with a media route (Amendment 1)
            action.fulfill()
        } else {
            action.fail()
        }
    }

    /// The answer is sent to the gateway. Ring only: the call audio is not prepared, and once the action is fulfilled
    /// the planner ends the CallKit call by a report (`onAnswered`), never by an end action.
    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        let uuid = action.callUUID
        if onAction?(.answer, uuid) == true {
            if mediaRoute() { audio?.prepareCallAudio() }
            action.fulfill()
            Task { @MainActor [weak self] in self?.onAnswered?(uuid) }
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
