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
// - Owner decision D38 item 3 («فهرست جدا نشان داده شود (پیشنهادی)»): while the Android phone's last status does not
//   list its call log (`RecentsMode.missedCalls`), Recents shows the missed calls this iPhone learned from call events
//   (`ConversationStore.missedCalls`, newest first) in a list of their own, under a header saying that the full call
//   history is not available, and those not seen whose details this iPhone no longer holds (noted before the app last
//   started) as one line. NF-3: that list shows every missed call not seen, so it sees them all while it is on screen
//   (`ReadState.missedCallsSeen(in:)`); the call log's list sees those its sync brought.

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
        Self.row(id: e.id, number: e.number, presentation: e.presentation, kind: CallKind.of(e.type),
                 startedMs: e.startedMs, durationS: e.durationS, simRef: e.simRef, context: context)
    }

    /// A call's row, from the call log or from a missed call's event.
    static func row(id: UInt64, number raw: String, presentation: SCv1_NumberPresentation, kind: CallKind,
                    startedMs: UInt64, durationS: UInt32, simRef: Data, context: ListContext) -> RecentRow {
        let allowed = presentation == .allowed && !raw.isEmpty
        let number = allowed ? raw : nil
        return RecentRow(id: id, title: context.title(number: raw, presentation: presentation), number: number,
                         kind: kind, startedMs: startedMs, durationS: durationS,
                         sim: context.simBadge(simRef), simRef: simRef.isEmpty ? nil : simRef,
                         callBack: number == nil ? .notApplicable : context.action(.placeCalls),
                         message: number.map { NumberShape.canReply(to: $0) ? context.action(.sendTexts) : .notApplicable } ?? .notApplicable,
                         isSample: context.sample)
    }
}

/// What Recents shows (owner decision D38 item 3).
public enum RecentsMode: Equatable, Sendable {
    /// The Android phone's call log with All / Missed (D36): served, not known yet (no status), or the sample phone.
    case callLog
    /// The Android phone's last status does not list its call log (`CALL_LOG_SYNC`: the call-log permission is not
    /// granted there): the missed calls this iPhone learned from call events, in a list of their own.
    case missedCalls

    public static func of(_ features: FeatureContext) -> RecentsMode {
        guard case .live(_, let served?) = features, !served.contains(.callLogSync) else { return .callLog }
        return .missedCalls
    }

    /// What NF-3 is told while Recents is on screen (`ShellReadScreens`): the list it shows.
    public var screen: ReadScreen { .missedCalls(self == .missedCalls ? .missedCalls : .callLog) }
}

/// A missed call of the list of their own (`RecentsMode.missedCalls`), drawn as a recent call's row.
public struct MissedCallRow: Equatable, Sendable, Identifiable {
    /// The call's reference (`call_ref`, the gateway's random id).
    public let ref: Data
    /// The row: kind `.missed`; its `id` is the call-log id when the gateway knew it, else 0.
    public let row: RecentRow

    public var id: Data { ref }
}

/// The list of missed calls of their own, shown in Recents while no call log is served.
public struct MissedCallsListOutcome: Equatable, Sendable {
    /// "Full call history isn't available" and why.
    public let header: EmptyState
    /// Where to change it: "Allow it in 2Tell on that phone."
    public let allow: ShellKey
    /// Newest first.
    public let rows: [MissedCallRow]
    /// Missed calls not seen whose details this iPhone no longer holds (`ConversationStore.unseenMissedCallsNotHeld`):
    /// one line under the rows; 0 for none (and while searching: a search matches rows only).
    public let earlier: Int
    /// No row and no earlier line: "No missed calls", "No results" while searching, or why none can come (the Android
    /// phone shares no call events either).
    public let empty: EmptyState?
    /// Not linked now: the reason above the list (the calls held from earlier stay).
    public let note: EmptyState?
}

extension RecentsPresenter {
    /// The list of their own from the store: its missed calls (`missedCalls`, newest last there) and the count of
    /// those not seen it no longer holds.
    public func missedList(_ store: ConversationStore, context: ListContext) -> MissedCallsListOutcome {
        missedList(store.missedCalls, earlier: store.unseenMissedCallsNotHeld, context: context)
    }

    /// [calls] in the order they came (newest last), [earlier] the unseen missed calls not among them.
    public func missedList(_ calls: [SCv1_MissedCall], earlier: Int, context: ListContext) -> MissedCallsListOutcome {
        var shown = calls.enumerated().sorted { a, b in
            a.element.startedMs != b.element.startedMs ? a.element.startedMs > b.element.startedMs : a.offset > b.offset
        }.map(\.element)
        if !query.isEmpty { shown = shown.filter { matches($0, context: context) } }
        let rows = shown.prefix(Self.maxRows).map { missedRow($0, context: context) }
        let line = query.isEmpty ? max(0, earlier) : 0
        var empty: EmptyState?
        if rows.isEmpty && line == 0 {
            if !query.isEmpty && !calls.isEmpty {
                empty = EmptyState(title: .searchNoResults, detail: nil, symbol: "magnifyingglass")
            } else if case .live(_, let served?) = context.features, !served.contains(.callEvents) {
                // No call events either: no missed call can come; the call controls' own reason says why.
                empty = EmptyState(title: .pillNotShared, detail: .reasonNotSharedDefaultPhoneApp, symbol: "lock.shield")
            } else {
                empty = EmptyState(title: .recentsEmptyMissed, detail: nil, symbol: "phone.down")
            }
        }
        let availability = context.availability(.callHistory)
        return MissedCallsListOutcome(
            header: EmptyState(title: .recentsMissedOnlyTitle, detail: .recentsMissedOnlyDetail, symbol: "clock.badge.xmark"),
            allow: .reasonNotSharedAllow, rows: Array(rows), earlier: line, empty: empty,
            note: availability == .notLinked ? EmptyState.reason(.callHistory, availability) : nil)
    }

    func matches(_ m: SCv1_MissedCall, context: ListContext) -> Bool {
        let allowed = m.presentation == .allowed && !m.number.isEmpty
        let names = allowed ? [context.name(m.number) ?? ""] : []
        return SearchText.matches(query, names: names, numbers: allowed ? [m.number] : [])
    }

    func missedRow(_ m: SCv1_MissedCall, context: ListContext) -> MissedCallRow {
        MissedCallRow(ref: m.callRef, row: Self.row(id: m.callLogID, number: m.number, presentation: m.presentation,
                                                     kind: .missed, startedMs: m.startedMs, durationS: 0,
                                                     simRef: m.simRef, context: context))
    }
}
