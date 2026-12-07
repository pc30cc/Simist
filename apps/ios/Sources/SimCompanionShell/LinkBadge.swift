// The link pill on the Android phone card (Ready, Settings) (D17-UI-PLAN.md section 4, rule 2; COPY-RULES.md section
// 4). "Linked" means one thing only: the command client is connected, which `CommandClient` sets only for an
// authenticated session of the stored pairing that agreed protocol minor 1 or later (`CommandClient.sessionReady`,
// `LinkSessionModel.ready`: commands only when the active keyring is the stored pairing's). A READY link without it
// (an unauthenticated debug session, a pairing session, debug fixture keys) is not "Linked", and neither is a link
// that went quiet (DEGRADED) or lost (RECONNECTING): `CompanionStatus` names those.
//
// The word "encrypted" is not used (RA-001; owner question): the detail line says "Using your saved pairing".
//
// The sample phone has its own pill, "Sample phone", with no detail line: it says nothing about the real link or the
// saved pairing, which it cannot see (it has no command path), and it is never "Linked" (review U3-R3).

import SimCompanionProtocol

/// A pill's colour role. Always shown with a symbol and a word, never colour alone (spec §21).
public enum StatusTone: String, Sendable, CaseIterable {
    case success, info, warning, danger, neutral
}

public enum LinkBadge: String, Sendable, CaseIterable {
    case linked
    case notLinked
    case notPaired
    /// The sample phone (`DemoShellSource`); never returned by `of`.
    case sample

    /// `commandsConnected` is `CommandClient.connected`, read while observing `LinkSessionModel.commandsVersion`.
    public static func of(link: LinkState, pairing: PairingState, commandsConnected: Bool) -> LinkBadge {
        if commandsConnected && link == .ready && pairing == .paired { return .linked }
        return pairing == .paired ? .notLinked : .notPaired
    }

    public var word: ShellKey {
        switch self {
        case .linked: return .statusLinked
        case .notLinked: return .statusNotLinked
        case .notPaired: return .statusNotPaired
        case .sample: return .statusSample
        }
    }

    /// The line under the word: only "Linked" has one ("Using your saved pairing").
    public var detail: ShellKey? { self == .linked ? .statusLinkedDetail : nil }

    public var tone: StatusTone {
        switch self {
        case .linked: return .success
        case .notLinked: return .warning
        case .notPaired: return .neutral
        case .sample: return .info
        }
    }

    /// SF Symbol name.
    public var symbol: String {
        switch self {
        case .linked: return "link"
        case .notLinked: return "exclamationmark.circle.fill"
        case .notPaired: return "qrcode.viewfinder"
        case .sample: return "theatermasks"
        }
    }
}
