// The mapping between the gateway's calls (`call_state`, by `call_ref`) and CallKit's calls (by UUID), as a pure state
// machine (WS-I). The App's `CallController` executes the steps with CXProvider / CXCallController; this file decides.
//
// Rules (spec §15, §16, §20):
// - Only calls the gateway reports are shown. An incoming call is reported to CallKit only while it is RINGING_IN on an
//   authenticated session of the stored pairing (the app is running; no PushKit, no VoIP push, never a made-up call).
// - An outgoing call is reported only when the user started it here (CXStartCallAction → `call_dial`); it is bound to
//   the gateway's `call_ref` by the dial's `operation_id`. Calls started on the Android phone, or found ACTIVE/HELD
//   after a reconnect, are shown in the app only (reporting them would ring or dial).
// - The gateway's state is authoritative: CallKit actions become commands; the call ends in CallKit when the gateway
//   says it ended, when the dial fails, or when the session is lost (the iPhone then cannot control it).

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
    case reportOutgoingConnecting(UUID)
    case reportOutgoingConnected(UUID)
    case reportEnded(UUID, CallEndReason)
    /// Bring CallKit's hold state in line with the gateway (a `CXSetHeldCallAction` transaction).
    case requestHeld(UUID, Bool)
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
    /// The gateway is already in that state (e.g. the hold came from the gateway): fulfill, send nothing.
    case fulfill
    /// No `call_ref` yet (outgoing, dialling): fulfill now; the command follows as a `.send` step once bound.
    case fulfillAndDefer
    case fail
}

public struct CallKitPlanner {
    private struct Entry {
        var ref: Data?
        let outgoing: Bool
        var dialOperation: Data?
        var reportedConnecting = false
        var reportedConnected = false
        /// What CallKit believes about hold.
        var held = false
        /// The user ended it in CallKit: it is gone there; nothing more is reported.
        var endedByUser = false
        /// The user answered it in CallKit (incoming).
        var answered = false
    }

    private let newUUID: () -> UUID
    private var entries: [UUID: Entry] = [:]
    private var byRef: [Data: UUID] = [:]
    /// Refs that ended or are shown in the app only: never reported to CallKit later.
    private var done: [Data] = []
    private var unmanaged: [Data] = []
    private var endCauses: [Data: SCv1_DisconnectCause] = [:]
    private var calls: [Data: SCv1_CallState] = [:]

    public init(newUUID: @escaping () -> UUID = UUID.init) { self.newUUID = newUUID }

    public func callRef(for uuid: UUID) -> Data? { entries[uuid]?.ref }
    public func uuid(for ref: Data) -> UUID? { byRef[ref] }
    public var activeUUIDs: [UUID] { Array(entries.keys) }

    // MARK: Outgoing (started here)

    /// The user's `CXStartCallAction` was turned into `call_dial` operation [operation].
    public mutating func outgoingStarted(_ uuid: UUID, operation: Data) {
        entries[uuid] = Entry(ref: nil, outgoing: true, dialOperation: operation)
    }

    // MARK: Gateway state

    /// The gateway's ENDED `call_state` (observed before the command client drops it): the reason CallKit is told.
    public mutating func noteEnded(_ ref: Data, cause: SCv1_DisconnectCause) {
        endCauses[ref] = cause
        if endCauses.count > 64 { endCauses.removeAll() }
    }

    /// The command client's live calls after a change, and the state of each pending dial operation.
    public mutating func update(calls now: [Data: SCv1_CallState], dialPhase: (Data) -> OperationPhase?) -> [CallKitStep] {
        var steps: [CallKitStep] = []
        calls = now
        // Bind outgoing calls started here to their call_ref.
        for c in now.values where byRef[c.callRef] == nil && !c.operationID.isEmpty {
            guard let (uuid, entry) = entries.first(where: { $0.value.ref == nil && $0.value.dialOperation == c.operationID }) else { continue }
            var e = entry
            e.ref = c.callRef
            entries[uuid] = e
            byRef[c.callRef] = uuid
            if e.endedByUser, let req = Self.endRequest(c) { steps.append(.send(req)) }
        }
        for c in now.values.sorted(by: { $0.callRef.lexicographicallyPrecedes($1.callRef) }) {
            if done.contains(c.callRef) || unmanaged.contains(c.callRef) { continue }
            if let uuid = byRef[c.callRef], var e = entries[uuid] {
                if e.endedByUser { continue }
                if !e.outgoing && !e.answered && (c.status == .active || c.status == .held) {
                    // Answered on the Android phone itself: CallKit stops ringing; the call stays in the app.
                    finish(uuid)
                    steps.append(.reportEnded(uuid, .answeredElsewhere))
                    continue
                }
                if e.outgoing {
                    switch c.status {
                    case .dialing, .ringingOut, .connecting:
                        if !e.reportedConnecting { e.reportedConnecting = true; steps.append(.reportOutgoingConnecting(uuid)) }
                    case .active, .held:
                        if !e.reportedConnecting { e.reportedConnecting = true; steps.append(.reportOutgoingConnecting(uuid)) }
                        if !e.reportedConnected { e.reportedConnected = true; steps.append(.reportOutgoingConnected(uuid)) }
                    default: break
                    }
                }
                if c.status == .active || c.status == .held {
                    let held = c.status == .held
                    if held != e.held { e.held = held; steps.append(.requestHeld(uuid, held)) }
                }
                entries[uuid] = e
                continue
            }
            if c.direction == .incoming && c.status == .ringingIn && !c.emergency {
                let uuid = newUUID()
                entries[uuid] = Entry(ref: c.callRef, outgoing: false)
                byRef[c.callRef] = uuid
                steps.append(.reportIncoming(uuid, handle: c.presentation == .allowed ? c.number : ""))
            } else if c.status != .unspecified && c.status != .unknown && c.status != .ringingIn {
                remember(&unmanaged, c.callRef) // started on the Android phone, or already up after a reconnect
            }
        }
        // Calls that are gone: ended by the gateway.
        for (uuid, e) in entries {
            if let ref = e.ref {
                guard now[ref] == nil else { continue }
                finish(uuid)
                if !e.endedByUser { steps.append(.reportEnded(uuid, reason(for: ref, entry: e))) }
            } else if let op = e.dialOperation, let phase = dialPhase(op) {
                // A dial that ends without a call: refused, failed, unknown, no answer, or not sent.
                switch phase {
                case .failed, .refused, .notSent, .outcomeUnknown, .noAnswer:
                    entries[uuid] = nil
                    if !e.endedByUser { steps.append(.reportEnded(uuid, .failed)) }
                default: break
                }
            }
        }
        return steps
    }

    /// The session is lost: this iPhone can no longer control any call, so CallKit ends them (failed).
    /// The calls continue on the Android phone; after a reconnect they are shown in the app only.
    public mutating func sessionLost() -> [CallKitStep] {
        var steps: [CallKitStep] = []
        for (uuid, e) in entries.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            finish(uuid)
            if !e.endedByUser { steps.append(.reportEnded(uuid, .failed)) }
        }
        calls.removeAll()
        return steps
    }

    private mutating func finish(_ uuid: UUID) {
        if let ref = entries[uuid]?.ref {
            byRef[ref] = nil
            remember(&done, ref)
        }
        entries[uuid] = nil
    }

    private func remember(_ list: inout [Data], _ ref: Data) {
        list.append(ref)
        if list.count > 128 { list.removeFirst(list.count - 128) }
    }

    private func reason(for ref: Data, entry: Entry) -> CallEndReason {
        switch endCauses[ref] {
        case .missed?: return .unanswered
        case .answeredElsewhere?: return .answeredElsewhere
        case .rejected?: return entry.outgoing ? .remoteEnded : .declinedElsewhere
        case .local?: return entry.outgoing || entry.reportedConnected ? .remoteEnded : .declinedElsewhere
        case .busy?, .congestion?, .error?: return .failed
        case .canceled?: return entry.outgoing ? .failed : .unanswered
        default: return .remoteEnded
        }
    }

    // MARK: CallKit actions

    public mutating func userAction(_ action: CallUserAction, uuid: UUID) -> CallActionDecision {
        guard var e = entries[uuid] else { return .fail }
        guard let ref = e.ref, let c = calls[ref] else {
            // An outgoing call without a call_ref yet: only ending it is possible (sent once it is bound).
            if action == .end, e.outgoing {
                e.endedByUser = true
                entries[uuid] = e
                return .fulfillAndDefer
            }
            return .fail
        }
        let offered = Set(c.supportedActions)
        switch action {
        case .answer:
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
            if hold { return offered.contains(.hold) ? .send([.hold(ref)]) : .fail }
            return offered.contains(.unhold) ? .send([.unhold(ref)]) : .fail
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

    /// A CallKit action could not be sent (the client refused it locally): the user's end did not happen.
    public mutating func actionFailed(_ action: CallUserAction, uuid: UUID) {
        if action == .end { entries[uuid]?.endedByUser = false }
        if action == .answer { entries[uuid]?.answered = false }
    }
}
