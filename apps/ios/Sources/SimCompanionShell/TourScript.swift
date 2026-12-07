// The guided tour (D17-UI-PLAN.md section 8, "Guided tour"): ten steps over the shell's tabs, the keypad button, the
// link banner, the Android phone card, copied data and help, with Skip / Next / Done. The UI (U10) draws a spotlight
// over each step's anchor, or a paged sheet that moves focus when VoiceOver is running; with Reduce Motion it
// cross-fades. It is offered after Ready and in Help; the app remembers in memory, for the process, that it was seen
// (nothing is stored; review SEC-R2-2).
//
// The text claims nothing unverified (spec §21): calls go out on the Android phone's SIM and you talk on the Android
// phone; every step about calls, call history, contacts or texts says it is in testing (COPY-RULES.md sections 3 and
// 5; review U3-R2); copies stay in this app's memory, but message notifications stay on the iPhone after the app
// closes (LocalNotifier shows the text), and the copied-data step says so (review U4-R3); while one of main's D22
// switches keeps copies in the Phone app or the Contacts app, that step's text says "apart from what you turned on"
// (`TourScript.body`, review SEC-R2-1). Every text is a Shell table key.

/// The shell's tabs, in order.
public enum ShellTab: String, Sendable, CaseIterable {
    case calls
    case contacts
    case messages
    case settings

    public var title: ShellKey {
        switch self {
        case .calls: return .tabCalls
        case .contacts: return .tabContacts
        case .messages: return .tabMessages
        case .settings: return .tabSettings
        }
    }

    /// SF Symbol name.
    public var symbol: String {
        switch self {
        case .calls: return "phone.fill"
        case .contacts: return "person.2.fill"
        case .messages: return "message.fill"
        case .settings: return "gearshape.fill"
        }
    }

    /// The round keypad button floats in these tabs.
    public var showsKeypadButton: Bool { self == .calls || self == .contacts }
}

/// What a tour step points at.
public enum TourAnchor: String, Sendable, CaseIterable {
    case callsTab
    case keypadButton
    case contactsTab
    case messagesTab
    case linkBanner
    case settingsTab
    case androidPhoneCard
    case copiedData
    case help

    /// Shown only in some states (the link banner only while not linked): the step is then a centred card.
    public var mayBeHidden: Bool { self == .linkBanner }
}

public struct TourStep: Equatable, Sendable, Identifiable {
    /// Nil: no spotlight (the opening card).
    public let anchor: TourAnchor?
    /// The tab the shell shows for this step.
    public let tab: ShellTab
    public let title: ShellKey
    public let body: ShellKey

    public var id: String { title.rawValue }
}

public enum TourScript {
    public static let steps: [TourStep] = [
        TourStep(anchor: nil, tab: .calls, title: .tourWelcomeTitle, body: .tourWelcomeBody),
        TourStep(anchor: .callsTab, tab: .calls, title: .tourCallsTitle, body: .tourCallsBody),
        TourStep(anchor: .keypadButton, tab: .calls, title: .tourKeypadTitle, body: .tourKeypadBody),
        TourStep(anchor: .contactsTab, tab: .contacts, title: .tourContactsTitle, body: .tourContactsBody),
        TourStep(anchor: .messagesTab, tab: .messages, title: .tourMessagesTitle, body: .tourMessagesBody),
        TourStep(anchor: .linkBanner, tab: .messages, title: .tourLinkBannerTitle, body: .tourLinkBannerBody),
        TourStep(anchor: .settingsTab, tab: .settings, title: .tourSettingsTitle, body: .tourSettingsBody),
        TourStep(anchor: .androidPhoneCard, tab: .settings, title: .tourAndroidPhoneTitle, body: .tourAndroidPhoneBody),
        TourStep(anchor: .copiedData, tab: .settings, title: .tourCopiedDataTitle, body: .tourCopiedDataBody),
        TourStep(anchor: .help, tab: .settings, title: .tourHelpTitle, body: .tourHelpBody),
    ]

    /// The buttons and the progress line ("Step 3 of 10").
    public static let skip: ShellKey = .tourSkip
    public static let next: ShellKey = .tourNext
    public static let done: ShellKey = .tourDone
    public static let progress: ShellKey = .tourProgress

    /// The text the tour shows for [step]: the copied-data step's says "apart from what you turned on" while one of
    /// main's D22 switches keeps copies in the Phone app or the Contacts app (`CopiesOutsideApp`, review SEC-R2-1).
    public static func body(_ step: TourStep, outside: CopiesOutsideApp) -> ShellKey {
        step.body == .tourCopiedDataBody ? outside.tourCopiedDataBody : step.body
    }

    /// Every key the tour shows.
    public static var keys: [ShellKey] {
        steps.flatMap { [$0.title, $0.body] } + [.tourCopiedDataBodyOutside, skip, next, done, progress]
    }
}

/// Where the tour is.
public struct TourProgress: Equatable, Sendable {
    /// Nil once the tour is over (Done or Skip).
    public private(set) var index: Int?

    public init() {
        index = TourScript.steps.isEmpty ? nil : 0
    }

    public var step: TourStep? { index.map { TourScript.steps[$0] } }
    public var isLast: Bool { index == TourScript.steps.count - 1 }
    /// "Step n of m" arguments.
    public var position: (number: Int, of: Int)? { index.map { ($0 + 1, TourScript.steps.count) } }
    /// The forward button: Next, or Done on the last step.
    public var forward: ShellKey? { index == nil ? nil : (isLast ? TourScript.done : TourScript.next) }

    /// Next, or Done on the last step.
    public mutating func advance() {
        guard let i = index else { return }
        index = i + 1 < TourScript.steps.count ? i + 1 : nil
    }

    public mutating func skip() { index = nil }

    /// Back to the previous step (VoiceOver's paged sheet can page back); stays on the first.
    public mutating func back() {
        guard let i = index else { return }
        index = max(0, i - 1)
    }
}
