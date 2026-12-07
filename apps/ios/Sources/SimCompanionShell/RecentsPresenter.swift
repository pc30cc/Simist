// Calls: Recents (D17-UI-PLAN.md section 8): the Android phone's call log as this iPhone holds it
// (`ConversationStore.recents`, newest first), with the All / Missed filter and search.
//
// - Missed calls are a kind with its own symbol and word, so the view never shows them by colour alone. The Missed
//   filter keeps missed and declined calls, as the development screen's does.
// - Search folds case, accents and Arabic / Persian letter variants, and matches a number in any notation, Persian
//   and Arabic-Indic digits included (`SearchText`). A withheld number is never searched.
// - Calling back is offered only when placing calls is available (`CALL_DIAL` served, or the sample phone);
//   otherwise the row carries the reason. A withheld or unknown caller has nothing to call back. Emergency numbers are
//   routed before any call (`ShellSource.call`).
// - Without call history (`CALL_LOG_SYNC` not served, not linked, no status yet) the list shows that reason.
// - The row as on the iPhone's Phone app (owner decision D36): a tap calls back while calling back is offered, else it
//   opens the number's details (where the reason is); the info button opens the details; a small symbol marks an
//   outgoing call only. The kind's word is on the second line of every row, so a missed call is never colour alone.

import Foundation
import SimCompanionPhone
import SimCompanionProtocol

public enum CallKind: String, Sendable, CaseIterable {
    case incoming
    case outgoing
    case missed
    case declined
    case blocked
    case other

    public static func of(_ t: SCv1_CallLogType) -> CallKind {
        switch t {
        case .incoming, .answeredExternally: return .incoming
        case .outgoing: return .outgoing
        case .missed: return .missed
        case .rejected: return .declined
        case .blocked: return .blocked
        default: return .other
        }
    }

    /// Shown in the danger colour with its symbol and word, and kept by the Missed filter.
    public var isMissed: Bool { self == .missed || self == .declined }

    public var word: ShellKey {
        switch self {
        case .incoming: return .callTypeIncoming
        case .outgoing: return .callTypeOutgoing
        case .missed: return .callTypeMissed
        case .declined: return .callTypeDeclined
        case .blocked: return .callTypeBlocked
        case .other: return .callTypeOther
        }
    }

    /// SF Symbol name; call directions are semantic and never mirrored.
    public var symbol: String {
        switch self {
        case .incoming: return "phone.arrow.down.left"
        case .outgoing: return "phone.arrow.up.right"
        case .missed, .declined: return "phone.down"
        case .blocked: return "nosign"
        case .other: return "phone"
        }
    }
}

public enum RecentsFilter: String, Sendable, CaseIterable {
    case all
    case missed

    public var word: ShellKey { self == .all ? .recentsFilterAll : .recentsFilterMissed }
}

/// What a tap on a recent call's row does.
public enum RecentTap: Equatable, Sendable {
    /// Calls the number back (`RecentRow.callBack` is offered).
    case call
    /// Opens the number's details, where Call, Message and Copy are, with the reason for any that is not offered.
    case details
    /// A withheld or unknown caller: nothing to call or open.
    case none
}

public struct RecentRow: Equatable, Sendable, Identifiable {
    /// The gateway's call-log id.
    public let id: UInt64
    public let title: RowTitle
    /// The number to call, message or copy; nil when withheld or unknown.
    public let number: String?
    public let kind: CallKind
    public let startedMs: UInt64
    public let durationS: UInt32
    /// Only when the Android phone reports more than one SIM.
    public let sim: SimName?
    /// The SIM to call back on (the call's own), nil for the Android phone's default.
    public let simRef: Data?
    public let callBack: ActionState
    public let message: ActionState
    /// Made-up data of the sample phone.
    public let isSample: Bool

    /// A tap on the row (D36: as on the iPhone, it calls back).
    public var tap: RecentTap {
        if number == nil { return .none }
        return callBack.isAvailable ? .call : .details
    }

    /// The info button: the number's details, for any caller that has a number.
    public var hasDetails: Bool { number != nil }

    /// The small symbol before the name: outgoing calls only, as the iPhone's recents mark them.
    public var directionSymbol: String? { kind == .outgoing ? kind.symbol : nil }
}

public struct RecentsPresenter: Equatable, Sendable {
    public var filter: RecentsFilter
    public var query: String

    public init(filter: RecentsFilter = .all, query: String = "") {
        self.filter = filter
        self.query = query
    }

    /// The development screen's cap on rows drawn at once.
    public static let maxRows = 500

    public func list(_ store: ConversationStore, context: ListContext) -> ListOutcome<RecentRow> {
        list(store.recents, context: context)
    }

    /// [entries] newest first, as `ConversationStore.recents` gives them.
    public func list(_ entries: [SCv1_CallLogEntry], context: ListContext) -> ListOutcome<RecentRow> {
        var shown = entries
        if filter == .missed { shown = shown.filter { CallKind.of($0.type).isMissed } }
        if !query.isEmpty { shown = shown.filter { matches($0, context: context) } }
        let rows = shown.prefix(Self.maxRows).map { row($0, context: context) }
        let whenEmpty: EmptyState
        if entries.isEmpty {
            whenEmpty = EmptyState(title: .recentsEmpty, detail: nil, symbol: "phone")
        } else if !query.isEmpty {
            whenEmpty = EmptyState(title: .searchNoResults, detail: nil, symbol: "magnifyingglass")
        } else {
            whenEmpty = EmptyState(title: .recentsEmptyMissed, detail: nil, symbol: "phone.down")
        }
        return .of(Array(rows), held: !entries.isEmpty, feature: .callHistory, availability: context.availability(.callHistory),
                   whenEmpty: whenEmpty)
    }

    func matches(_ e: SCv1_CallLogEntry, context: ListContext) -> Bool {
        let allowed = e.presentation == .allowed && !e.number.isEmpty
        let names = allowed ? [context.name(e.number) ?? ""] : []
        return SearchText.matches(query, names: names, numbers: allowed ? [e.number] : [])
    }

    func row(_ e: SCv1_CallLogEntry, context: ListContext) -> RecentRow {
        let allowed = e.presentation == .allowed && !e.number.isEmpty
        let number = allowed ? e.number : nil
        return RecentRow(id: e.id, title: context.title(number: e.number, presentation: e.presentation), number: number,
                         kind: CallKind.of(e.type), startedMs: e.startedMs, durationS: e.durationS,
                         sim: context.simBadge(e.simRef), simRef: e.simRef.isEmpty ? nil : e.simRef,
                         callBack: number == nil ? .notApplicable : context.action(.placeCalls),
                         message: number.map { NumberShape.canReply(to: $0) ? context.action(.sendTexts) : .notApplicable } ?? .notApplicable,
                         isSample: context.sample)
    }
}
