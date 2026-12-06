// Messages: conversations (D17-UI-PLAN.md section 8): the Android phone's SMS as this iPhone holds them
// (`ConversationStore.conversations`, newest first), with the All / Unread filter, search and the unread counts.
//
// - Unread is the store's count of received messages not read on the Android phone. The tab badge is their sum; a row
//   has a dot and its count, and VoiceOver says "Unread" (the dot is never colour alone).
// - Search matches the contact name, the number in any notation (Persian and Arabic-Indic digits included) and the
//   text of the conversation (`SearchText`).
// - Compose is offered only when sending texts is available (`SMS_SEND` served, or the sample phone). A sender that is
//   not a phone number (an alphanumeric sender id or a short code with letters) cannot be replied to.
// - "Load older messages" keeps the development screen's states (`OlderMessages`); the sample phone has none.
// - Not offered: delete, mark read, edit (`SMS_MODIFY` is never served).

import Foundation
import SimCompanionPhone
import SimCompanionProtocol

public enum ThreadFilter: String, Sendable, CaseIterable {
    case all
    case unread

    public var word: ShellKey { self == .all ? .threadsFilterAll : .threadsFilterUnread }
}

public struct ThreadRow: Equatable, Sendable, Identifiable {
    /// `Conversation.id` (`PhoneFormat.matchKey` of the address).
    public let id: String
    public let address: String
    public let title: RowTitle
    /// One line of the newest message's plain text (formatting markers removed); the view shows up to two lines.
    public let preview: String
    public let lastTimestampMs: UInt64
    /// Received messages not read on the Android phone.
    public let unread: Int
    /// The newest message's SIM, only when the Android phone reports more than one SIM.
    public let sim: SimName?
    /// False for a sender that is not a phone number.
    public let canReply: Bool
    public let isSample: Bool
}

/// The last row of the conversation list: what "Load older messages" can do now.
public enum OlderFooter: String, Sendable, CaseIterable {
    case loadMore
    case loading
    case unknown
    case nothingOlder
    case full

    public var word: ShellKey {
        switch self {
        case .loadMore: return .threadsOlderLoad
        case .loading: return .threadsOlderLoading
        case .unknown: return .threadsOlderUnknown
        case .nothingOlder: return .threadsOlderNone
        case .full: return .threadsOlderFull
        }
    }

    /// Only "Load older messages" is a button.
    public var isTappable: Bool { self == .loadMore }
}

public struct ThreadListPresenter: Equatable, Sendable {
    public var filter: ThreadFilter
    public var query: String

    public init(filter: ThreadFilter = .all, query: String = "") {
        self.filter = filter
        self.query = query
    }

    public func list(_ store: ConversationStore, context: ListContext) -> ListOutcome<ThreadRow> {
        let all = store.conversations
        var shown = all
        if filter == .unread { shown = shown.filter { $0.unread > 0 } }
        if !query.isEmpty { shown = shown.filter { matches($0, store: store, context: context) } }
        let rows = shown.map { row($0, store: store, context: context) }
        let whenEmpty: EmptyState
        if all.isEmpty {
            whenEmpty = EmptyState(title: .threadsEmpty, detail: nil, symbol: "message")
        } else if !query.isEmpty {
            whenEmpty = EmptyState(title: .searchNoResults, detail: nil, symbol: "magnifyingglass")
        } else {
            whenEmpty = EmptyState(title: .threadsEmptyUnread, detail: nil, symbol: "message")
        }
        return .of(rows, feature: .readMessages, availability: context.availability(.readMessages), whenEmpty: whenEmpty)
    }

    /// The Messages tab's badge: every unread received message held.
    public static func unreadCount(_ store: ConversationStore) -> Int {
        store.conversations.reduce(0) { $0 + $1.unread }
    }

    /// Compose ("New message").
    public static func compose(_ context: ListContext) -> ActionState { context.action(.sendTexts) }

    /// The footer for [older] (`ConversationStore.olderMessages(client:)`), nil without one (the sample phone, or no
    /// live list to page). [syncCapped]: `SyncPacer.reachedCap(.sms)`, which also offers the tap.
    public static func footer(_ older: OlderMessages?, syncCapped: Bool) -> OlderFooter? {
        guard let older else { return nil }
        if older.offersTap(syncCapped: syncCapped) { return .loadMore }
        switch older {
        case .available: return .loadMore
        case .loading: return .loading
        case .unknownOldest: return .unknown
        case .nothingOlder: return .nothingOlder
        case .full: return .full
        }
    }

    func matches(_ c: Conversation, store: ConversationStore, context: ListContext) -> Bool {
        if SearchText.matches(query, names: [context.name(c.address) ?? ""], numbers: [c.address]) { return true }
        let q = SearchText.fold(query.trimmingCharacters(in: .whitespaces))
        return store.thread(c.id).contains { SearchText.fold($0.body).contains(q) }
    }

    func row(_ c: Conversation, store: ConversationStore, context: ListContext) -> ThreadRow {
        let last = store.thread(c.id).last
        var sim: SimName?
        if case .listed(let m)? = last { sim = context.simBadge(m.simRef) }
        return ThreadRow(id: c.id, address: c.address, title: context.title(number: c.address),
                         preview: MessageText.preview(MessageText.plain(last?.body ?? c.preview)),
                         lastTimestampMs: c.lastTimestampMs, unread: c.unread, sim: sim,
                         canReply: NumberShape.canReply(to: c.address), isSample: context.sample)
    }
}
