// The shell's own localized text for the reasons the core reports (D17-UI-PLAN.md section 8; COPY-RULES.md section
// 2: the English text of `CompanionPairing.lastProblem`, `CommandIssue` or a log line is never shown). Each mapping is
// an exhaustive switch, so a new case in the core does not compile until it has a key here.
// - `CommandIssue` keeps its en/fa table in Swift for the development screens (CommandIssue.swift, unchanged).
// - `DeliveryStatus.key` names the development table's `messages.status.*`; the shell uses its own `delivery.*` keys.
// - Pairing: the pair step's failure comes from the pairing state and from whether `lastProblem` is set after a scan
//   made in that pair step (`PairStepScans`; a `lastProblem` left from an earlier scan is not this step's), never from
//   its English text: a problem while paired is "already paired" (scanned again without unpairing, or a step opened
//   while the pairing was still held), any other problem is "not accepted" (a code that was rejected).

import SimCompanionCommands
import SimCompanionPhone
import SimCompanionProtocol

/// Why the pair step stopped, with one localized reason and one action.
public enum PairingProblem: String, Sendable, CaseIterable {
    /// The scanned code ran out (2 minutes): show a new code on the Android phone.
    case expired
    /// The scanned code was not accepted: scan a new code.
    case notAccepted
    /// This iPhone is already paired: forget that pairing first.
    case alreadyPaired
    /// The pairing was forgotten or can no longer be read (REVOKED, REPAIR_REQUIRED): pair again.
    case pairAgain

    public var reason: ShellKey {
        switch self {
        case .expired: return .pairingProblemExpired
        case .notAccepted: return .pairingProblemNotAccepted
        case .alreadyPaired: return .pairingProblemAlreadyPaired
        case .pairAgain: return .pairingProblemPairAgain
        }
    }

    public var action: PairingProblemAction {
        switch self {
        case .expired: return .scanNewCode
        case .notAccepted: return .scanNewCode
        case .alreadyPaired: return .forgetPairing
        case .pairAgain: return .pairAgain
        }
    }
}

public enum PairingProblemAction: String, Sendable, CaseIterable {
    /// Scan again (after a new code is shown on the Android phone).
    case scanNewCode
    /// Settings, Android phone: "Forget this phone".
    case forgetPairing
    /// Start pairing again.
    case pairAgain

    public var label: ShellKey {
        switch self {
        case .scanNewCode: return .actionScanNewCode
        case .forgetPairing: return .actionForgetPairing
        case .pairAgain: return .actionPairAgain
        }
    }
}

public enum IssueKeys {
    /// The shell's key for a command issue.
    public static func key(_ issue: CommandIssue) -> ShellKey {
        switch issue {
        case .notConnected: return .issueNotConnected
        case .protocolTooOld: return .issueProtocolTooOld
        case .featureNotServed: return .issueFeatureNotServed
        case .invalidNumber: return .issueInvalidNumber
        case .serviceCodeRefused: return .issueServiceCodeRefused
        case .invalidDigit: return .issueInvalidDigit
        case .callNotFound: return .issueCallNotFound
        case .actionNotOffered: return .issueActionNotOffered
        case .emergencyNumberRefused: return .issueEmergencyNumberRefused
        case .roleNotHeld: return .issueRoleNotHeld
        case .permissionMissing: return .issuePermissionMissing
        case .simUnavailable: return .issueSimUnavailable
        case .consentRequired: return .issueConsentRequired
        case .commandExpired: return .issueCommandExpired
        case .operationConflict: return .issueOperationConflict
        case .peerUnpaired: return .issuePeerUnpaired
        case .noService: return .issueNoService
        case .carrierRejected: return .issueCarrierRejected
        case .busy: return .issueBusy
        case .invalidTarget: return .issueInvalidTarget
        case .unsupported: return .issueUnsupported
        case .gatewayStorageUnavailable: return .issueGatewayStorageUnavailable
        case .outcomeUnknown: return .issueOutcomeUnknown
        case .noAnswer: return .issueNoAnswer
        case .failed: return .issueFailed
        }
    }

    /// The shell's key for a message's delivery status (shown with `deliverySymbol`; its issue, if any, under it).
    public static func key(_ status: DeliveryStatus) -> ShellKey {
        switch status {
        case .sending: return .deliverySending
        case .accepted: return .deliveryAccepted
        case .submitted: return .deliverySubmitted
        case .sent: return .deliverySent
        case .delivered: return .deliveryDelivered
        case .partial: return .deliveryPartial
        case .failed: return .deliveryFailed
        case .notSent: return .deliveryNotSent
        case .unknown: return .deliveryUnknown
        case .box(let b):
            switch b {
            case .sent: return .deliverySent
            case .failed: return .deliveryFailed
            case .outbox, .queued: return .deliveryQueued
            case .draft: return .deliveryDraft
            case .inbox, .unspecified, .UNRECOGNIZED: return .deliveryOther
            }
        case .received: return .deliveryReceived
        }
    }

    /// SF Symbol name for a delivery status: a symbol and a word, never colour alone. An unknown outcome has its own
    /// symbol and is never drawn like "sent"; a missing delivery report is not a failure (spec §17).
    public static func deliverySymbol(_ status: DeliveryStatus) -> String {
        switch status {
        case .sending, .accepted, .submitted: return "clock"
        case .sent: return "checkmark"
        case .delivered: return "checkmark.circle"
        case .partial: return "exclamationmark.circle"
        case .failed, .notSent: return "xmark.circle"
        case .unknown: return "questionmark.circle"
        case .box(let b):
            switch b {
            case .sent: return "checkmark"
            case .failed: return "xmark.circle"
            case .outbox, .queued: return "clock"
            case .draft: return "square.and.pencil"
            case .inbox, .unspecified, .UNRECOGNIZED: return "envelope"
            }
        case .received: return "envelope"
        }
    }

    /// The pair step's failure, if any. `hasProblem` is `PairStepScans.hasProblem(_:lastProblemSet:)`: a
    /// `CompanionPairing.lastProblem` set by a scan made in this pair step (never one left from before), or a pairing
    /// already held when the step opened.
    public static func pairingProblem(_ state: PairingState, hasProblem: Bool) -> PairingProblem? {
        if hasProblem { return state == .paired ? .alreadyPaired : .notAccepted }
        switch state {
        case .expiredPairingAttempt: return .expired
        case .repairRequired, .revoked: return .pairAgain
        case .unpaired, .pendingLocalConsent, .paired: return nil
        }
    }
}
