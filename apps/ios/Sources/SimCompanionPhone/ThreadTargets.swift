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
        if case .address(let a) = destination(for: route, row: row, rowGone: true, held: held()) {
            return .thread(conversationID: PhoneFormat.matchKey(a), address: a)
        }
        return conversation(route.conversation, in: conversations) == nil ? .waiting : .unmatched
    }
}

/// Tapped notices waiting for their thread's sheet, oldest first (`PhoneCenter`, NF-2 review round 3). SwiftUI shows one
/// sheet at a time, and a tap can come while another sheet holds the person's input, or while an earlier tapped
/// notice's sheet is still waiting: a tap never replaces a waiting target (its draft would be lost), it joins the end.
/// Bounded: past `capacity` the oldest leaves and is handed back, so that the app posts its draft again as a notice.
/// Memory only; cleared at Unpair.
public struct PendingThreads<Target: Identifiable & Sendable>: Sendable where Target.ID: Sendable {
    public static var capacity: Int { 4 }

    public private(set) var targets: [Target] = []

    public init() {}

    /// The target whose sheet is shown, or asked for, next.
    public var head: Target? { targets.first }

    public var isEmpty: Bool { targets.isEmpty }

    /// A tap: [target] joins the end. Returns the oldest target when the queue was full (it left the queue; its draft
    /// goes back to Notification Center), else nil.
    public mutating func add(_ target: Target) -> Target? {
        targets.append(target)
        guard targets.count > Self.capacity else { return nil }
        return targets.removeFirst()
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
