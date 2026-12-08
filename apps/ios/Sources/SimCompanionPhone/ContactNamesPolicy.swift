// Names from this iPhone's own Contacts for the numbers the Android phone relays (spec §18: "Decide whether to use local
// iPhone contacts, a read-only Android contact cache, or both through an explicit user setting. Request permission only
// when enabled."). Both: the Android phone's contacts first, then this iPhone's (`ConversationStore.name(for:)`), the
// second only while the person has the switch on (`IntegrationSettings.contactNames`, off until turned on).
//
// - Contacts access is asked only right after the person turns the switch on, never at launch or on a screen's display.
// - Names are read while the switch is on and iOS allows reading (all contacts, or with iOS 18's limited access the
//   ones the person chose); otherwise none are held. Read again when the app becomes active and when Contacts change.
// - What is read (a name and the numbers of each contact that has one) stays in memory, in this process; nothing about
//   the person's contacts is stored, sent to the Android phone or logged (counts only). The App glue is
//   `ContactNamesSwitch` (App/SimCompanion/Calls), the switch is on the shell's General page.

import Foundation

/// This app's Contacts access, as iOS reports it (`CNContactStore.authorizationStatus(for: .contacts)`).
public enum LocalContactsAccess: String, Sendable, CaseIterable {
    /// `.notDetermined`: iOS has not asked yet.
    case notAsked
    /// `.authorized`: every contact.
    case allowed
    /// `.limited` (iOS 18): only the contacts the person chose for this app.
    case limited
    /// `.denied`: the person said no, or turned it off in the Settings app.
    case denied
    /// `.restricted`: not allowed on this iPhone (Screen Time, a profile).
    case restricted

    /// Contacts can be read (all of them, or the chosen ones).
    public var canRead: Bool { self == .allowed || self == .limited }
}

public enum ContactNamesPolicy {
    public enum Step: Equatable, Sendable {
        /// Read this iPhone's contacts (again) and name numbers with them.
        case read
        /// Ask iOS for Contacts access.
        case askAccess
        /// Hold no names from this iPhone.
        case clear
    }

    /// What to do now. [on]: the person's switch; [access]: iOS's answer so far; [turnedOn]: the person has just turned
    /// the switch on (the only moment iOS is asked).
    public static func step(on: Bool, access: LocalContactsAccess, turnedOn: Bool = false) -> Step {
        guard on else { return .clear }
        if access.canRead { return .read }
        return access == .notAsked && turnedOn ? .askAccess : .clear
    }

    /// At most this many contacts with a name and a number are read (the rest name nothing): a bound on memory and on
    /// the time a read takes.
    public static let maxContacts = 20_000
}
