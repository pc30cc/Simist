// "Delete copies from this iPhone" (Settings: Copied data; D17-UI-PLAN.md section 8; COPY-RULES.md section 5; step
// U10). The delete runs `PhoneCenter.clear()`, the unpair wipe: besides the copied messages, call history, contacts and
// this app's notifications, it forgets the command client's operations, sync cursors and last device status. So it is
// refused, with the reason shown, while it would cut into something under way:
// - a call is live or being placed (`CommandClient.calls` not empty, or `PhoneCenter.dialingNumber` set);
// - an operation is in flight: phase sending, accepted, submitted or sentReported (the phases `CommandClient.inUse`
//   counts) and still within its own final deadline. Forgetting it would lose its outcome; an operation past its
//   final deadline is settled as far as this iPhone waits, so it does not block the delete for ever. A sent SMS
//   (sentReported) still waits for its delivery report, so the reason says "waiting for its result", not "being sent".
// The command client reports no change when a sent SMS passes its final deadline (only `tick()` moves the other
// phases), so `recheck` says when the refusal ends by itself and Copied data redraws then (U10 review R2).
// Otherwise it is allowed, and when the phones are linked it is followed by `PhoneCenter.refresh()`, which asks the
// Android phone's status again at once (until it is back the screens say "Checking with your Android phone"). The sync
// cursors were forgotten, so the next sync starts from the beginning, as after a new pairing.
//
// `PhoneCenter.swift` is not edited: the live source reads what it needs and asks this type.

import SimCompanionCommands

/// What the delete would cut into: one operation of the command client, by phase and final deadline.
public struct OperationSnapshot: Equatable, Sendable {
    public let phase: OperationPhase
    /// Monotonic milliseconds (the command client's clock) by which its final answer is due.
    public let finalDeadlineMs: UInt64

    public init(phase: OperationPhase, finalDeadlineMs: UInt64) {
        self.phase = phase
        self.finalDeadlineMs = finalDeadlineMs
    }
}

public enum DeleteCopiesDecision: Equatable, Sendable {
    /// Delete now; [refreshAfter]: then ask the Android phone again (linked only).
    case allowed(refreshAfter: Bool)
    /// Not now, for this reason.
    case refused(ShellKey)

    /// The reason shown under the button; nil when the delete is allowed.
    public var reason: ShellKey? {
        if case .refused(let key) = self { return key }
        return nil
    }
}

/// When "Delete copies" may change by itself: the first operation in flight passes its final deadline.
public struct DeleteCopiesRecheck: Hashable, Sendable {
    /// That deadline on the command client's clock (ms); it names the wait, so a view restarts its wait only when it
    /// changes.
    public let deadlineMs: UInt64
    /// Milliseconds from now until then (more than 0).
    public let inMs: UInt64

    public init(deadlineMs: UInt64, inMs: UInt64) {
        self.deadlineMs = deadlineMs
        self.inMs = inMs
    }
}

public enum DeleteCopies {
    /// [liveCalls]: `CommandClient.calls.count`; [dialing]: `PhoneCenter.dialingNumber != nil`; [operations] and
    /// [nowMs] on the command client's monotonic clock; [linked]: `LinkBadge.linked`.
    public static func decide(liveCalls: Int, dialing: Bool, operations: [OperationSnapshot], nowMs: UInt64,
                              linked: Bool) -> DeleteCopiesDecision {
        if liveCalls > 0 || dialing { return .refused(.copiedRefusedCall) }
        if operations.contains(where: { isInFlight($0, nowMs: nowMs) }) { return .refused(.copiedRefusedInFlight) }
        return .allowed(refreshAfter: linked)
    }

    /// When a refusal for operations in flight ends by itself: the first final deadline among [operations] still in
    /// flight at [nowMs]; nil when none is.
    public static func recheck(operations: [OperationSnapshot], nowMs: UInt64) -> DeleteCopiesRecheck? {
        guard let deadline = operations.filter({ isInFlight($0, nowMs: nowMs) }).map(\.finalDeadlineMs).min() else {
            return nil
        }
        return DeleteCopiesRecheck(deadlineMs: deadline, inMs: deadline - nowMs)
    }

    /// Whether [operation] still waits for its outcome (the phases `CommandClient.inUse` counts, before its final
    /// deadline).
    public static func isInFlight(_ operation: OperationSnapshot, nowMs: UInt64) -> Bool {
        guard nowMs < operation.finalDeadlineMs else { return false }
        switch operation.phase {
        case .sending, .accepted, .submitted, .sentReported: return true
        case .deliveryReported, .completed, .failed, .refused, .outcomeUnknown, .noAnswer, .notSent: return false
        }
    }
}
