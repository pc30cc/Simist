// The mapping between the gateway's calls (`call_state`, by `call_ref`) and CallKit's calls (by UUID), as a pure state
// machine (WS-I). The App's `CallController` executes the steps with CXProvider / CXCallController; this file decides.
//
// Behaviour follows Tether 1.3.3's CallController (design adapted, not code; MIT, d1f97d3 = 2tell-old b5998b5):
// - A call RINGING_IN is reported with `reportNewIncomingCall` (the iPhone rings), while the app runs, only for calls
//   the authenticated link reports. No PushKit, no VoIP push, never a made-up call (spec §15, §20).
// - A call the user dials here: CXStartCallAction → `call_dial`; bound to its `call_ref` by the dial's `operation_id`.
// - A call that is not ringing when first seen (dialled or answered on the Android phone, or live after a reconnect)
//   is shown as a started call: a *mirrored* CXStartCallAction that sends nothing.
// - Answered on the Android phone while ringing here: a mirrored CXAnswerCallAction (sends nothing). Held or resumed
//   there: a mirrored CXSetHeldCallAction.
// - The gateway's state is authoritative: CallKit actions become commands only when the call offers them; the call ends
//   in CallKit when the gateway says so, when the dial fails or is not followed by a call within 30 s, or when the
//   session is lost (the call continues on the Android phone and comes back as a started call after a reconnect).
// Not taken from Tether: its automatic re-send of an end that the phone did not confirm within 2 s (this client never
// resends), multi-client "answered elsewhere / move here", end tones, ringback, audio routes (media, WS-A).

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

/// What the App does with CallKit.
public enum CallKitStep: Equatable, Sendable {
    /// `reportNewIncomingCall`; [handle] empty when the number is withheld or unknown.
    case reportIncoming(UUID, handle: String)
    /// A mirrored CXStartCallAction for a call that is already up on the Android phone (sends nothing).
    case mirrorStart(UUID, handle: String)
    /// A mirrored CXAnswerCallAction: answered on the Android phone (sends nothing).
    case mirrorAnswer(UUID)
    /// A mirrored CXSetHeldCallAction: held / resumed on the Android phone (sends nothing).
    case requestHeld(UUID, Bool)
    case reportOutgoingConnecting(UUID)
    case reportOutgoingConnected(UUID)
    case reportEnded(UUID, CallEndReason)
    /// A command owed from an earlier CallKit action (the user ended an outgoing call before it had a `call_ref`).
    case send(CallCommandRequest)
}

/// An action from the CallKit UI.
public enum CallUserAction: Equatable, Sendable {
    case answer, end, setHeld(Bool), dtmf(String)
}

/// What to do with a CallKit action.
public enum CallActionDecision: Equatable, Sendable {
    /// Send these commands; fulfill the action when all were handed to the link, else fail it.
    case send([CallCommandRequest])
    /// Nothing to send (a mirrored action, or the gateway is already in that state): fulfill.
    case fulfill
    /// No `call_ref` yet (outgoing, dialling): fulfill now; the command follows as a `.send` step once bound.
    case fulfillAndDefer
    case fail
}

public struct CallKitPlanner {
    /// A dial the Android phone accepted but never followed with a call ends after this (Tether: 30 s).
    public static let dialWatchdogMs: UInt64 = 30_000

    private struct Entry {
        var ref: Data?
        /// Shown to CallKit as an outgoing (started) call: dialled here or mirrored.
        let started: Bool
        var dialOperation: Data?
        var dialStartedMs: UInt64?
        /// CallKit has performed the start action (progress reports before that are held back).
        var startPerformed: Bool
        var mirrored: Bool
        var reportedConnecting = false
        var reportedConnected = false
        /// What CallKit believes about hold.
        var held = false
        /// The user ended it in CallKit: it is gone there; nothing more is reported.
        var endedByUser = false
        /// Answered (in CallKit, or mirrored from the Android phone).
        var answered = false
        /// The last status the gateway reported.
        var lastStatus: SCv1_CallStatus = .unspecified
        /// Mirrored actions pending on this call (their CallKit echo sends nothing).
        var pendingMirror: Set<String> = []
    }

    private let newUUID: () -> UUID
    private var entries: [UUID: Entry] = [:]
    private var byRef: [Data: UUID] = [:]
    /// Refs the gateway ended: never reported to CallKit again.
    private var done: [Data] = []
    private var endCauses: [Data: SCv1_DisconnectCause] = [:]
    private var calls: [Data: SCv1_CallState] = [:]

    public init(newUUID: @escaping () -> UUID = UUID.init) { self.newUUID = newUUID }

    public func callRef(for uuid: UUID) -> Data? { entries[uuid]?.ref }
    public func uuid(for ref: Data) -> UUID? { byRef[ref] }
    public var activeUUIDs: [UUID] { Array(entries.keys) }
    public var hasCalls: Bool { !entries.isEmpty }

    // MARK: Start actions

    /// The user's `CXStartCallAction` was turned into `call_dial` operation [operation].
    public mutating func outgoingStarted(_ uuid: UUID, operation: Data, nowMs: UInt64 = 0) {
        entries[uuid] = Entry(ref: nil, started: true, dialOperation: operation, dialStartedMs: nowMs, startPerformed: true,
                              mirrored: false)
    }

    /// True when [uuid] is a mirrored start: CallKit's start action for it sends nothing.
    public func isMirroredStart(_ uuid: UUID) -> Bool { entries[uuid]?.mirrored == true }

    /// CallKit performed the mirrored start action for [uuid]: progress that arrived before is reported now.
    public mutating func startPerformed(_ uuid: UUID) -> [CallKitStep] {
        guard var e = entries[uuid] else { return [] }
        e.startPerformed = true
        entries[uuid] = e
        guard let ref = e.ref, let c = calls[ref] else { return [] }
        return progress(uuid, c)
    }

    // MARK: Gateway state

    /// The gateway's ENDED `call_state` (observed before the command client drops it): the reason CallKit is told.
    public mutating func noteEnded(_ ref: Data, cause: SCv1_DisconnectCause) {
        endCauses[ref] = cause
        if endCauses.count > 64 { endCauses.removeAll() }
    }

    /// The command client's live calls after a change, and the state of each pending dial operation.
    /// [nowMs] (monotonic) runs the dial watchdog; nil skips it.
    public mutating func update(calls now: [Data: SCv1_CallState], dialPhase: (Data) -> OperationPhase?,
                                nowMs: UInt64? = nil) -> [CallKitStep] {
        var steps: [CallKitStep] = []
        calls = now
        // Bind outgoing calls dialled here to their call_ref.
        for c in now.values where byRef[c.callRef] == nil && !c.operationID.isEmpty {
            guard let (uuid, entry) = entries.first(where: { $0.value.ref == nil && $0.value.dialOperation == c.operationID }) else { continue }
            var e = entry
            e.ref = c.callRef
            entries[uuid] = e
            byRef[c.callRef] = uuid
            if e.endedByUser, let req = Self.endRequest(c) { steps.append(.send(req)) }
        }
        for c in now.values.sorted(by: { $0.callRef.lexicographicallyPrecedes($1.callRef) }) {
            if done.contains(c.callRef) { continue }
            if let uuid = byRef[c.callRef], var e = entries[uuid] {
                let previous = e.lastStatus
                e.lastStatus = c.status
                entries[uuid] = e
                if e.endedByUser { continue }
                if !e.started && !e.answered && (c.status == .active || c.status == .held) && previous == .ringingIn {
                    // Answered on the Android phone: CallKit stops ringing and shows the call as answered.
                    e.answered = true
                    e.pendingMirror.insert("answer")
                    entries[uuid] = e
                    steps.append(.mirrorAnswer(uuid))
                }
                steps += progress(uuid, c)
                if (c.status == .active || c.status == .held), let cur = entries[uuid], cur.answered || cur.started {
                    let held = c.status == .held
                    if held != cur.held {
                        var x = cur
                        x.held = held
                        x.pendingMirror.insert(held ? "hold" : "unhold")
                        entries[uuid] = x
                        steps.append(.requestHeld(uuid, held))
                    }
                }
                continue
            }
            guard !c.emergency, c.status != .unspecified, c.status != .unknown, c.status != .ending else { continue }
            let handle = c.presentation == .allowed ? c.number : ""
            let uuid = newUUID()
            byRef[c.callRef] = uuid
            if c.direction == .incoming && c.status == .ringingIn {
                entries[uuid] = Entry(ref: c.callRef, started: false, startPerformed: false, mirrored: false, lastStatus: c.status)
                steps.append(.reportIncoming(uuid, handle: handle))
            } else {
                // Dialled or answered on the Android phone, or live when the link came back: a started call.
                var e = Entry(ref: c.callRef, started: true, startPerformed: false, mirrored: true, lastStatus: c.status)
                e.held = false
                entries[uuid] = e
                steps.append(.mirrorStart(uuid, handle: handle))
            }
        }
        // Calls that are gone: ended by the gateway; dials without a call.
        for (uuid, e) in entries.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            if let ref = e.ref {
                guard now[ref] == nil else { continue }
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
                    if !e.endedByUser { steps.append(.reportEnded(uuid, .failed)) }
                }
            }
        }
        return steps
    }

    /// Outgoing progress, once per stage, only after CallKit performed the start action.
    private mutating func progress(_ uuid: UUID, _ c: SCv1_CallState) -> [CallKitStep] {
        guard var e = entries[uuid], e.started, e.startPerformed, !e.endedByUser else { return [] }
        var steps: [CallKitStep] = []
        switch c.status {
        case .dialing, .ringingOut, .connecting, .active, .held:
            if !e.reportedConnecting { e.reportedConnecting = true; steps.append(.reportOutgoingConnecting(uuid)) }
        default: break
        }
        if (c.status == .active || c.status == .held) && !e.reportedConnected {
            e.reportedConnected = true
            steps.append(.reportOutgoingConnected(uuid))
        }
        entries[uuid] = e
        return steps
    }

    /// The session is lost: this iPhone can no longer control any call, so CallKit ends them (failed). The calls
    /// continue on the Android phone; after a reconnect they are shown again (a ringing one rings again).
    public mutating func sessionLost() -> [CallKitStep] {
        var steps: [CallKitStep] = []
        for (uuid, e) in entries.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            finish(uuid, gatewayEnded: false)
            if !e.endedByUser { steps.append(.reportEnded(uuid, .failed)) }
        }
        calls.removeAll()
        return steps
    }

    /// CallKit reset (its daemon restarted, or the provider was rebuilt): it forgot every call. They are reported again
    /// from the next update.
    public mutating func callKitReset() {
        entries.removeAll()
        byRef.removeAll()
    }

    private mutating func finish(_ uuid: UUID, gatewayEnded: Bool) {
        if let ref = entries[uuid]?.ref {
            byRef[ref] = nil
            if gatewayEnded {
                done.append(ref)
                if done.count > 128 { done.removeFirst(done.count - 128) }
            }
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

    // MARK: CallKit actions

    public mutating func userAction(_ action: CallUserAction, uuid: UUID) -> CallActionDecision {
        guard var e = entries[uuid] else { return .fail }
        // The echo of a mirrored action sends nothing.
        let mirrorKey: String?
        switch action {
        case .answer: mirrorKey = "answer"
        case .setHeld(let h): mirrorKey = h ? "hold" : "unhold"
        default: mirrorKey = nil
        }
        if let k = mirrorKey, e.pendingMirror.remove(k) != nil {
            entries[uuid] = e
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

    /// A mirrored action CallKit refused: forget that its echo is pending.
    public mutating func mirrorFailed(_ uuid: UUID) {
        entries[uuid]?.pendingMirror.removeAll()
    }
}
