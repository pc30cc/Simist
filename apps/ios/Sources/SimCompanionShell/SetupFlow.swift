// The shell's setup flow on the iPhone (D17-UI-PLAN.md section 8): Welcome, "Setup 1 of 2: Pair", "Setup 2 of 2: What
// your Android phone shares", Ready, then the shell's tabs. A stored pairing (PAIRED) skips setup. "Try the sample
// phone" leaves setup for the sample phone. Pairing itself is the development path's own (`LinkSessionModel.pair(with:)`,
// `cancelPairing()`), so its logged transitions are the same; this flow only follows the pairing state. A pairing that
// becomes PAIRED while Welcome (or the sample phone) is shown, for example one started on the development screen before
// the preview was opened, is remembered: "Set up" then goes straight to step 2, never to a pair step with nothing to do.
// In step 2 and Ready, "Pair again" (the Android phone unpaired this iPhone) goes back to setup's own pair step, so
// setup never has a second pair step in a sheet over it (U8 review R4); Back from there returns to step 2 while the
// pairing is still held.
//
// Pure: the app feeds it button taps and pairing state changes.

import SimCompanionProtocol

public enum SetupStep: String, Sendable, CaseIterable {
    case welcome
    /// Setup 1 of 2.
    case pair
    /// Setup 2 of 2.
    case share
    case ready
    /// Setup is over: the shell's tabs.
    case finished
    /// The user chose the sample phone from Welcome.
    case samplePhone

    /// The step chip ("Setup 1 of 2"): `(index, of)`; nil outside the two numbered steps.
    public var chip: (index: Int, of: Int)? {
        switch self {
        case .pair: return (1, 2)
        case .share: return (2, 2)
        default: return nil
        }
    }
}

public enum SetupEvent: Equatable, Sendable {
    /// Welcome: "Set up".
    case setUp
    /// Welcome: "Try the sample phone".
    case trySample
    /// Share step: "Continue".
    case continueTapped
    /// Ready: "Start" (or "Take the tour", which starts the shell with the tour).
    case start
    /// Back from the pair step: to Welcome, or to step 2 while this iPhone still holds its pairing (the pair step was
    /// opened with `pairTapped`).
    case back
    /// Step 2 or Ready: the recovery view's "Pair now" or "Pair again" (the Android phone unpaired this iPhone). Goes
    /// back to setup's own pair step, which starts at "already paired" while the pairing is still held.
    case pairTapped
    /// The sample phone's "Exit" while setup was not done.
    case exitSample
}

public struct SetupFlow: Equatable, Sendable {
    public private(set) var step: SetupStep
    /// Whether the last pairing state seen (`init`, `pairingChanged`) was PAIRED.
    private var paired: Bool

    /// A stored pairing skips setup; any other state starts at Welcome.
    public init(pairing: PairingState) {
        paired = pairing == .paired
        step = paired ? .finished : .welcome
    }

    /// Applies a tap; returns false (and changes nothing) when the tap does not belong to the current step.
    @discardableResult
    public mutating func handle(_ event: SetupEvent) -> Bool {
        let next: SetupStep?
        switch (event, step) {
        case (.setUp, .welcome): next = paired ? .share : .pair
        case (.trySample, .welcome): next = .samplePhone
        case (.back, .pair): next = paired ? .share : .welcome
        case (.pairTapped, .share), (.pairTapped, .ready): next = .pair
        case (.continueTapped, .share): next = .ready
        case (.start, .ready): next = .finished
        case (.exitSample, .samplePhone): next = .welcome
        default: next = nil
        }
        guard let n = next else { return false }
        step = n
        return true
    }

    /// Follows the pairing: the pair step moves on once PAIRED; a pairing lost during steps 2 and Ready goes back to
    /// the pair step. Once setup is finished it stays finished (the shell's link banner offers recovery). On Welcome and
    /// the sample phone the state is only remembered for "Set up" (the user is not moved without a tap). A pair step
    /// opened with `pairTapped` while PAIRED stays until the pairing changes (its "already paired" asks to forget it).
    public mutating func pairingChanged(_ state: PairingState) {
        paired = state == .paired
        switch step {
        case .pair where state == .paired: step = .share
        case .share where state != .paired, .ready where state != .paired: step = .pair
        default: break
        }
    }

    /// What a pair step shows for the current pairing state. The app asks `PairStepScans.stepState`, which adds what
    /// the step itself has seen.
    /// - `hasProblem` is `PairStepScans.hasProblem(_:lastProblemSet:)`: a problem of a scan made in this pair step, or
    ///   a step opened while this iPhone still holds a pairing; never a `CompanionPairing.lastProblem` left from before.
    /// - `deadline` is `CompanionPairing.deadline` and `now` the current time, both in seconds on one clock.
    public static func pairStep(_ state: PairingState, hasProblem: Bool, deadline: Double?, now: Double) -> PairStepState {
        if let problem = IssueKeys.pairingProblem(state, hasProblem: hasProblem) { return .failed(problem) }
        switch state {
        case .pendingLocalConsent:
            let left = deadline.map { max(0, Int(($0 - now).rounded(.up))) }
            return .waiting(secondsLeft: left)
        case .paired: return .paired
        case .unpaired, .expiredPairingAttempt, .repairRequired, .revoked: return .scan
        }
    }

    /// Whether a change of the stored pairing's state is a pairing just made (key confirmation of a scanned code): the
    /// shell's success haptic (D17-UI-PLAN.md section 5, "Motion and haptics"). Nil (the sample phone) never is.
    public static func pairingMade(from old: PairingState?, to new: PairingState?) -> Bool {
        old == .pendingLocalConsent && new == .paired
    }
}

public enum PairStepState: Equatable, Sendable {
    /// Instructions and the "Scan" button.
    case scan
    /// A scanned code is being confirmed: seconds left (nil when unknown) and Cancel.
    case waiting(secondsLeft: Int?)
    /// One reason and one action.
    case failed(PairingProblem)
    /// Done: the flow moves to step 2.
    case paired
}

/// What the pair step now shown has seen, so that it shows its own results only (U8 review R1, R3). `CompanionPairing`
/// stays unchanged: the app keeps one value of this per pair step (setup step 1, or the sheet from "Pair now" and "Pair
/// again" on the link banner) and asks it for the step's state (`stepState`).
/// - Which `CompanionPairing.lastProblem` is the step's own. `lastProblem` is cleared only by an accepted scan
///   (`CompanionPairing.scanned`); unpair and cancel keep it. So a problem from an earlier scan (made on the development
///   screen, or while paired before the pairing was forgotten) is still set when a new pair step opens, and must not be
///   shown as this step's failure. `CompanionPairing.scanned` sets or clears `lastProblem` synchronously, so after a
///   scan made in this step the flag describes that scan. Before one, the reason comes from the pairing state alone
///   (expired, pair again).
/// - Whether the step opened while this iPhone still held a pairing (the Android phone unpaired it: "Pair again"). It
///   then starts at "already paired", whose action forgets that pairing first. Once the step has seen this iPhone
///   without a pairing, PAIRED is the step's success.
/// - Whether the step's own Forget made the pairing REVOKED. That is where a new attempt starts ("Scan the code"), not a
///   failure; "The saved pairing can't be used any more" stays the reason for a pairing forgotten or lost before the
///   step opened.
public struct PairStepScans: Equatable, Sendable {
    /// Whether a code was scanned in this step since it opened or since its Forget.
    public private(set) var scannedInThisStep = false
    /// Whether this step has seen this iPhone without a pairing (any state but PAIRED).
    public private(set) var sawUnpaired: Bool
    /// Whether this step's Forget was confirmed.
    public private(set) var forgottenInThisStep = false

    /// A new pair step opened at [state] (the stored pairing's state then): problems from before are not its own.
    public init(opening state: PairingState) {
        sawUnpaired = state != .paired
    }

    /// The stored pairing's state changed while the step is shown.
    public mutating func pairingChanged(_ state: PairingState) {
        if state != .paired { sawUnpaired = true }
    }

    /// A code scanned in this step was handed to `LinkSessionModel.pair(with:)`.
    public mutating func scanned() { scannedInThisStep = true }

    /// The step's "Forget the pairing first" was confirmed and handed to the link session (`ShellAction.forgetPhone`).
    /// The problem of a scan made while paired is not the new attempt's. Whether the pairing really went is read from
    /// the state (`pairingChanged`), never assumed here.
    public mutating func forgotten() {
        scannedInThisStep = false
        forgottenInThisStep = true
    }

    /// `hasProblem` for `SetupFlow.pairStep` and `IssueKeys.pairingProblem`; `lastProblemSet` is
    /// `CompanionPairing.lastProblem != nil`. True for a problem of a scan made in this step, and for a pairing that
    /// was already held when the step opened.
    public func hasProblem(_ state: PairingState, lastProblemSet: Bool) -> Bool {
        (scannedInThisStep && lastProblemSet) || (state == .paired && !sawUnpaired)
    }

    /// What the step shows now: `SetupFlow.pairStep` with this step's own problem, except that REVOKED after the
    /// step's own Forget is a new attempt ("Scan the code").
    public func stepState(_ state: PairingState, lastProblemSet: Bool, deadline: Double?, now: Double) -> PairStepState {
        let problem = hasProblem(state, lastProblemSet: lastProblemSet)
        if forgottenInThisStep, state == .revoked, !problem { return .scan }
        return SetupFlow.pairStep(state, hasProblem: problem, deadline: deadline, now: now)
    }
}
