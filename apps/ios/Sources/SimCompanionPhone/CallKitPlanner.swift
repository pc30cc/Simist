// The mapping between the gateway's calls (`call_state`, by `call_ref`) and CallKit's calls (by UUID), as a pure state
// machine (WS-I). The App's `CallController` executes the steps with CXProvider / CXCallController and `PhoneCenter` the
// notices and the call screen; this file decides.
//
// Rules (owner decision D22; ADR-0010 Recommendation A, "The honest limit", Amendment 1):
// - Switch 1 off (`CallKitPolicy.systemCallScreen`, the default): no call uses CallKit. A call ringing in is a
//   notification from this app (`postNotice(.incoming)`), removed as soon as it stops ringing; the app's own call screen
//   answers or declines it.
// - Switch 1 on: only a call RINGING_IN is reported (`reportNewIncomingCall`), while the app runs and only for calls the
//   authenticated link reports: no PushKit, no VoIP push, never a made-up call, never an emergency call (spec §15, §20).
//   Once it is answered (on the iPhone, a headset or a car, or on the Android phone) its CallKit call ends with
//   `answeredElsewhere` by a report: never by a `CXEndCallAction`, which the App maps to the gateway's end command. The
//   call continues on the app's own call screen; an answer taken on the iPhone also gets the honest-limit notice (its
//   voice stays on the Android phone). A decline on the iPhone rejects the call.
// - Amendment 1: with a media route (`CallKitPolicy.mediaRoute`; today lab builds only) a call answered on the iPhone,
//   or dialled in the app, keeps its CallKit call after the answer while its audio runs on the iPhone. If the audio does
//   not start within `mediaStartWaitMs` or stops, the call falls back to the ring-only behaviour above. A call dialled in
//   the app uses CXStartCallAction only with a media route; otherwise it is tracked here without CallKit.
// - Never mirrored: a call dialled or answered on the Android phone, or live when the link comes back, is not reported
//   to CallKit (it shows in the app only).
// - A ringing call keeps its CallKit UUID through a short reconnect (`ringReconnectGraceMs`), so one call leaves one
//   Recents entry; every other CallKit call ends when the session is lost (failed).
// - CallKit's Hold and keypad follow the gateway's `supported_actions`; actions become commands only when offered.
// - NF-1 (SC1-F7, docs/product/NATIVE-FEEL.md): a report CallKit refuses falls back, for that call, to the incoming
//   notice of the switch-off path (not for the person's own block list); `missingVoIPBackgroundMode` makes CallKit
//   unavailable for this app (switch 1 shows "Not available"; no `voip` mode is ever added). A tap on the app's call
//   screen goes through CallKit while CallKit holds the call; if CallKit refuses that transaction the command goes to
//   the gateway directly, exactly once per tap.
// Design origin: Tether 1.3.3's CallController (MIT, d1f97d3 = 2tell-old b5998b5), adapted (not code). Not taken from
// Tether: mirroring, its automatic re-send of an unconfirmed end, multi-client "move here", end tones, ringback.

import Foundation
import SimCompanionCommands
import SimCompanionProtocol

/// Why CallKit is told a call ended (mirrors `CXCallEndedReason`, which cannot be imported on Linux).
public enum CallEndReason: String, Equatable, Sendable {
    case failed, remoteEnded, unanswered, answeredElsewhere, declinedElsewhere
}

/// A command the App sends with the `CommandClient` for a CallKit action.
public enum CallCommandRequest: Equatable, Sendable {
    case answer(Data), reject(Data), end(Data), hold(Data), unhold(Data), dtmf(Data, Character)
}

/// What the call plan reads from the switches (`IntegrationSettings.callKitPolicy`).
public struct CallKitPolicy: Equatable, Sendable {
    /// D22 switch 1: incoming gateway calls ring on the system call screen.
    public var systemCallScreen: Bool
    /// ADR-0010 Amendment 1: a call's audio can run on this iPhone (today lab builds only).
    public var mediaRoute: Bool

    public init(systemCallScreen: Bool = false, mediaRoute: Bool = false) {
        self.systemCallScreen = systemCallScreen
        self.mediaRoute = mediaRoute
    }

    /// The privacy default: no CallKit at all.
    public static let off = CallKitPolicy()

    /// A call dialled in the app goes through CallKit (CXStartCallAction) only with switch 1 and a media route.
    public var dialsThroughCallKit: Bool { systemCallScreen && mediaRoute }
}

/// Why CallKit refused to report an incoming call (the App maps the `NSError`; NF-1).
public enum CallKitRefusal: String, Equatable, Sendable {
    /// The person blocked the number on this iPhone (`filteredByBlockList`): nothing rings.
    case blockList = "block_list"
    /// The person's Focus (`filteredByDoNotDisturb`): the notice, which Focus treats like any notification.
    case doNotDisturb = "do_not_disturb"
    /// `CXError.Code.missingVoIPBackgroundMode`: CallKit is not available to this app (no `voip` mode, ADR-0010).
    case missingVoIPBackgroundMode = "missing_voip_background_mode"
    /// Anything else (not entitled, an unknown error…).
    case other

    /// The call rings as the incoming notice instead.
    public var notifies: Bool { self != .blockList }
}

/// The `NSError` domains and codes CallKit refuses with. The App fills them from CallKit's own constants (CallKit cannot
/// be imported on Linux); the mapping is host-tested here (NF-1).
public struct CallKitErrorCodes: Equatable, Sendable {
    /// `CXErrorDomainIncomingCall`, with `filteredByBlockList` and `filteredByDoNotDisturb`.
    public var incomingCallDomain: String
    public var blockList: Int
    public var doNotDisturb: Int
    /// `CXErrorDomain`, with `missingVoIPBackgroundMode`.
    public var generalDomain: String
    public var missingVoIPBackgroundMode: Int

    public init(incomingCallDomain: String, blockList: Int, doNotDisturb: Int, generalDomain: String,
                missingVoIPBackgroundMode: Int) {
        self.incomingCallDomain = incomingCallDomain
        self.blockList = blockList
        self.doNotDisturb = doNotDisturb
        self.generalDomain = generalDomain
        self.missingVoIPBackgroundMode = missingVoIPBackgroundMode
    }

    /// Why CallKit refused a report or a transaction with this error: a code counts only in its own domain.
    public func refusal(domain: String, code: Int) -> CallKitRefusal {
        if domain == incomingCallDomain, code == blockList { return .blockList }
        if domain == incomingCallDomain, code == doNotDisturb { return .doNotDisturb }
        if domain == generalDomain, code == missingVoIPBackgroundMode { return .missingVoIPBackgroundMode }
        return .other
    }
}

/// What a tap on the app's own call screen did (NF-1 (b)); one gateway command per tap.
public enum TapOutcome: Equatable, Sendable {
    /// CallKit holds the call: request the action through it. CallKit's action comes back through `perform`; if CallKit
    /// refuses the transaction, `screenTapRefused` sends the tap's command directly.
    case throughCallKit(UUID)
    /// Done: the tap's command went to the gateway (nil) or could not (the issue to show on the call screen).
    case done(CommandIssue?)
    /// Nothing more to do: CallKit performed the tap already, or the tap is unknown.
    case nothing
    /// A dial cancelled before it had a call, whose end CallKit refused: apply these steps (CallKit is told it ended;
    /// the gateway gets the end once the call is bound).
    case steps([CallKitStep])
}

/// What to do with a CallKit action after `perform` (NF-1, review of D22).
public struct ActionOutcome: Equatable, Sendable {
    /// Fulfil CallKit's action (false: fail it).
    public var fulfill: Bool
    /// Show this on the app's call screen (nil: leave what is shown).
    public var issue: CommandIssue?
    /// Open the app's call screen on this call (an answer).
    public var showCall: Data?
    /// Apply these once CallKit's action is fulfilled or failed.
    public var steps: [CallKitStep]

    public init(fulfill: Bool, issue: CommandIssue? = nil, showCall: Data? = nil, steps: [CallKitStep] = []) {
        self.fulfill = fulfill
        self.issue = issue
        self.showCall = showCall
        self.steps = steps
    }
}

/// What CallKit may offer for a call: `CXCallUpdate.supportsHolding` / `supportsDTMF`.
public struct CallKitCapabilities: Equatable, Sendable {
    public var holding: Bool
    public var dtmf: Bool

    public init(holding: Bool, dtmf: Bool) {
        self.holding = holding
        self.dtmf = dtmf
    }

    /// From the gateway's `supported_actions`: Hold when it offers hold or unhold, the keypad when it offers DTMF.
    public init(_ actions: [SCv1_CallAction]) {
        holding = actions.contains(.hold) || actions.contains(.unhold)
        dtmf = actions.contains(.dtmf)
    }

    public static let none = CallKitCapabilities(holding: false, dtmf: false)
}

/// A local notification about a call (posted and removed by `PhoneCenter`; never logged with its text).
public enum CallNoticeKind: String, Equatable, Sendable, CaseIterable {
    /// No CallKit for the call (switch 1 off, or CallKit refused the report): it rings as a notification from this app,
    /// removed as soon as it stops ringing.
    case incoming
    /// An answer taken on the iPhone without iPhone audio: the call is connected on the Android phone (ADR-0010 "The
    /// honest limit" (3)). Removed when the call ends.
    case answeredOnAndroid = "answered"
    /// A call dialled here whose audio never reached the iPhone or stopped (Amendment 1's fallback). Removed when the
    /// call ends.
    case connectedOnAndroid = "connected"

    /// The notification's identifier: the kind and a call_ref prefix, never a number or a name.
    public func identifier(_ callRef: Data) -> String {
        "call-\(rawValue)-" + callRef.prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// Posted while the app is in front too: only the ring. In front, the call screen already says that the call's
    /// audio stays on the Android phone (ADR-0010 "The honest limit" (3)).
    public var postsWhileAppInFront: Bool { self == .incoming }

    /// Of the identifiers of the notifications in Notification Center, the call notices that [isLive] (the plan's
    /// `postedNoticeIdentifiers`) does not hold: a notice outlives the process that posted it (review of D22).
    public static func staleIdentifiers(_ identifiers: [String], isLive: (String) -> Bool) -> [String] {
        identifiers.filter { id in
            allCases.contains { id.hasPrefix("call-\($0.rawValue)-") } && !isLive(id)
        }
    }
}

/// What the App does.
public enum CallKitStep: Equatable, Sendable {
    /// `reportNewIncomingCall`; [handle] empty when the number is withheld or unknown.
    case reportIncoming(UUID, handle: String, CallKitCapabilities)
    /// `reportCall(with:updated:)` with these capabilities (the gateway's offer changed).
    case reportUpdate(UUID, CallKitCapabilities)
    /// A CXSetHeldCallAction for a call kept in CallKit that was held or resumed on the Android phone (sends nothing).
    case requestHeld(UUID, Bool)
    case reportOutgoingConnecting(UUID)
    case reportOutgoingConnected(UUID)
    case reportEnded(UUID, CallEndReason)
    /// A command owed from an earlier CallKit action (the user ended an outgoing call before it had a `call_ref`).
    case send(CallCommandRequest)
    /// A call dialled here became this call on the Android phone: the call screen shows it (no CallKit).
    case dialBound(UUID, callRef: Data)
    /// A call dialled here without CallKit failed or never became a call (no CallKit).
    case dialFailed(UUID)
    /// Post this notice ([handle]: the number for the title of an incoming one; empty otherwise).
    case postNotice(CallNoticeKind, callRef: Data, handle: String)
    case removeNotice(CallNoticeKind, callRef: Data)
}

/// An action from the CallKit UI.
public enum CallUserAction: Equatable, Sendable {
    case answer, end, setHeld(Bool), dtmf(String)
}

/// What to do with a CallKit action.
public enum CallActionDecision: Equatable, Sendable {
    /// Send these commands; fulfill the action when all were handed to the link, else fail it.
    case send([CallCommandRequest])
    /// Nothing to send (a mirrored hold, the gateway is already in that state, or a decline while the link is down):
    /// fulfill.
    case fulfill
    /// No `call_ref` yet (outgoing, dialling): fulfill now; the command follows as a `.send` step once bound.
    case fulfillAndDefer
    case fail
}

public struct CallKitPlanner {
    /// A dial the Android phone accepted but never followed with a call ends after this (Tether: 30 s).
    public static let dialWatchdogMs: UInt64 = 30_000
    /// A ringing CallKit call is kept this long after the session is lost, so that a short reconnect continues it under
    /// the same UUID (one call, one Recents entry). To be tuned by device test T7.
    public static let ringReconnectGraceMs: UInt64 = 10_000
    /// Amendment 1: after the answer (or the connection of a call dialled here) the call's audio must start on the
    /// iPhone within this time, else the call falls back to the ring-only behaviour. The gateway offers MEDIA once the
    /// call is ACTIVE (WS-G), valid 10 s, with one more offer 2 s after a failure.
    public static let mediaStartWaitMs: UInt64 = 8_000

    /// Statuses that mean an incoming call no longer rings because it was answered.
    private static let answeredStatuses: Set<SCv1_CallStatus> = [.connecting, .active, .held]

    private enum MediaKeep: Equatable {
        case none
        case waiting(sinceMs: UInt64)
        case running
    }

    private struct Entry {
        var ref: Data?
        /// Shown to CallKit. False: a call dialled in the app without CallKit, tracked only until it has a `call_ref`.
        let callKit: Bool
        /// An outgoing call dialled here (true) or an incoming call that rang here (false).
        let started: Bool
        var dialOperation: Data?
        var dialStartedMs: UInt64?
        var reportedConnecting = false
        var reportedConnected = false
        /// What CallKit believes about hold.
        var held = false
        /// The user ended it in CallKit (or on the call screen while dialling): nothing more is reported.
        var endedByUser = false
        /// Answered on this iPhone (CallKit's answer action).
        var answered = false
        /// The last status the gateway reported.
        var lastStatus: SCv1_CallStatus = .unspecified
        /// What CallKit was last told it may offer.
        var caps: CallKitCapabilities = .none
        /// Amendment 1: kept after the answer for its audio on the iPhone.
        var media: MediaKeep = .none
        /// Held states CallKit will echo for a mirrored hold (their echo sends nothing).
        var pendingHeld: Set<Bool> = []

        init(ref: Data?, callKit: Bool, started: Bool, dialOperation: Data? = nil, dialStartedMs: UInt64? = nil,
             lastStatus: SCv1_CallStatus = .unspecified, caps: CallKitCapabilities = .none) {
            self.ref = ref
            self.callKit = callKit
            self.started = started
            self.dialOperation = dialOperation
            self.dialStartedMs = dialStartedMs
            self.lastStatus = lastStatus
            self.caps = caps
        }
    }

    /// Switch 1 and the media route. A change applies to calls that start ringing (or are dialled) after it.
    public var policy: CallKitPolicy

    private let newUUID: () -> UUID
    private var entries: [UUID: Entry] = [:]
    private var byRef: [Data: UUID] = [:]
    /// Refs the gateway ended: never reported again.
    private var done: [Data] = []
    /// Refs whose CallKit call ended while the call went on (at the answer, a refused report, a decline while the link
    /// was down): never reported to CallKit again.
    private var released: [Data] = []
    private var endCauses: [Data: SCv1_DisconnectCause] = [:]
    private var calls: [Data: SCv1_CallState] = [:]
    /// Notices posted per call.
    private var notices: [Data: Set<CallNoticeKind>] = [:]
    /// When the session was lost (nil while connected).
    private var lostAtMs: UInt64?
    /// After a reconnect, until the session's call_snapshot (or the grace's end): an absent call is not yet gone.
    private var snapshotDueUntilMs: UInt64?
    /// The call's audio runs on the iPhone (Amendment 1; `mediaChanged`).
    private var mediaRunning = false
    /// A tap on the app's call screen sent through CallKit whose action CallKit has not performed yet (NF-1).
    private struct ScreenTap {
        let uuid: UUID
        let action: CallUserAction
        /// The command it owes if CallKit refuses it or performs it for a call the plan let go: computed at the tap,
        /// from the call's status then (nil: a dial cancelled before it had a call).
        let owed: CallCommandRequest?
    }

    private var screenTaps: [ScreenTap] = []
    /// Calls whose CallKit ring ended without an answer it could take (a refused report or answer) while the call was
    /// not known (the link down, the snapshot not here yet): they ring as the incoming notice once known to ring.
    private var noticeOwed: [Data] = []
    /// Calls an answer was handed to the link for (CallKit's, or a tap's sent directly): a refused report posts no
    /// notice for them.
    private var answerSent: [Data] = []
    /// CallKit refused this app for good (`missingVoIPBackgroundMode`, NF-1): calls ring as notices whatever switch 1
    /// says, and switch 1 shows "Not available". Memory only: learnt again after a relaunch.
    public private(set) var callKitUnavailable = false

    public init(policy: CallKitPolicy = .off, newUUID: @escaping () -> UUID = UUID.init) {
        self.policy = policy
        self.newUUID = newUUID
    }

    public func callRef(for uuid: UUID) -> Data? { entries[uuid]?.ref }
    /// The CallKit call of [ref], if CallKit shows it.
    public func uuid(for ref: Data) -> UUID? { byRef[ref] }
    public var activeUUIDs: [UUID] { Array(entries.keys) }
    /// CallKit shows a call (the MEDIA channel is allowed only then, ADR-0008; CallKit is set up again only without one).
    public var hasCalls: Bool { entries.values.contains { $0.callKit } }
    /// Something here needs the clock (a dial's watchdog, the media wait, the reconnect grace).
    public var needsClock: Bool {
        !entries.isEmpty || ((lostAtMs != nil || snapshotDueUntilMs != nil) && !notices.isEmpty)
    }
    /// A call dialled here that has no `call_ref` yet (and was not ended by the user).
    public var unboundDial: UUID? {
        entries.filter { $0.value.ref == nil && $0.value.dialOperation != nil && !$0.value.endedByUser }
            .keys.sorted { $0.uuidString < $1.uuidString }.first
    }
    public var hasUnboundDial: Bool { unboundDial != nil }
    public func isCallKit(_ uuid: UUID) -> Bool { entries[uuid]?.callKit == true }
    /// The notices currently posted for [ref].
    public func notices(for ref: Data) -> Set<CallNoticeKind> { notices[ref] ?? [] }
    /// The identifiers of every notice this plan holds (any other call notice in Notification Center is stale).
    public var postedNoticeIdentifiers: Set<String> {
        Set(notices.flatMap { ref, kinds in kinds.map { $0.identifier(ref) } })
    }
    /// Incoming calls ring on the system call screen: switch 1, unless CallKit refused this app for good.
    public var ringsInCallKit: Bool { policy.systemCallScreen && !callKitUnavailable }
    /// A call dialled in the app goes through CallKit's start action (switch 1 and a media route, CallKit available).
    public var dialsThroughCallKit: Bool { policy.dialsThroughCallKit && !callKitUnavailable }

    // MARK: Calls dialled here

    /// A dial from the app became `call_dial` operation [operation]: through CallKit's start action ([callKit], only
    /// with a media route), or tracked here without CallKit until it has a call.
    public mutating func outgoingStarted(_ uuid: UUID, operation: Data, nowMs: UInt64 = 0, callKit: Bool) {
        entries[uuid] = Entry(ref: nil, callKit: callKit, started: true, dialOperation: operation, dialStartedMs: nowMs)
    }

    // MARK: Gateway state

    /// The gateway's ENDED `call_state` (observed before the command client drops it): the reason CallKit is told; the
    /// call is never reported again.
    public mutating func noteEnded(_ ref: Data, cause: SCv1_DisconnectCause) {
        endCauses[ref] = cause
        if endCauses.count > 64 { endCauses.removeAll() }
        markDone(ref)
    }

    /// The command client's live calls after a change, and the state of each pending dial operation.
    /// [nowMs] (monotonic) runs the dial watchdog and the media wait; nil skips them. [callsKnown]: the list is the
    /// session's (`CommandClient.callsKnown`); after a reconnect a call missing from a list not known yet is kept until
    /// the snapshot or the reconnect grace's end, so a ringing call is not ended and rung again under a new UUID.
    public mutating func update(calls now: [Data: SCv1_CallState], dialPhase: (Data) -> OperationPhase?,
                                nowMs: UInt64? = nil, callsKnown: Bool = true) -> [CallKitStep] {
        var steps: [CallKitStep] = []
        calls = now
        if let lost = lostAtMs { snapshotDueUntilMs = lost + Self.ringReconnectGraceMs }
        lostAtMs = nil
        if callsKnown { snapshotDueUntilMs = nil }
        if let until = snapshotDueUntilMs, let nowMs, nowMs >= until { snapshotDueUntilMs = nil }
        let known = snapshotDueUntilMs == nil
        let ordered = now.values.sorted { $0.callRef.lexicographicallyPrecedes($1.callRef) }
        // Calls dialled here meet their call_ref.
        for c in ordered where byRef[c.callRef] == nil && !c.operationID.isEmpty {
            guard let (uuid, entry) = entries.first(where: { $0.value.ref == nil && $0.value.dialOperation == c.operationID })
            else { continue }
            var e = entry
            if !e.endedByUser { steps.append(.dialBound(uuid, callRef: c.callRef)) }
            if e.endedByUser, let req = Self.endRequest(c) { steps.append(.send(req)) }
            guard e.callKit else {
                entries[uuid] = nil // the app's call screen follows the call from here
                continue
            }
            e.ref = c.callRef
            entries[uuid] = e
            byRef[c.callRef] = uuid
        }
        for c in ordered {
            let ref = c.callRef
            if done.contains(ref) { continue }
            if let uuid = byRef[ref], var e = entries[uuid] {
                e.lastStatus = c.status
                entries[uuid] = e
                if e.endedByUser { continue }
                if !e.started && !e.answered && Self.answeredStatuses.contains(c.status) {
                    // Answered on the Android phone (or a headset there): the ring here stops, nothing is mirrored.
                    release(uuid)
                    steps.append(.reportEnded(uuid, .answeredElsewhere))
                    continue
                }
                let caps = CallKitCapabilities(c.supportedActions)
                if caps != e.caps {
                    entries[uuid]?.caps = caps
                    steps.append(.reportUpdate(uuid, caps))
                }
                steps += progress(uuid, c, nowMs: nowMs)
                if (c.status == .active || c.status == .held), let cur = entries[uuid], cur.answered || cur.started {
                    let held = c.status == .held
                    if held != cur.held {
                        entries[uuid]?.held = held
                        entries[uuid]?.pendingHeld.insert(held)
                        steps.append(.requestHeld(uuid, held))
                    }
                }
                continue
            }
            // A call whose CallKit ring ended while it was not known (a refused report or answer): its notice once it
            // is known to ring.
            if let i = noticeOwed.firstIndex(of: ref) {
                noticeOwed.remove(at: i)
                if !c.emergency, c.status == .ringingIn, notices[ref] == nil {
                    steps.append(post(.incoming, ref, handle: c.presentation == .allowed ? c.number : ""))
                }
                continue
            }
            // First seen: only a call ringing in, never an emergency call, never one up on the Android phone.
            guard !c.emergency, c.status == .ringingIn, c.direction == .incoming,
                  !released.contains(ref), notices[ref] == nil else { continue }
            let handle = c.presentation == .allowed ? c.number : ""
            if ringsInCallKit {
                let uuid = newUUID()
                let caps = CallKitCapabilities(c.supportedActions)
                byRef[ref] = uuid
                entries[uuid] = Entry(ref: ref, callKit: true, started: false, lastStatus: c.status, caps: caps)
                steps.append(.reportIncoming(uuid, handle: handle, caps))
            } else {
                steps.append(post(.incoming, ref, handle: handle))
            }
        }
        // Amendment 1: a call kept for its audio whose audio did not start in time falls back to the ring-only screen.
        if let nowMs {
            for (uuid, e) in entries.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
                guard case .waiting(let since) = e.media, nowMs >= since + Self.mediaStartWaitMs,
                  let ref = e.ref, now[ref] != nil else { continue }
                steps += fallBack(uuid)
            }
        }
        // Calls that are gone: ended by the gateway; dials without a call.
        for (uuid, e) in entries.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            if let ref = e.ref {
                guard now[ref] == nil, known else { continue }
                finish(uuid, gatewayEnded: true)
                if !e.endedByUser { steps.append(.reportEnded(uuid, reason(for: ref, entry: e))) }
            } else if let op = e.dialOperation {
                var failed = false
                switch dialPhase(op) {
                case .failed?, .refused?, .notSent?, .outcomeUnknown?, .noAnswer?: failed = true
                default: break
                }
                if let nowMs, let t = e.dialStartedMs, nowMs >= t + Self.dialWatchdogMs { failed = true }
                if failed {
                    entries[uuid] = nil
                    if !e.callKit {
                        steps.append(.dialFailed(uuid))
                    } else if !e.endedByUser {
                        steps.append(.reportEnded(uuid, .failed))
                    }
                }
            }
        }
        // An owed notice for a call that is gone is not owed any more.
        if known { noticeOwed.removeAll { now[$0] == nil } }
        // Notices: the incoming one goes as soon as the call stops ringing, every one when the call is gone.
        for ref in notices.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            guard var kinds = notices[ref] else { continue }
            let c = now[ref]
            if c == nil && !known { continue }
            if kinds.contains(.incoming), c?.status != .ringingIn {
                kinds.remove(.incoming)
                steps.append(.removeNotice(.incoming, callRef: ref))
            }
            if c == nil {
                for k in kinds.sorted(by: { $0.rawValue < $1.rawValue }) { steps.append(.removeNotice(k, callRef: ref)) }
                kinds.removeAll()
            }
            notices[ref] = kinds.isEmpty ? nil : kinds
        }
        return steps
    }

    /// A call dialled here through CallKit: progress once per stage; at the connection the media wait starts.
    private mutating func progress(_ uuid: UUID, _ c: SCv1_CallState, nowMs: UInt64?) -> [CallKitStep] {
        guard var e = entries[uuid], e.callKit, e.started, !e.endedByUser else { return [] }
        var steps: [CallKitStep] = []
        switch c.status {
        case .dialing, .ringingOut, .connecting, .active, .held:
            if !e.reportedConnecting { e.reportedConnecting = true; steps.append(.reportOutgoingConnecting(uuid)) }
        default: break
        }
        if (c.status == .active || c.status == .held) && !e.reportedConnected {
            e.reportedConnected = true
            steps.append(.reportOutgoingConnected(uuid))
            // CallKit dials exist only with a media route: the call stays while its audio runs on the iPhone.
            e.media = mediaRunning ? .running : .waiting(sinceMs: nowMs ?? 0)
        }
        entries[uuid] = e
        return steps
    }

    // MARK: After CallKit's answer, and the media

    /// CallKit's answer action for [uuid] was fulfilled (the answer command is sent). Ring only: the CallKit call ends
    /// with `answeredElsewhere` and the honest-limit notice follows. With a media route the call stays while its audio
    /// starts (Amendment 1).
    public mutating func answerPerformed(_ uuid: UUID, nowMs: UInt64) -> [CallKitStep] {
        guard var e = entries[uuid], e.callKit, !e.started, e.answered, e.media == .none else { return [] }
        if policy.mediaRoute {
            e.media = mediaRunning ? .running : .waiting(sinceMs: nowMs)
            entries[uuid] = e
            return []
        }
        return fallBack(uuid)
    }

    /// Whether the call's audio runs on the iPhone (Amendment 1). Started: calls waiting for it are kept. Stopped (or it
    /// failed to start): every call kept for it falls back to the ring-only behaviour at once.
    public mutating func mediaChanged(running: Bool) -> [CallKitStep] {
        mediaRunning = running
        var steps: [CallKitStep] = []
        for (uuid, e) in entries.sorted(by: { $0.key.uuidString < $1.key.uuidString }) where e.media != .none {
            if running {
                entries[uuid]?.media = .running
            } else {
                steps += fallBack(uuid)
            }
        }
        return steps
    }

    /// The ring-only end of a call CallKit shows: `answeredElsewhere` by a report (the Android phone carries the call),
    /// and the notice that its voice stays there.
    private mutating func fallBack(_ uuid: UUID) -> [CallKitStep] {
        guard let e = entries[uuid], let ref = e.ref else { return [] }
        release(uuid)
        return [.reportEnded(uuid, .answeredElsewhere),
                post(e.started ? .connectedOnAndroid : .answeredOnAndroid, ref, handle: "")]
    }

    /// CallKit refused to report [uuid] (NF-1). It is never reported again; unless the person's own block list refused
    /// it, a call still ringing becomes the incoming notice of the switch-off path, removed when it stops ringing.
    /// `missingVoIPBackgroundMode` also makes CallKit unavailable for the calls that follow.
    public mutating func reportRefused(_ uuid: UUID, _ refusal: CallKitRefusal) -> [CallKitStep] {
        if refusal == .missingVoIPBackgroundMode { callKitUnavailable = true }
        guard let e = entries[uuid], e.callKit, !e.started, let ref = e.ref else { return [] }
        release(uuid)
        // Not for the person's own block list, nor for a call answered meanwhile (no notice flashes up).
        guard refusal.notifies, !e.answered, !answerSent.contains(ref) else { return [] }
        return ringAsNotice(ref)
    }

    /// [ref]'s CallKit ring ended without an answer it could take: the incoming notice now if the call is known to
    /// ring, once it is if the call is not known (the link down, or the snapshot not here yet), never if it stopped.
    private mutating func ringAsNotice(_ ref: Data) -> [CallKitStep] {
        guard let c = calls[ref] else {
            noticeOwed.removeAll { $0 == ref }
            noticeOwed.append(ref)
            if noticeOwed.count > 16 { noticeOwed.removeFirst(noticeOwed.count - 16) }
            return []
        }
        guard c.status == .ringingIn else { return [] }
        return [post(.incoming, ref, handle: c.presentation == .allowed ? c.number : "")]
    }

    /// CallKit refused a transaction with `missingVoIPBackgroundMode` (NF-1): no CallKit for the calls that follow.
    public mutating func markCallKitUnavailable() { callKitUnavailable = true }

    private mutating func post(_ kind: CallNoticeKind, _ ref: Data, handle: String) -> CallKitStep {
        notices[ref, default: []].insert(kind)
        return .postNotice(kind, callRef: ref, handle: handle)
    }

    // MARK: Session and CallKit

    /// The session is lost: this iPhone can no longer control any call. A call ringing in CallKit, and a call notice,
    /// are kept for `ringReconnectGraceMs` (a short reconnect continues the call under the same UUID); every other
    /// CallKit call ends (failed) and continues on the Android phone, shown in the app only after the reconnect. Called
    /// again while the session stays down (the call tick): after the grace, what still rings here ends and no call
    /// notice stays. [canWait]: the app is not in the background. Only then does the call tick run through the grace:
    /// iOS suspends a background app, so a loss there (or the app going to the background during the grace) ends
    /// everything at once, never leaving a stale ring or notice (review of D22).
    public mutating func sessionLost(nowMs: UInt64, canWait: Bool = true) -> [CallKitStep] {
        var steps: [CallKitStep] = []
        calls.removeAll()
        let ordered = entries.sorted(by: { $0.key.uuidString < $1.key.uuidString })
        let first = lostAtMs == nil
        if first { lostAtMs = nowMs }
        let lost = lostAtMs ?? nowMs
        if canWait {
            if first {
                for (uuid, e) in ordered {
                    let ringing = e.callKit && !e.started && !e.answered && !e.endedByUser && e.lastStatus == .ringingIn
                    if ringing { continue } // kept through a short reconnect
                    steps += end(uuid, e)
                }
                return steps
            }
            guard nowMs >= lost + Self.ringReconnectGraceMs else { return [] }
        }
        for (uuid, e) in ordered { steps += end(uuid, e) }
        for ref in notices.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            for k in (notices[ref] ?? []).sorted(by: { $0.rawValue < $1.rawValue }) {
                steps.append(.removeNotice(k, callRef: ref))
            }
        }
        notices.removeAll()
        return steps
    }

    private mutating func end(_ uuid: UUID, _ e: Entry) -> [CallKitStep] {
        finish(uuid, gatewayEnded: false)
        if !e.callKit { return [.dialFailed(uuid)] }
        return e.endedByUser ? [] : [.reportEnded(uuid, .failed)]
    }

    /// CallKit reset (its daemon restarted, or the provider was rebuilt): it forgot every call. A call still ringing is
    /// reported again from the next update; nothing else is (no mirroring). Dials without CallKit are kept.
    public mutating func callKitReset() {
        for (uuid, e) in entries where e.callKit {
            if let ref = e.ref { byRef[ref] = nil }
            entries[uuid] = nil
        }
    }

    private mutating func finish(_ uuid: UUID, gatewayEnded: Bool) {
        if let ref = entries[uuid]?.ref {
            byRef[ref] = nil
            if gatewayEnded { markDone(ref) }
        }
        entries[uuid] = nil
    }

    private mutating func markDone(_ ref: Data) {
        guard !done.contains(ref) else { return }
        done.append(ref)
        if done.count > 128 { done.removeFirst(done.count - 128) }
    }

    /// The CallKit call of [uuid] ends while the call goes on: never reported to CallKit again.
    private mutating func release(_ uuid: UUID) {
        if let ref = entries[uuid]?.ref {
            byRef[ref] = nil
            released.append(ref)
            if released.count > 128 { released.removeFirst(released.count - 128) }
        }
        entries[uuid] = nil
    }

    /// Tether's reasons: an incoming call that ended while still ringing was not answered; a busy or failed network
    /// fails it; anything else is ended by the far end.
    private func reason(for ref: Data, entry: Entry) -> CallEndReason {
        let cause = endCauses[ref]
        if cause == .answeredElsewhere { return .answeredElsewhere }
        if !entry.started && !entry.answered { return .unanswered }
        switch cause {
        case .busy?, .congestion?, .error?: return .failed
        case .canceled? where entry.started && !entry.reportedConnected: return .failed
        default: return .remoteEnded
        }
    }

    // MARK: Taps on the app's call screen (NF-1)

    /// A tap on the app's own call screen for [callRef], [status] the call's status now (`CommandClient.calls`): through
    /// CallKit while CallKit holds the call (both stay in step), else its one command straight to the gateway with
    /// [send] (nil: handed to the link; else why not). The command it owes is computed now, from the status the person
    /// saw: a Decline refused later still rejects, never ends a call answered on the Android phone meanwhile.
    public mutating func screenTap(_ action: CallUserAction, callRef: Data, status: SCv1_CallStatus?,
                                   send: (CallCommandRequest) -> CommandIssue?) -> TapOutcome {
        guard let req = Self.directRequest(action, callRef: callRef, status: status) else { return .done(.invalidDigit) }
        if let uuid = byRef[callRef], entries[uuid]?.callKit == true {
            addTap(ScreenTap(uuid: uuid, action: action, owed: req))
            return .throughCallKit(uuid)
        }
        return .done(sendOwed(req, send))
    }

    /// "Cancel" on the call screen while a call dialled here has no `call_ref` yet: through CallKit for a CallKit dial
    /// (a tap like the others), else its end follows once it is bound.
    public mutating func cancelDial() -> TapOutcome {
        guard let uuid = unboundDial else { return .nothing }
        if entries[uuid]?.callKit == true {
            addTap(ScreenTap(uuid: uuid, action: .end, owed: nil))
            return .throughCallKit(uuid)
        }
        _ = userAction(.end, uuid: uuid)
        return .nothing
    }

    /// CallKit refused the transaction of a tap: its command goes to the gateway directly with [send], once. Nothing
    /// when CallKit performed the action already (its command went through `perform`) or the tap is unknown.
    public mutating func screenTapRefused(_ action: CallUserAction, uuid: UUID,
                                          send: (CallCommandRequest) -> CommandIssue?) -> TapOutcome {
        guard let tap = takeTap(action, uuid) else { return .nothing }
        if let owed = tap.owed { return .done(sendOwed(owed, send)) }
        // A cancelled dial: CallKit is told it ended; the gateway gets the end as soon as the call is bound, or now.
        guard var e = entries[uuid], e.started else { return .nothing }
        if let ref = e.ref {
            guard let c = calls[ref], let req = Self.endRequest(c) else { return .nothing }
            return .done(sendOwed(req, send))
        }
        e.endedByUser = true
        entries[uuid] = e
        return .steps([.reportEnded(uuid, .failed)])
    }

    /// CallKit's action [action] for [uuid] comes from a tap on the app's call screen (a failure is shown there).
    public func isScreenTap(_ action: CallUserAction, uuid: UUID) -> Bool {
        screenTaps.contains { $0.uuid == uuid && $0.action == action }
    }

    /// The gateway command of a tap sent directly: a decline of a call ringing in rejects it; DTMF one key per tap.
    public static func directRequest(_ action: CallUserAction, callRef: Data,
                                     status: SCv1_CallStatus?) -> CallCommandRequest? {
        switch action {
        case .answer: return .answer(callRef)
        case .end: return status == .ringingIn ? .reject(callRef) : .end(callRef)
        case .setHeld(let held): return held ? .hold(callRef) : .unhold(callRef)
        case .dtmf(let digits):
            guard digits.count == 1, let d = digits.first, "0123456789*#".contains(d) else { return nil }
            return .dtmf(callRef, d)
        }
    }

    private mutating func addTap(_ tap: ScreenTap) {
        screenTaps.append(tap)
        if screenTaps.count > 16 { screenTaps.removeFirst(screenTaps.count - 16) }
    }

    /// The tap behind CallKit's [action] for [uuid], taken once.
    private mutating func takeTap(_ action: CallUserAction, _ uuid: UUID) -> ScreenTap? {
        guard let i = screenTaps.firstIndex(where: { $0.uuid == uuid && $0.action == action }) else { return nil }
        return screenTaps.remove(at: i)
    }

    /// One command to the gateway; an answer is remembered (a refused report then posts no notice).
    private mutating func sendOwed(_ req: CallCommandRequest, _ send: (CallCommandRequest) -> CommandIssue?) -> CommandIssue? {
        let issue = send(req)
        if issue == nil { noteSent(req) }
        return issue
    }

    private mutating func noteSent(_ req: CallCommandRequest) {
        guard case .answer(let ref) = req else { return }
        answerSent.append(ref)
        if answerSent.count > 16 { answerSent.removeFirst(answerSent.count - 16) }
    }

    // MARK: CallKit actions

    /// CallKit's action [action] for [uuid] (its own screen, a headset or a car, or a tap on the app's call screen sent
    /// through it), with [send] handing one command to the command client (nil: handed to the link; else why not).
    /// [connected]: the session is up (what a failed tap shows). The App only executes the outcome.
    public mutating func perform(_ action: CallUserAction, uuid: UUID, connected: Bool,
                                 send: (CallCommandRequest) -> CommandIssue?) -> ActionOutcome {
        // Before `userAction`, which takes the tap once CallKit performs it.
        let tapped = isScreenTap(action, uuid: uuid)
        let ref = entries[uuid]?.ref
        switch userAction(action, uuid: uuid) {
        case .send(let requests):
            for r in requests {
                if let issue = send(r) {
                    actionFailed(action, uuid: uuid)
                    return ActionOutcome(fulfill: false, issue: issue, steps: answerFailed(action, uuid))
                }
                noteSent(r)
            }
            // The person's end is fulfilled: CallKit ends its call with the action, the plan lets it go (a decline
            // the Android phone answered meanwhile is not left as a CallKit call).
            if action == .end, ref != nil { release(uuid) }
            return ActionOutcome(fulfill: true, showCall: action == .answer ? ref : nil)
        case .fulfill, .fulfillAndDefer:
            return ActionOutcome(fulfill: true)
        case .fail:
            // CallKit performed a tap for a call the plan let go meanwhile: the tap's command goes directly, once.
            if entries[uuid] == nil, let tap = takeTap(action, uuid), let owed = tap.owed {
                return ActionOutcome(fulfill: false, issue: sendOwed(owed, send))
            }
            let issue: CommandIssue? = tapped ? (connected ? .actionNotOffered : .notConnected) : nil
            return ActionOutcome(fulfill: false, issue: issue, steps: answerFailed(action, uuid))
        }
    }

    /// CallKit's answer of a call ringing here failed: iOS may drop that call, so the plan lets it go (CallKit is told
    /// it ended) and the call rings as the incoming notice, now if it is known to ring, else once it is.
    private mutating func answerFailed(_ action: CallUserAction, _ uuid: UUID) -> [CallKitStep] {
        guard action == .answer, let e = entries[uuid], e.callKit, !e.started, let ref = e.ref else { return [] }
        release(uuid)
        return [.reportEnded(uuid, .failed)] + ringAsNotice(ref)
    }

    /// The decision for CallKit's [action] on [uuid] (`perform` sends it).
    public mutating func userAction(_ action: CallUserAction, uuid: UUID) -> CallActionDecision {
        guard var e = entries[uuid] else { return .fail }
        // CallKit performs it: a tap behind it is no longer owed a direct command (one command per tap). A tap for a
        // call the plan let go stays owed (`perform` sends it).
        if let i = screenTaps.firstIndex(where: { $0.uuid == uuid && $0.action == action }) { screenTaps.remove(at: i) }
        // The echo of a mirrored hold sends nothing.
        if case .setHeld(let h) = action, e.pendingHeld.remove(h) != nil {
            entries[uuid] = e
            return .fulfill
        }
        if lostAtMs != nil, e.ref != nil {
            // The link is down (a ringing call kept for a short reconnect): nothing can reach the Android phone. A
            // decline stops the ring here and the call is not shown here again; anything else fails.
            guard action == .end else { return .fail }
            release(uuid)
            return .fulfill
        }
        guard let ref = e.ref, let c = calls[ref] else {
            // An outgoing call without a call_ref yet: only ending it is possible (sent once it is bound).
            if action == .end, e.started {
                e.endedByUser = true
                entries[uuid] = e
                return .fulfillAndDefer
            }
            return .fail
        }
        let offered = Set(c.supportedActions)
        switch action {
        case .answer:
            if c.status == .active || c.status == .held { e.answered = true; entries[uuid] = e; return .fulfill }
            guard offered.contains(.answer) else { return .fail }
            e.answered = true
            entries[uuid] = e
            return .send([.answer(ref)])
        case .end:
            guard let req = Self.endRequest(c) else { return .fail }
            e.endedByUser = true
            entries[uuid] = e
            return .send([req])
        case .setHeld(let hold):
            if (c.status == .held) == hold {
                e.held = hold
                entries[uuid] = e
                return .fulfill
            }
            guard offered.contains(hold ? .hold : .unhold) else { return .fail }
            e.held = hold
            entries[uuid] = e
            return .send([hold ? .hold(ref) : .unhold(ref)])
        case .dtmf(let digits):
            guard offered.contains(.dtmf), !digits.isEmpty, digits.count <= CatalogueLimits.maxDtmfDigits,
                  digits.allSatisfy({ "0123456789*#".contains($0) }) else { return .fail }
            return .send(digits.map { .dtmf(ref, $0) }) // one command per key, as the user pressed them
        }
    }

    /// The user's end of a call: reject while it rings in, else end; nothing when neither is offered.
    static func endRequest(_ c: SCv1_CallState) -> CallCommandRequest? {
        let offered = Set(c.supportedActions)
        if c.status == .ringingIn, offered.contains(.reject) { return .reject(c.callRef) }
        if offered.contains(.end) { return .end(c.callRef) }
        if offered.contains(.reject) { return .reject(c.callRef) }
        return nil
    }

    /// A CallKit action could not be sent (the client refused it locally): CallKit keeps the call as it was.
    public mutating func actionFailed(_ action: CallUserAction, uuid: UUID) {
        switch action {
        case .end: entries[uuid]?.endedByUser = false
        case .answer: entries[uuid]?.answered = false
        case .setHeld(let h): entries[uuid]?.held = !h
        case .dtmf: break
        }
    }

    /// A mirrored hold CallKit refused: forget that its echo is pending.
    public mutating func mirrorFailed(_ uuid: UUID) {
        entries[uuid]?.pendingHeld.removeAll()
    }
}
