// A call from the shell's screens that the live phone took is sent to the Android phone a moment later (U9 review R3).
// `PhoneCenter.dial` only checks the link, the feature and the SIM, opens the call screen and asks CallKit to start the
// call; the request goes out when CallKit performs its start action (`PhoneCenter.placeCall`). If that fails,
// `PhoneCenter` sets `lastIssue`, forgets the dialled number and closes the call screen. The note after the call
// (`ActionNotice`) was worked out right after `dial`, when there was nothing to say, so without this the call screen
// would open and close with no reason given (COPY-RULES.md section 7). The development Phone screen shows
// `PhoneCenter.lastIssue` all the time; the shell shows the later failure once, as a note.

import SimCompanionCommands

/// The live phone's call state as far as a call from the shell is concerned (`PhoneCenter.lastIssue`,
/// `dialingNumber != nil`, `screenCall != nil`).
public struct LiveCallProgress: Equatable, Sendable {
    public let lastIssue: CommandIssue?
    /// A call dialled from this iPhone has no call on the Android phone yet.
    public let dialing: Bool
    /// The call screen shows a call the Android phone reported.
    public let callBound: Bool

    public init(lastIssue: CommandIssue?, dialing: Bool, callBound: Bool) {
        self.lastIssue = lastIssue
        self.dialing = dialing
        self.callBound = callBound
    }
}

public struct PlacedCallWatch: Equatable, Sendable {
    /// A call was handed over and has neither become a call on the Android phone nor failed yet.
    public private(set) var waiting = false

    public init() {}

    /// After a call from the shell: [handedOver] when the source took it (`ShellActionOutcome.handedOver`), [now] the
    /// live phone right after. A refusal at once (`lastIssue` set) was shown by the note already; only a call that is
    /// being dialled is watched.
    public mutating func started(handedOver: Bool, now: LiveCallProgress?) {
        waiting = handedOver && now?.lastIssue == nil && now?.dialing == true
    }

    /// The live phone changed: the issue to show now, once; nil otherwise.
    /// - An issue while waiting: the request failed after the call was handed over.
    /// - The call became one on the Android phone: the call screen shows the rest.
    /// - No longer dialling and no issue (ended on the call screen or by CallKit): nothing of ours to say.
    public mutating func changed(_ now: LiveCallProgress?) -> CommandIssue? {
        guard waiting, let now else { return nil }
        if let issue = now.lastIssue {
            waiting = false
            return issue
        }
        if now.callBound || !now.dialing { waiting = false }
        return nil
    }
}
