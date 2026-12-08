// Settings of the iPhone shell (D17-UI-PLAN.md section 8, "Settings" and its pages; step U10): which rows the Settings
// page lists, in which order, with which title, symbol and tile; the notification state the General page shows; the
// four languages the app ships (owner decision D34), named in their own language.
//
// - The Android phone card is at the top of Settings and opens "Your Android phone"; the rows follow: SIM cards,
//   Copied data, General, the sample phone (live shell only: the sample phone's own banner has Exit) or, in the sample
//   phone, "Show a sample call" (its in-app call preview, U11), Guided tour, Help, About, and Developer (debug builds
//   only; the view passes whether it is one).
// - Only three "Not yet" rows are shown (`ShellFeature.settingsNotYet`): call audio on this iPhone, choosing what to
//   copy, private message previews. Left-out features have no row and no text (D17-UI-PLAN.md section 10).
// - Language is chosen in iOS Settings (the app's own page lists the four localizations, D34); the shell never overrides
//   it in the app.
// - General also holds "Names from Contacts" (`ContactNamesSetting`, live phone only): names from this iPhone's own
//   Contacts for numbers the Android phone's contacts do not name (spec §18), off until the person turns it on.

import SimCompanionPhone

/// A page or action of Settings.
public enum SettingsPage: String, Hashable, Sendable, CaseIterable {
    /// The card at the top: link pill, battery, carrier; opens the Android phone page.
    case androidPhone
    case simCards
    case copiedData
    case general
    /// Opens the sample phone (live shell only).
    case samplePhone
    /// Shows the in-app sample call preview (sample phone only; `DemoCallPreview`, U11).
    case sampleCall
    /// Starts the guided tour.
    case tour
    case help
    case about
    /// The legal notices: the third-party parts' notices and licence terms (from Help and About).
    case licences
    /// Back to the development screens (debug builds only).
    case developer

    public var title: ShellKey {
        switch self {
        case .androidPhone: return .readyAndroidPhone
        case .simCards: return .readySims
        case .copiedData: return .settingsCopiedData
        case .general: return .settingsGeneral
        case .samplePhone: return .actionTrySample
        case .sampleCall: return .sampleCallOpen
        case .tour: return .settingsTour
        case .help: return .settingsHelp
        case .about: return .settingsAbout
        case .licences: return .aboutLicences
        case .developer: return .developerScreens
        }
    }

    /// The line under a row's title, if any.
    public var detail: ShellKey? {
        switch self {
        case .general: return .settingsGeneralDetail
        case .help: return .settingsHelpDetail
        case .developer: return .developerScreensDetail
        case .sampleCall: return .sampleCallOpenDetail
        case .androidPhone, .simCards, .copiedData, .samplePhone, .tour, .about, .licences: return nil
        }
    }

    /// SF Symbol name of the row's icon tile (the Android phone is `smartphone`, never an iPhone glyph).
    public var symbol: String {
        switch self {
        case .androidPhone: return "smartphone"
        case .simCards: return "simcard"
        case .copiedData: return "tray.full"
        case .general: return "gearshape"
        case .samplePhone: return "theatermasks.fill"
        case .sampleCall: return "phone.circle.fill"
        case .tour: return "map"
        case .help: return "questionmark.circle.fill"
        case .about: return "info.circle"
        case .licences: return "doc.text"
        case .developer: return "hammer.fill"
        }
    }

    /// The icon tile's colour (`ShellTokens.Tile`).
    public var tile: ShellColor {
        switch self {
        case .androidPhone: return ShellTokens.Tile.calls
        case .simCards: return ShellTokens.Tile.sim
        case .copiedData: return ShellTokens.Tile.messages
        case .general, .about, .licences, .developer: return ShellTokens.Tile.settings
        case .samplePhone, .sampleCall, .tour: return ShellTokens.Tile.privacy
        case .help: return ShellTokens.Tile.help
        }
    }

    /// A row that opens a page (pushed on the Settings tab's navigation stack); the others run an action.
    public var opensPage: Bool {
        switch self {
        case .androidPhone, .simCards, .copiedData, .general, .help, .about, .licences: return true
        case .samplePhone, .sampleCall, .tour, .developer: return false
        }
    }

    /// The rows under the Android phone card, in order. [sample]: the sample phone is shown (its banner has Exit; its
    /// call preview has a row of its own); [debug]: a debug build (only it has the development screens).
    public static func rows(sample: Bool, debug: Bool) -> [SettingsPage] {
        var rows: [SettingsPage] = [.simCards, .copiedData, .general]
        rows.append(sample ? .sampleCall : .samplePhone)
        rows += [.tour, .help, .about]
        if debug { rows.append(.developer) }
        return rows
    }
}

/// This app's notification permission, as the General page shows it (`UNAuthorizationStatus`).
public enum NotificationAccess: String, Sendable, CaseIterable {
    /// `.notDetermined`: iOS has not asked yet (Ready asks once).
    case notAsked
    /// `.authorized` (and `.ephemeral`).
    case allowed
    /// `.provisional`: delivered quietly to Notification Center.
    case quiet
    /// `.denied`.
    case off

    public var word: ShellKey {
        switch self {
        case .notAsked: return .generalNotificationsNotAsked
        case .allowed: return .generalNotificationsAllowed
        case .quiet: return .generalNotificationsQuiet
        case .off: return .generalNotificationsOff
        }
    }

    public var tone: StatusTone {
        switch self {
        case .allowed: return .success
        case .quiet, .notAsked: return .info
        case .off: return .warning
        }
    }
}

/// "Names from Contacts" on the General page (spec §18, `ContactNamesPolicy`): the switch for names from this iPhone's
/// own Contacts, off until the person turns it on (iOS asks for Contacts access then), and what stops or limits it.
/// Live phone only: the sample phone never reads this iPhone's contacts and shows no such card.
public struct ContactNamesSetting: Equatable, Sendable {
    public let isOn: Bool
    /// Why names cannot be read now, or what limits them; nil when there is nothing to say. Each is changed in this
    /// app's page of the Settings app (the page's "Open Settings").
    public let issue: ShellKey?

    public init(on: Bool, access: LocalContactsAccess) {
        isOn = on
        switch access {
        case _ where !on: issue = nil
        case .denied: issue = .generalContactNamesDenied
        case .restricted: issue = .generalContactNamesRestricted
        case .limited: issue = .generalContactNamesLimited
        case .allowed, .notAsked: issue = nil
        }
    }

    public var title: ShellKey { .generalContactNames }
    public var toggle: ShellKey { .generalContactNamesToggle }
    public var note: ShellKey { .generalContactNamesNote }
}

/// The four languages of the shell (owner decision D34: English, Arabic, Persian and Turkish; Simplified Chinese,
/// Bahasa Indonesia and Urdu were removed from D28's seven), named in their own language. The Arabic draft is Modern
/// Standard Arabic readable in Egypt.
public enum ShellLanguage: String, Sendable, CaseIterable {
    case en
    case ar
    case fa
    case tr

    /// The app's language from `Bundle.main.preferredLocalizations.first` (an lproj name); nil for anything else.
    public static func of(localization: String?) -> ShellLanguage? {
        guard let l = localization else { return nil }
        if let exact = ShellLanguage(rawValue: l) { return exact }
        // "ar_EG", "tr-TR", "fa-IR": the lproj name is the part the app ships.
        let normalized = l.replacingOccurrences(of: "_", with: "-")
        return allCases.first { normalized == $0.rawValue || normalized.hasPrefix($0.rawValue + "-") }
    }

    /// The language's own name (shown as written, never translated), as the Settings app the General row opens names the
    /// app's lproj folder: plain "العربية" for `ar.lproj`, with no region the app does not ship (review L10N-7; the
    /// gateway's per-app language is ar-EG and its system page says so itself).
    public var endonym: String {
        switch self {
        case .en: return "English"
        case .ar: return "العربية"
        case .fa: return "فارسی"
        case .tr: return "Türkçe"
        }
    }

    public var isRightToLeft: Bool { self == .ar || self == .fa }
}
