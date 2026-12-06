// The connection check of Help (D17-UI-PLAN.md section 8, "Help"; step U10): the link status, the last round trip
// while linked and in front, what the Android phone shares, and the one next step. Built from what the app can
// observe (`CompanionStatus`, `LinkBadge`, `FeatureContext`, `LinkSessionModel.lastRttMs`), nothing guessed:
// - The round trip is shown only while the status is "Linked": the development session measures it with its Ping
//   while READY and in front; a value left from an earlier link would say nothing about now.
// - The next step is the status's own action where it has one (Open Settings, Pair now, Pair again), the development
//   screens for a link stopped on this iPhone (debug builds), or one sentence. A READY link without the command session
//   only says to check the version on the Android phone ("may be too old": the cause is not observable here).
// - "Nothing to do" only when linked and nothing in the share list is "Not shared". Linked with a status that shares
//   none of it (today's phones send features=[]) says so and points to SIM Companion on the Android phone; linked with
//   some parts not shared points to the reason each of them shows (U10 review R1).
// - The sample phone has no link status: its check says so and points to Exit.

/// The one next step of the connection check.
public enum ConnectionNextStep: Equatable, Sendable {
    /// The status's own action (its button).
    case action(RecoveryAction)
    /// The link is started on the development screens for now (debug builds offer the button), with this note.
    case developmentScreens(ShellKey)
    /// A sentence, no button.
    case note(ShellKey)
}

/// One feature and what it shows now.
public struct FeatureLine: Equatable, Sendable {
    public let feature: ShellFeature
    public let availability: FeatureAvailability

    public init(feature: ShellFeature, availability: FeatureAvailability) {
        self.feature = feature
        self.availability = availability
    }
}

public struct ConnectionCheck: Equatable, Sendable {
    /// The live link status; nil for the sample phone.
    public let status: CompanionStatus?
    /// The link pill (the sample phone's own pill for the sample phone).
    public let badge: LinkBadge
    /// The last round trip in whole milliseconds; nil unless "Linked" with a measured value.
    public let roundTripMs: Int?
    /// What the Android phone shares: the Ready list (`ShellFeature.readyList`), in order.
    public let features: [FeatureLine]
    public let next: ConnectionNextStep

    public static func of(status: CompanionStatus?, badge: LinkBadge, context: FeatureContext,
                          roundTripMs: Double?) -> ConnectionCheck {
        let linked = status == .linked && badge == .linked
        let rtt: Int? = linked ? roundTripMs.flatMap { $0.isFinite && $0 >= 0 ? Int($0.rounded()) : nil } : nil
        let features = ShellFeature.readyList.map { FeatureLine(feature: $0, availability: $0.availability(context)) }
        return ConnectionCheck(status: status, badge: badge, roundTripMs: rtt, features: features,
                               next: nextStep(status: status, context: context, features: features))
    }

    static func nextStep(status: CompanionStatus?, context: FeatureContext, features: [FeatureLine]) -> ConnectionNextStep {
        guard let status else { return .note(.helpNextSample) }
        if let action = status.action { return .action(action) }
        if let note = status.developmentScreensNote { return .developmentScreens(note) }
        switch status {
        case .linked:
            if case .live(_, .none) = context { return .note(.helpNextWaitStatus) }
            // "Not yet" parts (USSD codes, call audio) are not the Android phone's to share: only "Not shared" counts.
            guard features.contains(where: { $0.availability == .notShared }) else { return .note(.helpNextNone) }
            let sharesSome = features.contains { $0.availability == .inTesting }
            return .note(sharesSome ? .helpNextAllowSome : .helpNextAllowAll)
        case .pairing: return .note(.pairWaitingDetail)
        case .linkNotUsable: return .note(.helpNextUpdate)
        case .reconnecting, .looking: return .note(.helpNextWaitLooking)
        case .cannotReach: return .note(.helpNextChecklist)
        case .bluetoothNotAllowed, .notPaired, .pairAgain, .unpairedOnAndroid, .linkStopped:
            // Each has an action or a development-screens note above; kept for an exhaustive switch.
            return .note(.helpNextWaitLooking)
        }
    }
}
