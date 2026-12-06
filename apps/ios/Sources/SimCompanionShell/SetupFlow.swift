// The shell's setup flow on the iPhone (D17-UI-PLAN.md section 8): Welcome, "Setup 1 of 2: Pair", "Setup 2 of 2: What
// your Android phone shares", Ready, then the shell's tabs. A stored pairing (PAIRED) skips setup. "Try the sample
// phone" leaves setup for the sample phone. Pairing itself is the development path's own (`LinkSessionModel.pair(with:)`,
// `cancelPairing()`), so its logged transitions are the same; this flow only follows the pairing state. A pairing that
// becomes PAIRED while Welcome (or the sample phone) is shown, for example one started on the development screen before
// the preview was opened, is remembered: "Set up" then goes straight to step 2, never to a pair step with nothing to do.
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
    /// Back from the pair step to Welcome.
    case back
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
        case (.back, .pair): next = .welcome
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
    /// the sample phone the state is only remembered for "Set up" (the user is not moved without a tap).
    public mutating func pairingChanged(_ state: PairingState) {
        paired = state == .paired
        switch step {
        case .pair where state == .paired: step = .share
        case .share where state != .paired, .ready where state != .paired: step = .pair
        default: break
        }
    }

    /// What the pair step shows for the current pairing state.
    /// - `hasProblem` is `PairStepScans.hasProblem(lastProblemSet:)`: a problem of a scan made in this pair step, never
    ///   a `CompanionPairing.lastProblem` left from before.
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

/// Which `CompanionPairing.lastProblem` belongs to the pair step now shown. `lastProblem` is cleared only by an accepted
/// scan (`CompanionPairing.scanned`); unpair and cancel keep it. So a problem from an earlier scan (made on the
/// development screen, or while paired before the pairing was forgotten) is still set when a new pair step opens, and
/// must not be shown as this step's failure. `CompanionPairing.scanned` sets or clears `lastProblem` synchronously, so
/// after a scan made in this step the flag describes that scan. Before one, the reason comes from the pairing state
/// alone (expired, pair again). `CompanionPairing` stays unchanged: the app keeps one value of this per pair step.
public struct PairStepScans: Equatable, Sendable {
    /// Whether a code was scanned in this pair step.
    public private(set) var scannedInThisStep = false

    /// A new pair step opened (setup step 1, "Pair now", "Pair again"): problems from before are not its own.
    public init() {}

    /// A code scanned in this step was handed to `LinkSessionModel.pair(with:)`.
    public mutating func scanned() { scannedInThisStep = true }

    /// `hasProblem` for `SetupFlow.pairStep` and `IssueKeys.pairingProblem`; `lastProblemSet` is
    /// `CompanionPairing.lastProblem != nil`.
    public func hasProblem(lastProblemSet: Bool) -> Bool { scannedInThisStep && lastProblemSet }
}
