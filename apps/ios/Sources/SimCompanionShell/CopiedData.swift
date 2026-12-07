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
//
// Copies outside this app (reviews SEC-R2-1, HC2-1, HC2-3; `CopiesOutsideApp`). Main's D22 switches, set on the
// development Phone screen (`PhoneView`), can put copies where closing the app, "Delete copies" and "Forget" do not
// reach them, or where "Delete copies" reaches further than the app:
// - switch 2, "Show calls in the Phone app" (`PhoneCenter.callsInPhoneRecents`, in effect only with switch 1, which
//   stores it off when turned off): iOS writes each call that rings here, with the caller's name, into the Phone app's
//   Recents, which may sync through iCloud and stays until the person deletes it there (PRIVACY_DATA_MAP C16);
// - switch 3, "Show in the Contacts app" (`ContactsProviderSwitch.isOn`, opt-in contacts build only): the copied names
//   and numbers are a file in the App Group container and a list in the Contacts app, which outlive the app (C23).
//   "Delete copies" runs `PhoneCenter.clear()`, the unpair wipe, which turns the switch off and removes the list; it
//   does not come back by itself, and the shell has no control to turn it on again.
// So the shell never says "only in this app's memory" while one of them is on, and its delete and forget confirmations
// say what happens to those copies.

import SimCompanionCommands

/// The copies a D22 switch puts outside this app's memory, as the live phone's switches stand now; none for the sample
/// phone, which rings nothing and provides no contacts.
public struct CopiesOutsideApp: Equatable, Sendable {
    /// Switch 2 is on: calls that ring here are also kept in the Phone app's Recents.
    public let callsInPhoneApp: Bool
    /// Switch 3 is on: the Android phone's contacts are also a list in the Contacts app.
    public let contactsInContactsApp: Bool

    public init(callsInPhoneApp: Bool, contactsInContactsApp: Bool) {
        self.callsInPhoneApp = callsInPhoneApp
        self.contactsInContactsApp = contactsInContactsApp
    }

    public static let none = CopiesOutsideApp(callsInPhoneApp: false, contactsInContactsApp: false)

    public var any: Bool { callsInPhoneApp || contactsInContactsApp }

    /// Copied data's note on where the copies are: "only in this app's memory" only while no switch is on, else that
    /// sentence for the rest, followed by one line per copy outside the app.
    public var copiedNote: [ShellKey] { [any ? .copiedNoteOutside : .copiedNote] + noteLines }

    /// The share step's note, the same way.
    public var shareNote: [ShellKey] { [any ? .shareNoteOutside : .shareNote] + noteLines }

    /// The guided tour's copied-data text.
    public var tourCopiedDataBody: ShellKey { any ? .tourCopiedDataBodyOutside : .tourCopiedDataBody }

    /// "Delete copies from this iPhone"'s confirmation: the Phone app's Recents stay; the Contacts app's list goes and
    /// its switch is turned off.
    public var deleteMessage: [ShellKey] { [.copiedDeleteMessage] + dialogLines }

    /// "Forget"'s confirmation, the same way (Forget is the unpair path, which does the same to both).
    public var forgetMessage: [ShellKey] { [.forgetMessage] + dialogLines }

    private var noteLines: [ShellKey] {
        (callsInPhoneApp ? [.outsideCalls] : []) + (contactsInContactsApp ? [.outsideContacts] : [])
    }

    private var dialogLines: [ShellKey] {
        (callsInPhoneApp ? [.outsideCallsStay] : []) + (contactsInContactsApp ? [.outsideContactsRemoved] : [])
    }
}

extension ShellMode {
    /// Whether "Forget this phone" and "Delete copies from this iPhone" ask for a confirmation first. Only the live
    /// phone's do: the sample phone forgets and deletes nothing (`DemoShellSource`), and those confirmations promise a
    /// deletion and tell the person to forget this iPhone on their real Android phone. So a sample tap shows at once
    /// what it did not do ("Sample phone: nothing was deleted."; COPY-RULES section 6, review R3-COPY-3).
    public var asksBeforeForgetOrDelete: Bool { self == .live }
}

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
