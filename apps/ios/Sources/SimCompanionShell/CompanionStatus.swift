// The link banner and recovery view (D17-UI-PLAN.md section 8, "Link banner and recovery"; COPY-RULES.md sections 4
// and 7). One state at a time, each with a symbol, a word and at most one action. It is computed from what the app
// can really observe: this iPhone's Bluetooth authorization (`CBManager.authorization`, a class property), the stored
// pairing's state, whether the LK1 session runs on this iPhone, the LK1 link state and `CommandClient.connected`.
// Nothing is guessed:
// - No Bluetooth power state: whether Bluetooth is off on this iPhone is not observable without a change to the link
//   code (`SharedCentral`), which is deferred (U14). "Can't reach your Android phone" lists it as a thing to check.
// - No distance from signal strength ("getting far away" is not offered).
// - A READY link without the command session (an agreed protocol minor too old for commands, or a session that is not
//   the stored pairing's) reached the Android phone: it is never "Looking" or "Can't reach" with the reach checklist.
// - A stopped session (Stop on the development screens, or a launch that did not start it) looks for nothing: it is
//   "Link stopped on this iPhone", never "Looking" or "Can't reach", and no timer runs (U7 review R1).
//
// "Looking for your Android phone" turns into "Can't reach your Android phone" when the iPhone has looked for 60 s or
// more. The looking window starts when looking starts: at launch, or at the first reduce that looks after a state that
// did not look (the link dropped from "Linked" or from a READY link without commands, pairing ended, Bluetooth was
// allowed, a revoke). The app reduces on every input change, so a drop after a long quiet linked period counts from the
// drop, not from the last reduce while linked. The clock is injected (monotonic milliseconds), so the threshold is
// tested on Linux. A reducer made after launch (the shell opens from the development screens) starts its first window
// at `firstWindowStart`: the launch when the session has not been READY since it started, else the moment it is made.

import SimCompanionProtocol

/// This iPhone's Bluetooth authorization for the app, as `CBManagerAuthorization` reports it. There is no power state.
public enum BluetoothAccess: String, Sendable, CaseIterable {
    case notDetermined
    case restricted
    case denied
    case allowed
}

/// The one action a recovery state offers.
public enum RecoveryAction: String, Sendable, CaseIterable {
    /// Opens this app's page in iOS Settings (`UIApplication.openSettingsURLString`).
    case openSettings
    /// Opens the pair step (scan the Android phone's pairing code).
    case pairNow
    /// The same as `pairNow`, for a pairing that existed and can no longer be used.
    case pairAgain

    public var label: ShellKey {
        switch self {
        case .openSettings: return .actionOpenSettings
        case .pairNow: return .actionPairNow
        case .pairAgain: return .actionPairAgain
        }
    }
}

/// What the observable link inputs are now. (Not `Sendable`: `PairingState` is not.)
public struct LinkInputs: Equatable {
    public var bluetooth: BluetoothAccess
    public var link: LinkState
    public var pairing: PairingState
    /// `CommandClient.connected`.
    public var commandsConnected: Bool
    /// Whether the LK1 session runs on this iPhone (`LinkSessionModel.running`): false after Stop on the development
    /// screens, or when a launch did not start it. A stopped session looks for nothing.
    public var sessionRunning: Bool

    public init(bluetooth: BluetoothAccess, link: LinkState, pairing: PairingState, commandsConnected: Bool,
                sessionRunning: Bool) {
        self.bluetooth = bluetooth
        self.link = link
        self.pairing = pairing
        self.commandsConnected = commandsConnected
        self.sessionRunning = sessionRunning
    }
}

public enum CompanionStatus: String, Sendable, CaseIterable {
    /// Bluetooth is denied or restricted for the app: Open Settings.
    case bluetoothNotAllowed
    /// No pairing, or the last pairing attempt ran out: Pair now.
    case notPaired
    /// A scanned pairing code is being confirmed (the pair step shows the seconds left and Cancel).
    case pairing
    /// This iPhone's pairing was forgotten or can no longer be read (REVOKED, REPAIR_REQUIRED): Pair again.
    case pairAgain
    /// The link reports that the Android phone revoked this pairing (LK1 REVOKED): Pair again.
    case unpairedOnAndroid
    /// `LinkBadge.linked`.
    case linked
    /// The link is READY but the command session is not up (`CommandClient.connected` false): the Android phone was
    /// reached, so neither "Looking" nor the reach checklist applies, and no timer runs. The cause is not observable
    /// from here (`CommandClient` keeps the agreed minor private): most likely SIM Companion on the Android phone is too
    /// old for commands (`CommandIssue.protocolTooOld`), so the detail says "may be". No action: nothing on this iPhone
    /// fixes it.
    case linkNotUsable
    /// Paired, but the LK1 session is stopped on this iPhone (`LinkSessionModel.running` false): nothing is looking for
    /// the Android phone, so neither "Looking" nor the reach checklist applies, and no timer runs. The shell has no
    /// Start of its own yet: the development screens start it (`developmentScreensNote`).
    case linkStopped
    /// The link went quiet (DEGRADED) or is being re-established (RECONNECTING), within the looking window.
    case reconnecting
    /// Paired, not linked, looking for less than 60 s.
    case looking
    /// Paired, not linked, looking for 60 s or more. Shows the checklist.
    case cannotReach

    public var word: ShellKey {
        switch self {
        case .bluetoothNotAllowed: return .recoveryBluetoothNotAllowed
        case .notPaired: return .statusNotPaired
        case .pairing: return .recoveryPairing
        case .pairAgain: return .recoveryPairAgain
        case .unpairedOnAndroid: return .recoveryUnpairedOnAndroid
        case .linked: return .statusLinked
        case .linkNotUsable: return .recoveryLinkNotUsable
        case .linkStopped: return .recoveryLinkStopped
        case .reconnecting: return .recoveryReconnecting
        case .looking: return .recoveryLooking
        case .cannotReach: return .recoveryCannotReach
        }
    }

    /// One sentence under the word, if any.
    public var detail: ShellKey? {
        switch self {
        case .bluetoothNotAllowed: return .recoveryBluetoothNotAllowedDetail
        case .notPaired: return .recoveryNotPairedDetail
        case .pairing: return nil
        case .pairAgain: return .recoveryPairAgainDetail
        case .unpairedOnAndroid: return .recoveryUnpairedOnAndroidDetail
        case .linked: return .statusLinkedDetail
        case .linkNotUsable: return .recoveryLinkNotUsableDetail
        case .linkStopped: return .recoveryLinkStoppedDetail
        case .reconnecting: return nil
        case .looking: return nil
        case .cannotReach: return .recoveryCannotReachDetail
        }
    }

    /// The checklist "Can't reach your Android phone" shows: nearby; Bluetooth on on both phones; the app running there.
    public var tips: [ShellKey] {
        self == .cannotReach ? [.recoveryTipNearby, .recoveryTipBluetooth, .recoveryTipRunning] : []
    }

    public var action: RecoveryAction? {
        switch self {
        case .bluetoothNotAllowed: return .openSettings
        case .notPaired: return .pairNow
        case .pairAgain, .unpairedOnAndroid: return .pairAgain
        case .pairing, .linked, .linkNotUsable, .linkStopped, .reconnecting, .looking, .cannotReach: return nil
        }
    }

    /// The shell has no Start of its own yet, so the development screens start a stopped link. The link banner and
    /// the recovery view then show this note and one "Development screens" button (debug builds only, like every entry
    /// to the shell), so the stopped state never leaves the user without a way on (U7 review R5). The pairing states
    /// open the shell's own pair step (U8, `action`). Nil for the states the shell handles itself or that have nothing
    /// to do on this iPhone.
    public var developmentScreensNote: ShellKey? {
        switch self {
        case .linkStopped: return .recoveryStartOnDevelopmentScreens
        case .bluetoothNotAllowed, .notPaired, .pairing, .pairAgain, .unpairedOnAndroid, .linked, .linkNotUsable,
             .reconnecting, .looking, .cannotReach:
            return nil
        }
    }

    public var tone: StatusTone {
        switch self {
        case .linked: return .success
        case .pairing, .looking, .reconnecting: return .info
        case .notPaired, .linkStopped: return .neutral
        case .bluetoothNotAllowed, .pairAgain, .unpairedOnAndroid, .linkNotUsable: return .warning
        case .cannotReach: return .danger
        }
    }

    /// SF Symbol name.
    public var symbol: String {
        switch self {
        case .bluetoothNotAllowed: return "hand.raised.fill"
        case .notPaired, .pairAgain: return "qrcode.viewfinder"
        case .pairing: return "hourglass"
        case .unpairedOnAndroid: return "xmark.circle.fill"
        case .linked: return "link"
        case .linkNotUsable: return "exclamationmark.circle"
        case .linkStopped: return "pause.circle"
        case .reconnecting: return "arrow.triangle.2.circlepath"
        case .looking: return "magnifyingglass"
        case .cannotReach: return "exclamationmark.triangle.fill"
        }
    }

    /// The banner is shown whenever the status is not `linked` (the shell root, setup and Settings).
    public var showsBanner: Bool { self != .linked }

    /// Statuses of a paired iPhone that is looking for its Android phone: the looking window runs. Leaving any other
    /// status for one of these starts a new window.
    var isLooking: Bool {
        switch self {
        case .reconnecting, .looking, .cannotReach: return true
        default: return false
        }
    }
}

/// The status reducer with an injected monotonic clock (milliseconds).
public struct CompanionStatusReducer: Sendable {
    /// How long the iPhone looks before it says it can't reach the Android phone.
    public static let cannotReachAfterMs: Int64 = 60_000

    /// When the current looking window started: launch, or the first reduce that looked after a status that did not
    /// look (the moment the link dropped, pairing ended or Bluetooth was allowed).
    public private(set) var lookingSinceMs: Int64
    /// The status of the last `reduce`, nil before the first.
    public private(set) var status: CompanionStatus?

    public init(launchedAtMs: Int64) {
        lookingSinceMs = launchedAtMs
    }

    /// Where the first looking window starts for a reducer made after launch (the product shell opens from the
    /// development screens, maybe long after launch; U7 review R3). Without a READY since the session started
    /// (`readySinceSessionStart` false), the iPhone has looked since launch as far as the app can tell, so the window
    /// starts at the launch (`launchedAtMs`). After a READY the moment that link dropped was not seen, so the window
    /// starts now: "Looking" for up to 60 s, never "Can't reach" for a drop that may be seconds old. Without a launch
    /// time it starts now as well. A session started after launch (Start on the development screens, or after the first
    /// unlock) that has not been READY yet also counts from the launch: the app cannot see when it started.
    public static func firstWindowStart(launchedAtMs: Int64?, nowMs: Int64, readySinceSessionStart: Bool) -> Int64 {
        guard let launchedAtMs, !readySinceSessionStart else { return nowMs }
        return min(launchedAtMs, nowMs)
    }

    public mutating func reduce(_ inputs: LinkInputs, nowMs: Int64) -> CompanionStatus {
        let next: CompanionStatus
        if inputs.bluetooth == .denied || inputs.bluetooth == .restricted {
            next = .bluetoothNotAllowed
        } else {
            switch inputs.pairing {
            case .unpaired, .expiredPairingAttempt: next = .notPaired
            case .pendingLocalConsent: next = .pairing
            case .revoked, .repairRequired: next = .pairAgain
            case .paired:
                if LinkBadge.of(link: inputs.link, pairing: inputs.pairing, commandsConnected: inputs.commandsConnected) == .linked {
                    next = .linked
                } else if inputs.link == .revoked {
                    next = .unpairedOnAndroid
                } else if !inputs.sessionRunning {
                    // Stopped on this iPhone: nothing looks (no checklist, no timer). A new Start opens a new window.
                    next = .linkStopped
                } else if inputs.link == .ready {
                    // READY without the command session: the Android phone was reached (not "Linked", not looking).
                    next = .linkNotUsable
                } else {
                    // Starts looking after a status that did not look: the link dropped (from "Linked" or a READY link
                    // without commands), pairing ended, Bluetooth was allowed, a revoke. Counted from this reduce, which
                    // the app runs on the input change itself.
                    if let previous = status, !previous.isLooking { lookingSinceMs = nowMs }
                    if nowMs - lookingSinceMs >= Self.cannotReachAfterMs {
                        next = .cannotReach
                    } else if inputs.link == .degraded || inputs.link == .reconnecting {
                        next = .reconnecting
                    } else {
                        next = .looking
                    }
                }
            }
        }
        status = next
        return next
    }

    /// When the status changes by itself if nothing else changes (looking or reconnecting turn into "Can't reach"):
    /// the app schedules a redraw for it. Nil when no change is due.
    public func nextChangeMs() -> Int64? {
        switch status {
        case .looking?, .reconnecting?: return lookingSinceMs + Self.cannotReachAfterMs
        default: return nil
        }
    }
}
