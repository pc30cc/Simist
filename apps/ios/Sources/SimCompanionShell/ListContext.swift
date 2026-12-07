// What the shell's list presenters (Recents, Contacts, Messages; D17-UI-PLAN.md section 8) share: where the data comes
// from (the live Android phone or the sample phone), which features are available, the Android phone's SIMs and the
// contact names. The presenters decide every row's text, every action's state and every empty state; the SwiftUI views
// (U9) only draw them.
//
// - A row from the sample phone is flagged as sample, so no view can show made-up data without its mark.
// - An action is offered only when its feature shows data (`FeatureAvailability.showsData`); otherwise it carries the
//   feature's one reason. On the sample phone actions are offered and do nothing (`DemoShellSource.perform`).
// - Numbers are formatted for reading in a left-to-right isolate (`PhoneFormat.display`); a withheld or unknown caller
//   is a localized word, never an empty line.

import Foundation
import SimCompanionPhone
import SimCompanionProtocol

/// The line that names a row.
public enum RowTitle: Equatable, Sendable {
    /// A contact's name (shown as written, never translated).
    case name(String)
    /// A number formatted for reading in a left-to-right isolate, or a sender id in a first-strong isolate
    /// (`PhoneFormat.display`).
    case number(String)
    /// A localized word: no caller ID, unknown number.
    case label(ShellKey)
}

/// Whether a row or screen offers an action.
public enum ActionState: Equatable, Sendable {
    /// Offered.
    case available
    /// Not offered now; the reason is shown next to it (nil: none to give, the action is hidden).
    case unavailable(ShellKey?)
    /// Nothing to act on (a withheld number has nothing to call back): hidden.
    case notApplicable

    public var isAvailable: Bool { self == .available }
}

/// A screen's empty state, or the note above rows that are no longer being copied: a symbol, a word and at most one
/// reason (COPY-RULES.md section 7).
public struct EmptyState: Equatable, Sendable {
    public let title: ShellKey
    public let detail: ShellKey?
    /// SF Symbol name.
    public let symbol: String

    public init(title: ShellKey, detail: ShellKey?, symbol: String) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
    }

    /// Why a feature's data is not shown or not updated now; nil when it shows data.
    public static func reason(_ feature: ShellFeature, _ availability: FeatureAvailability) -> EmptyState? {
        guard !availability.showsData, let pill = availability.pill else { return nil }
        let symbol: String
        switch availability {
        case .notLinked: symbol = "exclamationmark.circle"
        case .checking: symbol = "hourglass"
        case .notShared: symbol = "lock.shield"
        default: symbol = "info.circle"
        }
        return EmptyState(title: pill, detail: feature.reason(availability), symbol: symbol)
    }
}

/// A presenter's result: the rows, the empty state when there are none, and a note when copies held from earlier are
/// listed or filtered but the feature is not available now (the link is down or the Android phone stopped sharing).
/// The view shows the note above the rows, or above the empty state.
public struct ListOutcome<Row: Equatable>: Equatable {
    public let rows: [Row]
    public let empty: EmptyState?
    /// The feature's reason while copies are held; nil when it shows data or nothing is held.
    public let note: EmptyState?

    public init(rows: [Row], empty: EmptyState?, note: EmptyState?) {
        self.rows = rows
        self.empty = empty
        self.note = note
    }

    /// [rows] for [feature], after the filter and the search; [held]: whether this iPhone holds any copy before them.
    /// - Nothing held: the feature's reason is the empty state, else [whenEmpty] ("No messages").
    /// - Copies held: the reason is the note, and an empty list says why it is empty ([whenEmpty]: "No results",
    ///   "No missed calls", "No unread messages"), so a filter or a search never looks as if the link made it fail
    ///   (review U3-R5).
    static func of(_ rows: [Row], held: Bool, feature: ShellFeature, availability: FeatureAvailability,
                   whenEmpty: EmptyState) -> ListOutcome {
        let reason = EmptyState.reason(feature, availability)
        if !held { return ListOutcome(rows: rows, empty: rows.isEmpty ? reason ?? whenEmpty : nil, note: nil) }
        return ListOutcome(rows: rows, empty: rows.isEmpty ? whenEmpty : nil, note: reason)
    }
}

public struct ListContext {
    /// The sample phone: every row is flagged as sample.
    public let sample: Bool
    public let features: FeatureContext
    /// The Android phone's SIMs, in its order (`DeviceStatus.sims`).
    public let sims: [SCv1_SimStatus]
    /// ISO 3166 region for number formatting (`PhoneFormat.display`).
    public let region: String?
    /// The contact name for a number (`ConversationStore.name(for:)`).
    public let name: (String) -> String?

    public init(sample: Bool, features: FeatureContext, sims: [SCv1_SimStatus], region: String?,
                name: @escaping (String) -> String?) {
        self.sample = sample
        self.features = features
        self.sims = sims
        self.region = region
        self.name = name
    }

    /// A contact's name, else the number formatted for reading, else "No caller ID" / "Unknown number".
    public func title(number: String, presentation: SCv1_NumberPresentation = .allowed) -> RowTitle {
        guard presentation == .allowed, !number.isEmpty else {
            return .label(presentation == .restricted ? .numberWithheld : .numberUnknown)
        }
        if let n = name(number), !n.isEmpty { return .name(n) }
        return .number(PhoneFormat.display(number, region: region))
    }

    /// The SIM a row came through, only when the Android phone reports more than one SIM.
    public func simBadge(_ simRef: Data) -> SimName? {
        guard sims.count > 1, !simRef.isEmpty, let i = sims.firstIndex(where: { $0.simRef == simRef }) else { return nil }
        return SimCard(sims[i], index: i).name
    }

    public func availability(_ feature: ShellFeature) -> FeatureAvailability { feature.availability(features) }

    /// Those of [features] that show live data and actions now, which are "In testing" (G2-CONTROL is not decided: SMS
    /// and call commands ran from the development screens in one configuration only, and these screens have not run on
    /// a phone): their pills go above the list. "In testing" is never dropped to make a screen look
    /// finished (COPY-RULES.md section 3; U9 review R4). Empty for the sample phone (its banner says what it is) and for
    /// a feature that is not available now (its reason is the list's note or empty state).
    public func inTesting(_ features: [ShellFeature]) -> [ShellFeature] {
        features.filter { availability($0) == .inTesting }
    }

    /// Whether [feature]'s action is offered, with its reason when not.
    public func action(_ feature: ShellFeature) -> ActionState {
        let a = availability(feature)
        return a.showsData ? .available : .unavailable(feature.reason(a) ?? a.pill)
    }
}
