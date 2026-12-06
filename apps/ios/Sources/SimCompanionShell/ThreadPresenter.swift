// Messages: one conversation and the compose sheet (D17-UI-PLAN.md section 8, "Messages: thread and compose"). The
// SwiftUI views (U9, ThreadView.swift, ShellBubble.swift, ComposeSheet.swift) only draw what this decides.
//
// - The conversation is oldest first; the newest `page` items are drawn and "Show earlier messages" adds a page.
// - A time line sits above the first item and above any item more than an hour after the one before it.
// - A bubble has a tail on the last item of a run from the same side; an own message shows its delivery status as a
//   symbol and a word (`IssueKeys`) on the last of a run, and always when it carries an issue. A missing delivery
//   report is never a failure, and an unknown outcome is never "Sent" (`DeliveryStatus`).
// - A sender that is not a phone number (an alphanumeric id) cannot be replied to: no composer, a plain sentence.
// - Send is offered only when sending texts is available (`SMS_SEND` served and linked, or the sample phone, where
//   it does nothing and says so), with text that can be sent (`MessageText.sendable`) to a number that can be texted
//   (`NumberShape`). A failed send keeps the draft. The parts count shows how many SMS the text takes.
// - A one-time code is copied only by an explicit tap ("Copy code"); the action's spoken label carries no digits.

import Foundation
import SimCompanionPhone
import SimCompanionProtocol

/// One item of a conversation as drawn.
public struct ThreadEntry: Equatable, Sendable, Identifiable {
    public let item: ThreadItem
    /// A time line above it.
    public let showsTime: Bool
    /// The bubble's tail: the last item of a run from the same side.
    public let tail: Bool
    /// The delivery status under an own message; nil when none is shown.
    public let status: DeliveryStatus?

    public var id: String { item.id }
}

/// What the bottom of a conversation offers.
public enum ReplyState: Equatable, Sendable {
    /// The composer; [send] says whether sending texts is offered now.
    case composer(send: ActionState)
    /// The sender is not a phone number: "You can't reply to this sender".
    case cannotReply
}

public struct ThreadPresenter: Equatable, Sendable {
    /// Items drawn at first, and added by each "Show earlier messages".
    public static let page = 100
    /// More than this between two items starts a new time line (one hour).
    public static let timeGapMs: UInt64 = 3_600_000

    /// How many of the newest items are drawn.
    public var shown: Int

    public init(shown: Int = ThreadPresenter.page) {
        self.shown = max(1, shown)
    }

    /// The newest `shown` items of [items] (oldest first, as `ConversationStore.thread` gives them), and whether
    /// earlier ones are held. [status]: an item's delivery status (`ShellSource.deliveryStatus`).
    public func entries(_ items: [ThreadItem], status: (ThreadItem) -> DeliveryStatus) -> (entries: [ThreadEntry], hasEarlier: Bool) {
        let window = Array(items.suffix(shown))
        var out: [ThreadEntry] = []
        out.reserveCapacity(window.count)
        for (i, item) in window.enumerated() {
            let previous = i > 0 ? window[i - 1] : nil
            let next = i + 1 < window.count ? window[i + 1] : nil
            let showsTime = previous.map { item.timestampMs > $0.timestampMs &+ Self.timeGapMs } ?? true
            let lastOfRun = next == nil || next!.isMine != item.isMine
            var shownStatus: DeliveryStatus?
            if item.isMine {
                let s = status(item)
                if lastOfRun || s.issue != nil { shownStatus = s }
            }
            out.append(ThreadEntry(item: item, showsTime: showsTime, tail: lastOfRun, status: shownStatus))
        }
        return (out, items.count > window.count)
    }

    /// "Show earlier messages": one page more.
    public mutating func showEarlier() {
        shown += Self.page
    }

    /// The bottom of the conversation with [address].
    public static func reply(to address: String, context: ListContext) -> ReplyState {
        NumberShape.canReply(to: address) ? .composer(send: context.action(.sendTexts)) : .cannotReply
    }

    /// The send button for [body] to [to]: offered only when sending texts is, the text can be sent and the address
    /// can be texted. The reason is the feature's when sending texts is not offered; nothing to say otherwise (an
    /// empty text, a number still being typed).
    public static func send(_ body: String, to: String, context: ListContext) -> ActionState {
        let feature = context.action(.sendTexts)
        guard feature.isAvailable else { return feature }
        guard MessageText.sendable(body) != nil, NumberShape.canReply(to: to) else { return .unavailable(nil) }
        return .available
    }

    /// The direction of a text being typed, from its first letter (Unicode bidi rule P2; the right-to-left blocks of
    /// `MessageText.isRightToLeft`): right to left for a letter of a right-to-left script, left to right for any other
    /// letter, nil while it has none (empty, digits, spaces, symbols). The field then keeps the layout's direction, so an
    /// empty field's placeholder and caret sit where the app's language puts them (U9 review R8).
    public static func typingRightToLeft(_ text: String) -> Bool? {
        for u in text.unicodeScalars {
            switch u.value {
            case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF:
                if u.properties.isAlphabetic { return true }
            default:
                if u.properties.isAlphabetic { return false }
            }
        }
        return nil
    }

    /// The parts a text takes and the characters left in the last one; nil for an empty text.
    public static func parts(_ body: String) -> MessageText.Segments? {
        let s = MessageText.segments(body)
        return s.count > 0 ? s : nil
    }

    /// The contacts whose name or number matches what is typed in "To" (`SearchText`), at most [limit], each number
    /// once: a contact's name with one of its numbers (`ConversationStore.dialPart`). Nothing while "To" is empty.
    public static func suggestions(_ typed: String, contacts: [SCv1_Contact], limit: Int = 5) -> [ComposeSuggestion] {
        let q = typed.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        var out: [ComposeSuggestion] = []
        var seen = Set<String>()
        for c in contacts {
            let title = ConversationStore.title(c)
            let nameMatches = SearchText.matches(q, names: [c.displayName, c.organization], numbers: [])
            for p in c.phones {
                let number = ConversationStore.dialPart(p.number)
                guard NumberShape.canReply(to: number), nameMatches || SearchText.matches(q, names: [], numbers: [number]),
                      seen.insert(PhoneFormat.dialString(number)).inserted else { continue }
                out.append(ComposeSuggestion(name: title, number: number, type: PhoneTypeLabel.of(p)))
                if out.count == limit { return out }
            }
        }
        return out
    }
}

/// A contact offered under "To".
public struct ComposeSuggestion: Equatable, Sendable, Identifiable {
    public let name: String
    /// The number as dialled.
    public let number: String
    public let type: PhoneTypeLabel

    public var id: String { number }
}

/// What a tap on an item inside a bubble offers (`ParsedMessage.Kind`), and which ones a bubble's menu lists.
public enum BubbleAction: Equatable, Sendable {
    /// "Copy": the message's plain text.
    case copyText
    /// "Forward": a new message with this text.
    case forward
    /// "Copy code": the one-time code, only on this explicit tap; the label has no digits.
    case copyCode(String)
    /// "Copy link".
    case copyLink(String)
    /// "Call <number>", when placing calls is offered.
    case call(String)

    /// The menu of a bubble whose text was parsed into [entities]: copy, forward, then one entry per code, link and
    /// number (a number only when [canCall]).
    public static func menu(_ entities: [ParsedMessage.Entity], canCall: Bool) -> [BubbleAction] {
        var out: [BubbleAction] = [.copyText, .forward]
        for e in entities {
            switch e.kind {
            case .code(let c): out.append(.copyCode(c))
            case .link(let url): out.append(.copyLink(url.absoluteString))
            case .phone(let n) where canCall: out.append(.call(n))
            default: break
            }
        }
        return out
    }

    /// The action's label key (a number is filled in by the view, in a left-to-right isolate).
    public var label: ShellKey {
        switch self {
        case .copyText: return .messageCopy
        case .forward: return .messageForward
        case .copyCode: return .messageCopyCode
        case .copyLink: return .messageCopyLink
        case .call: return .messageCallNumber
        }
    }

    /// SF Symbol name.
    public var symbol: String {
        switch self {
        case .copyText: return "doc.on.doc"
        case .forward: return "arrowshape.turn.up.forward"
        case .copyCode: return "number"
        case .copyLink: return "link"
        case .call: return "phone"
        }
    }
}
