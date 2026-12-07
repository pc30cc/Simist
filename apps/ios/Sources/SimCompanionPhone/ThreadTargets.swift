import Foundation
import SimCompanionProtocol

/// What the sheet of a tapped SMS, "Not sent" or "Not confirmed" notice shows (NF-2, review round 3):
/// `ConversationTokens.threadOpen`.
public enum ThreadOpen: Equatable, Sendable {
    /// The conversation, with its composer addressed to exactly the number the text came from.
    case thread(conversationID: String, address: String)
    /// The conversation is held, but no held text is from exactly that number (only a look-alike with the same last ten
    /// digits, or none): no composer; the draft as text with a line saying the conversation could not be matched.
    case unmatched
    /// The conversation is not held (yet): the sync or the fetch of the text's row may bring it.
    case waiting
    /// A "Not confirmed" reply's draft (review round 4): the SMS may have gone out, so the draft is never put in a
    /// composer; it is shown as text with the not-confirmed line, and a resend is a deliberate new message.
    case unconfirmed
}

extension ConversationTokens {
    /// Where a tapped notice opens, from what this iPhone holds now. The composer gets exactly the sender's address, by
    /// the same rule as a reply (`destination` with the row taken as gone: the row if it is still the sender's, else
    /// the one held address with the route's token and sender digest), never the conversation's newest address, which
    /// can be a look-alike's: a draft must never go to another person.
    /// - [row]: the text the notice is about, as held now; [held]: the addresses of the texts held;
    ///   [conversations]: the conversations held.
    public func threadOpen(for route: SmsNoticeRoute, row: SCv1_SmsMessage?, held: @autoclosure () -> [String],
                           conversations: [Conversation]) -> ThreadOpen {
        if route.replyClass == .unconfirmed { return .unconfirmed } // it may have gone out: never in a composer
        if case .address(let a) = destination(for: route, row: row, rowGone: true, held: held()) {
            return .thread(conversationID: PhoneFormat.matchKey(a), address: a)
        }
        return conversation(route.conversation, in: conversations) == nil ? .waiting : .unmatched
    }
}

/// Tapped notices waiting for their thread's sheet, oldest first (`PhoneCenter`, NF-2 review round 3). SwiftUI shows one
/// sheet at a time, and a tap can come while another sheet holds the person's input, or while an earlier tapped
/// notice's sheet is still waiting: a tap never replaces a waiting target (its draft would be lost), it joins the end.
/// Bounded: past `capacity` the oldest target not on screen leaves and is handed back, so that the app posts its draft
/// again as a notice; the sheet on screen is never evicted (review round 4).
/// Memory only; cleared at Unpair.
public struct PendingThreads<Target: Identifiable & Sendable>: Sendable where Target.ID: Sendable {
    public static var capacity: Int { 4 }

    public private(set) var targets: [Target] = []

    public init() {}

    /// The target whose sheet is shown, or asked for, next.
    public var head: Target? { targets.first }

    public var isEmpty: Bool { targets.isEmpty }

    /// A tap: [target] joins the end. When the queue is full, the oldest target whose sheet is not on screen ([shown]
    /// is) leaves to make room, and is returned (its draft goes back to Notification Center); the sheet on screen never
    /// leaves this way. If no target but the shown one could leave, [target] itself is returned and not queued. Nil when
    /// nothing left.
    public mutating func add(_ target: Target, keeping shown: Target.ID?) -> Target? {
        var left: Target?
        if targets.count >= Self.capacity {
            guard let i = targets.firstIndex(where: { $0.id != shown }) else { return target }
            left = targets.remove(at: i)
        }
        targets.append(target)
        return left
    }

    /// The sheet of [id] was shown and closed (the person closed it, or a later tap closed it while it held no input).
    public mutating func remove(_ id: Target.ID) {
        targets.removeAll { $0.id == id }
    }

    /// The app goes to the background: every target whose sheet has not been shown leaves, oldest first, so that the app
    /// posts their drafts again as notices; the one shown ([shown]) stays.
    public mutating func leaveUnshown(keeping shown: Target.ID?) -> [Target] {
        let left = targets.filter { $0.id != shown }
        targets.removeAll { $0.id != shown }
        return left
    }

    /// Unpair or a new pairing.
    public mutating func clear() {
        targets.removeAll()
    }
}
