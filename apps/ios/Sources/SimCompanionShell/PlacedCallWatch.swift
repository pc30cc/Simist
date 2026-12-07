// A call from the shell's screens that the live phone took is sent to the Android phone a moment later (U9 review R3).
// `PhoneCenter.dial` only checks the link, the feature and the SIM, opens the call screen and asks CallKit to start the
// call; the request goes out when CallKit performs its start action (`PhoneCenter.placeCall`). If that fails,
// `PhoneCenter` sets `lastIssue`, forgets the dialled number and closes the call screen. The note after the call
// (`ActionNotice`) was worked out right after `dial`, when there was nothing to say, so without this the call screen
// would open and close with no reason given (COPY-RULES.md section 7). The development Phone screen shows
// `PhoneCenter.lastIssue` all the time; the shell shows the later failure once, as a note.
//
// A refusal or failure that comes back once `call_dial` is out never reaches `lastIssue` (review R2-IOS-1): it is the
// dial operation's phase (`OperationPhase.issue`: refused, failed, not sent, outcome unknown, no answer), the plan ends
// the dial (`CallKitPlanner`: `dialFailed`, or CallKit's call ended as failed) and the call screen closes. So the watch
// also reads the newest dial operation (`DialOperationState`): a dial that ends without a call while that operation,
// started after this call was handed over, carries an issue failed, and the note gives its reason. A cancel on the call
// screen ends the dial while the operation is still under way (no issue): nothing of ours to say. `PhoneCenter.swift`
// is not edited by the UI branch, so the live shell reads the operation from the command client itself.

import Foundation
import SimCompanionCommands

/// The newest `call_dial` operation of the live phone (`CommandClient.order`, newest last) and the reason its phase gives,
/// if any (`OperationPhase.issue`).
public struct DialOperationState: Equatable, Sendable {
    public let id: Data
    public let issue: CommandIssue?

    public init(id: Data, issue: CommandIssue?) {
        self.id = id
        self.issue = issue
    }
}

/// The live phone's call state as far as a call from the shell is concerned (`PhoneCenter.lastIssue`,
/// `dialingNumber != nil`, `screenCall != nil`, the command client's newest dial operation).
public struct LiveCallProgress: Equatable, Sendable {
    public let lastIssue: CommandIssue?
    /// A call dialled from this iPhone has no call on the Android phone yet.
    public let dialing: Bool
    /// The call screen shows a call the Android phone reported.
    public let callBound: Bool
    /// The newest `call_dial` operation; nil when the command client holds none.
    public let dial: DialOperationState?

    public init(lastIssue: CommandIssue?, dialing: Bool, callBound: Bool, dial: DialOperationState? = nil) {
        self.lastIssue = lastIssue
        self.dialing = dialing
        self.callBound = callBound
        self.dial = dial
    }
}

public struct PlacedCallWatch: Equatable, Sendable {
    /// A call was handed over and has neither become a call on the Android phone nor failed yet.
    public private(set) var waiting = false
    /// The newest dial operation before this call was handed over: its issue belongs to an earlier call.
    private var earlierDial: Data?

    public init() {}

    /// After a call from the shell: [handedOver] when the source took it (`ShellActionOutcome.handedOver`), [now] the
    /// live phone right after, [earlierDial] the newest dial operation's id read just before the call was handed over.
    /// A refusal at once (`lastIssue` set) was shown by the note already; only a call that is being dialled is watched.
    public mutating func started(handedOver: Bool, now: LiveCallProgress?, earlierDial: Data? = nil) {
        waiting = handedOver && now?.lastIssue == nil && now?.dialing == true
        self.earlierDial = earlierDial
    }

    /// The live phone changed: the issue to show now, once; nil otherwise.
    /// - An issue while waiting: the request failed after the call was handed over.
    /// - The call became one on the Android phone: the call screen shows the rest.
    /// - No longer dialling and no call: the reason this call's dial operation gives, if it gives one (the Android
    ///   phone refused or failed the request, or no answer came; review R2-IOS-1); none for a dial ended on the call
    ///   screen while its operation was still under way, or one that never had an operation of its own.
    public mutating func changed(_ now: LiveCallProgress?) -> CommandIssue? {
        guard waiting, let now else { return nil }
        if let issue = now.lastIssue {
            waiting = false
            return issue
        }
        if now.callBound {
            waiting = false
            return nil
        }
        guard !now.dialing else { return nil }
        waiting = false
        guard let dial = now.dial, dial.id != earlierDial else { return nil }
        return dial.issue
    }
}
