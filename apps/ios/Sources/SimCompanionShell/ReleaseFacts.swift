// "What works today" (Welcome and Ready; D17-UI-PLAN.md section 7, COPY-RULES.md section 3). A static table, pinned
// by tests: it changes only together with the gates (docs/GATES.md), in the same commit as its tests.
//
// - G1 passed for pairing and the link with the apps open on both phones: "Works".
// - The link with an app in the background, the screen locked or after a restart is G2-LIFECYCLE, which is BLOCKED: the
//   owner's B9 and B13 runs (evidence/EV-B04-BG-3.json, EV-B04-BG-4.json) are PARTIAL and met B9's conditions over two
//   runs, not one, so a combined re-run comes next: "In testing".
// - Messages, call history, contacts, placing, answering and ending calls: G2-CONTROL is not decided. SIM-CONTROL-1 ran
//   SMS and call commands from the development screens in one configuration only, without a clean outgoing call, and
//   the product screens have not run on a phone: "In testing".
// - Call audio on this iPhone (G2-MEDIA is open) and USSD codes (the Android phone never offers them today): "Not yet".

public enum ReleaseStatus: String, Sendable, CaseIterable {
    case works
    case inTesting
    case notYet

    public var pill: ShellKey {
        switch self {
        case .works: return .pillWorks
        case .inTesting: return .pillInTesting
        case .notYet: return .pillNotYet
        }
    }

    public var tone: StatusTone {
        switch self {
        case .works: return .success
        case .inTesting: return .info
        case .notYet: return .warning
        }
    }
}

public enum ReleaseItem: String, Sendable, CaseIterable {
    case linkWhileOpen
    case linkInBackground
    case messagesHistoryContacts
    case calls
    case callAudioOnIPhone
    case ussdCodes
}

public struct ReleaseFact: Equatable, Sendable {
    public let item: ReleaseItem
    public let status: ReleaseStatus
    public let title: ShellKey
    /// A short "for now" sentence; every "Not yet" has one (COPY-RULES.md section 3).
    public let note: ShellKey?
}

public enum ReleaseFacts {
    /// The table, in display order.
    public static let today: [ReleaseFact] = [
        ReleaseFact(item: .linkWhileOpen, status: .works, title: .whatWorksLinkWhileOpen, note: nil),
        ReleaseFact(item: .linkInBackground, status: .inTesting, title: .whatWorksLinkInBackground, note: nil),
        ReleaseFact(item: .messagesHistoryContacts, status: .inTesting, title: .whatWorksMessagesHistoryContacts, note: nil),
        ReleaseFact(item: .calls, status: .inTesting, title: .whatWorksCalls, note: .whatWorksCallsNote),
        ReleaseFact(item: .callAudioOnIPhone, status: .notYet, title: .whatWorksCallAudio, note: .whatWorksCallAudioNote),
        ReleaseFact(item: .ussdCodes, status: .notYet, title: .whatWorksUssdCodes, note: .whatWorksUssdCodesNote),
    ]

    public static func status(of item: ReleaseItem) -> ReleaseStatus? {
        today.first { $0.item == item }?.status
    }
}
