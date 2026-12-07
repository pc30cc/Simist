// NF-2 (docs/product/NATIVE-FEEL.md): reply, open and group from the text notification. The pure part, host-tested:
// the category and action identifiers, one thread per conversation, the user info of an SMS notice and its parsing, the
// opaque conversation token, the reply's dedupe, its bounded wait and its outcome classes. The app (`LocalNotifier`,
// `PhoneCenter`, the notification delegate) only applies what these say.
//
// Nothing here puts a number, a text or a name in a notification's identifier, thread or user info: they carry an
// opaque conversation token and an opaque sender digest (keyed digests, `ConversationTokens`), the gateway message id
// and the SIM reference (`sim_ref`, the gateway's opaque SIM id). Log words (`ReplyOutcome.rawValue`) are classes only.

import Foundation
import SimCompanionCommands
import SimCompanionProtocol
#if canImport(UserNotifications)
import UserNotifications
#endif

/// The identifiers of the SMS notification category, its Reply action, and the notices' threads and identifiers.
public enum NotificationRoutes {
    /// The category of a received SMS whose sender can get a reply (`NumberShape.canReply`): one Reply action. Notices of
    /// other senders (alphanumeric, short codes) and of a conversation without a token carry no category, so no Reply
    /// that could only fail is offered. No "Mark as read" action: NF-3's read state follows opening the thread only (an
    /// action is an open question for the owner, WS-NF3).
    public static let smsCategory = "sc.sms"
    /// The Reply action (`UNTextInputNotificationAction`).
    public static let replyAction = "sc.sms.reply"

    /// NATIVE-FEEL §9 Q1, answered by the owner on 2026-12-07 (decision D27): a reply from a locked iPhone is the
    /// person's setting "Reply from the Lock Screen without unlocking" (`IntegrationSettings.lockScreenReply`), off until
    /// they turn it on after a warning. Off: iOS asks for an unlock before the reply runs
    /// (`UNNotificationActionOptions.authenticationRequired`). On: anyone holding the locked iPhone can send an SMS on the
    /// Android phone's SIM by replying. This is the one place of the default.
    public static let lockScreenReplyDefault = false

    /// The Reply action's options for the setting [lockScreenReply] (one place for the mapping; the app passes them to
    /// `UNTextInputNotificationAction` through `replyNotificationOptions(lockScreenReply:)`).
    public static func replyActionOptions(lockScreenReply: Bool) -> Set<ReplyActionOption> {
        lockScreenReply ? [] : [.authenticationRequired]
    }

    #if canImport(UserNotifications)
    /// `replyActionOptions(lockScreenReply:)` as iOS takes them (also built and tested on macOS, where the framework
    /// exists).
    public static func replyNotificationOptions(lockScreenReply: Bool) -> UNNotificationActionOptions {
        var o: UNNotificationActionOptions = []
        for option in replyActionOptions(lockScreenReply: lockScreenReply) {
            switch option {
            case .authenticationRequired: o.insert(.authenticationRequired)
            }
        }
        return o
    }
    #endif

    /// The thread of notices without a conversation token (the summary of recovered messages; a key that cannot be read).
    public static let sharedThread = "messages"
    static let threadPrefix = "sms-c-"
    static let messagePrefix = "sms-"
    static let notSentPrefix = "sms-reply-"

    /// The thread of a conversation's notices (its SMS notices and its "Not sent" notices): `sms-c-` and the token; the
    /// shared thread without a valid token. Never a number or a text.
    public static func threadIdentifier(_ token: String?) -> String {
        guard let token, ConversationTokens.isToken(token) else { return sharedThread }
        return threadPrefix + token
    }

    /// A "Not sent" notice's identifier: the gateway id of the text replied to and a random [nonce], so two failed
    /// replies to one text keep two notices, each with its own draft.
    public static func notSentIdentifier(messageID: UInt64, nonce: UInt32) -> String {
        notSentPrefix + "\(messageID)-" + String(format: "%08x", nonce)
    }

    /// Which kind of notice [identifier] names, and the gateway message id it carries; nil for any other notice (the
    /// summary `sms-more-…`, missed calls, calls, synthetic test notices).
    static func kind(ofIdentifier identifier: String) -> (SmsNoticeRoute.Kind, UInt64)? {
        if identifier.hasPrefix(notSentPrefix) {
            let rest = identifier.dropFirst(notSentPrefix.count).split(separator: "-", omittingEmptySubsequences: false)
            guard rest.count == 2, let id = decimal(rest[0]), rest[1].count == 8,
                  rest[1].utf8.allSatisfy(isLowerHex) else { return nil }
            return (.notSent, id)
        }
        guard identifier.hasPrefix(messagePrefix), let id = decimal(identifier.dropFirst(messagePrefix.count)) else {
            return nil
        }
        return (.message, id)
    }

    /// A gateway id written in decimal: digits only, no sign or leading zero, at least 1.
    static func decimal<S: StringProtocol>(_ s: S) -> UInt64? {
        guard !s.isEmpty, s.utf8.allSatisfy({ (48...57).contains($0) }), s.first != "0", let v = UInt64(s) else {
            return nil
        }
        return v
    }

    static func isLowerHex(_ c: UInt8) -> Bool { (48...57).contains(c) || (97...102).contains(c) }

    static func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }

    static func unhex(_ s: String) -> Data? {
        let u = Array(s.utf8)
        guard u.count % 2 == 0, u.allSatisfy(isLowerHex) else { return nil }
        var out = Data(capacity: u.count / 2)
        var i = 0
        while i < u.count {
            guard let b = UInt8(String(decoding: u[i..<i + 2], as: UTF8.self), radix: 16) else { return nil }
            out.append(b)
            i += 2
        }
        return out
    }
}

/// The Reply action's options as this package names them (`NotificationRoutes.replyActionOptions(lockScreenReply:)`).
public enum ReplyActionOption: Hashable, Sendable {
    /// iOS asks for an unlock before the reply runs (`UNNotificationActionOptions.authenticationRequired`).
    case authenticationRequired
}

/// The opaque token of a conversation: the first 16 bytes of a keyed digest of its id (`Conversation.id`, i.e.
/// `PhoneFormat.matchKey` of the address), in lower-case hex. Without the key it cannot be turned back into the number,
/// even by trying every number (the app's key: `NoticeKeyFile`, its digest HMAC-SHA256). Notices of one conversation
/// share it whatever the address's format, so they stack together and a tap or a reply finds the conversation again.
///
/// The match key keeps only the last ten digits, so two numbers of different countries can share one conversation. A
/// reply therefore also carries the **sender digest**: the same keyed digest (another domain) of the sender's full
/// normalized address, so the reply goes to exactly the number the text came from, never to its look-alike.
public struct ConversationTokens {
    public static let tokenBytes = 16
    /// Domain separation: these digests are used for nothing else.
    static let domain = "sc-nf2-conversation-v1:"
    static let senderDomain = "sc-nf2-sender-v1:"

    private let mac: (Data) -> Data

    /// [mac]: the keyed digest of a message (the app: HMAC-SHA256 under the stored key).
    public init(mac: @escaping (Data) -> Data) {
        self.mac = mac
    }

    /// The token of conversation [conversationID]; nil when the digest is shorter than a token.
    public func token(conversationID: String) -> String? {
        let d = mac(Data((Self.domain + conversationID).utf8))
        guard d.count >= Self.tokenBytes else { return nil }
        return NotificationRoutes.hex(d.prefix(Self.tokenBytes))
    }

    /// The token of the conversation [address] belongs to.
    public func token(address: String) -> String? { token(conversationID: PhoneFormat.matchKey(address)) }

    /// The sender digest of [address]: of its full normalized form (`exactKey`), never only its last ten digits.
    public func sender(address: String) -> String? {
        let d = mac(Data((Self.senderDomain + Self.exactKey(address)).utf8))
        guard d.count >= Self.tokenBytes else { return nil }
        return NotificationRoutes.hex(d.prefix(Self.tokenBytes))
    }

    /// A number as dialled (`PhoneFormat.dialString`: separators dropped, every digit and a leading + kept); any other
    /// address lower-cased. `+1 555…` and `+44 555…` differ here even when their last ten digits are the same.
    static func exactKey(_ address: String) -> String {
        let n = PhoneFormat.dialString(address)
        if n.range(of: #"^\+?[0-9]+$"#, options: .regularExpression) != nil { return "n:" + n }
        return "a:" + address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// 32 lower-case hex characters.
    public static func isToken(_ s: String) -> Bool {
        s.utf8.count == tokenBytes * 2 && s.utf8.allSatisfy(NotificationRoutes.isLowerHex)
    }

    /// Where a reply to [route] goes, from what this iPhone knows now.
    /// - [row]: the text replied to as held now (the store, or the answer to the one-row fetch); nil when not held.
    /// - [rowGone]: the gateway answered that fetch without the row (deleted, or its id now another text's).
    /// - [held]: the addresses this iPhone holds (its texts); read only once the row is gone.
    ///
    /// The row counts only while both its token and its sender digest are the route's (the Android SMS table can reuse
    /// the id of a deleted newest row for another text). A row not held is waited for (`awaitingRow`): the conversation
    /// is used only once the gateway said the row is gone, and then only an address whose sender digest is the route's
    /// (exactly the number the text came from; never a look-alike with the same last ten digits). Otherwise `unknown`:
    /// nothing is sent. Without a token or a sender digest in the route: `unknown`.
    public func destination(for route: SmsNoticeRoute, row: SCv1_SmsMessage?, rowGone: Bool,
                            held: @autoclosure () -> [String]) -> ReplyDestination {
        guard let want = route.conversation, let from = route.sender else { return .unknown }
        if let m = row, m.id == route.messageID {
            if token(address: m.address) == want, sender(address: m.address) == from { return .address(m.address) }
            // The id now names another text: the one replied to is gone.
        } else if !rowGone {
            return .awaitingRow
        }
        var tokenOfKey: [String: String?] = [:]
        for a in Set(held()).sorted() {
            let key = PhoneFormat.matchKey(a)
            if tokenOfKey[key] == nil { tokenOfKey[key] = .some(token(conversationID: key)) }
            guard tokenOfKey[key] == .some(want) else { continue }
            if sender(address: a) == from { return .address(a) } // exactly the sender, not the conversation's newest
        }
        return .unknown
    }

    /// The held conversation with [token] (a tap on a notice opens it).
    public func conversation(_ token: String?, in conversations: [Conversation]) -> Conversation? {
        guard let token else { return nil }
        return conversations.first { self.token(conversationID: $0.id) == token }
    }
}

/// Where a reply to an SMS notice goes (`ConversationTokens.destination`).
public enum ReplyDestination: Equatable, Sendable {
    /// Exactly the address the text came from.
    case address(String)
    /// The text replied to is not held and the gateway has not answered for it yet: ask for its row, then wait.
    case awaitingRow
    /// No address is certainly the sender's: nothing is sent.
    case unknown
}

/// Where a tap or a reply on an SMS notice, or a tap on a "Not sent" notice, goes. Its user info holds ids only: the
/// conversation token and the sender digest (absent when none could be made), the gateway message id and the SIM the
/// text came in on (`sim_ref` hex; empty when the gateway did not say). The kind comes from the notice's identifier.
public struct SmsNoticeRoute: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        /// A received SMS (`sms-<gateway id>`).
        case message = "sms"
        /// A reply that was not sent or not confirmed (`sms-reply-<gateway id>-<nonce>`); its body is the draft.
        case notSent = "sms_not_sent"
    }

    /// A reply notice's class (`sc_reply`, review round 4): what its draft may do on a tap.
    public enum ReplyClass: String, Equatable, Sendable {
        /// "Not sent": nothing went out; the draft opens in the composer.
        case notSent = "not_sent"
        /// "Not confirmed": it may have gone out; the draft is shown as text only, never in a composer.
        case unconfirmed = "unconfirmed"
    }

    public let kind: Kind
    /// For a reply notice (`kind == .notSent`) its class, never nil there; nil for a received SMS.
    public let replyClass: ReplyClass?
    /// The conversation's token (`ConversationTokens`), nil when none could be made.
    public let conversation: String?
    /// The sender digest (`ConversationTokens.sender`), nil when none could be made: a reply needs it.
    public let sender: String?
    /// The gateway id of the received text (for a "Not sent" notice: of the text replied to).
    public let messageID: UInt64
    /// The SIM the text came in on, empty when unknown.
    public let simRef: Data

    static let conversationKey = "sc_conversation"
    static let senderKey = "sc_sender"
    static let messageKey = "sc_message"
    static let simKey = "sc_sim"
    static let replyKey = "sc_reply"

    /// Nil unless [conversation] and [sender] are tokens or nil, [messageID] is at least 1 and [simRef] is empty or 8 to
    /// 16 bytes. A reply notice without [replyClass] is "Not confirmed" (it may have gone out: the safe side); a received
    /// SMS has none.
    public init?(kind: Kind, conversation: String?, sender: String? = nil, messageID: UInt64, simRef: Data,
                 replyClass: ReplyClass? = nil) {
        if let conversation, !ConversationTokens.isToken(conversation) { return nil }
        if let sender, !ConversationTokens.isToken(sender) { return nil }
        guard messageID >= 1, simRef.isEmpty
                || (CatalogueLimits.minRefBytes...CatalogueLimits.maxRefBytes).contains(simRef.count) else { return nil }
        self.kind = kind
        self.replyClass = kind == .notSent ? replyClass ?? .unconfirmed : nil
        self.conversation = conversation
        self.sender = sender
        self.messageID = messageID
        self.simRef = simRef
    }

    /// A reply can find exactly its sender: the notice offers Reply only then.
    public var canReply: Bool { conversation != nil && sender != nil }

    /// The same route for the "Not sent" or "Not confirmed" notice ([replyClass]) of a reply to it.
    public func reply(_ replyClass: ReplyClass) -> SmsNoticeRoute {
        SmsNoticeRoute(kind: .notSent, conversation: conversation, sender: sender, messageID: messageID, simRef: simRef,
                       replyClass: replyClass)!
    }

    /// The notice's `userInfo`: ids only (and a reply notice's class word), never a number, a text or a name.
    public var userInfo: [AnyHashable: Any] {
        var info: [AnyHashable: Any] = [Self.messageKey: String(messageID), Self.simKey: NotificationRoutes.hex(simRef)]
        if let conversation { info[Self.conversationKey] = conversation }
        if let sender { info[Self.senderKey] = sender }
        if let replyClass { info[Self.replyKey] = replyClass.rawValue }
        return info
    }

    /// The route of a notice from its request [identifier] and [userInfo]; nil for any other notice, a value of the
    /// wrong form, or an identifier whose gateway id is not the user info's.
    public static func parse(identifier: String, userInfo: [AnyHashable: Any]) -> SmsNoticeRoute? {
        guard let (kind, idFromIdentifier) = NotificationRoutes.kind(ofIdentifier: identifier) else { return nil }
        guard let m = userInfo[messageKey] as? String, let id = NotificationRoutes.decimal(m), id == idFromIdentifier,
              let s = userInfo[simKey] as? String, let sim = NotificationRoutes.unhex(s) else { return nil }
        var conversation: String?
        if let c = userInfo[conversationKey] {
            guard let c = c as? String else { return nil }
            conversation = c
        }
        var sender: String?
        if let f = userInfo[senderKey] {
            guard let f = f as? String else { return nil }
            sender = f
        }
        // A reply notice of an earlier build has no class: "Not confirmed" (the initializer's default).
        var replyClass: ReplyClass?
        if kind == .notSent, let r = userInfo[replyKey] {
            guard let r = r as? String, let c = ReplyClass(rawValue: r) else { return nil }
            replyClass = c
        }
        return SmsNoticeRoute(kind: kind, conversation: conversation, sender: sender, messageID: id, simRef: sim,
                              replyClass: replyClass)
    }
}

/// One reply per notification response: iOS may deliver one action twice (a relaunch while the first was handled). A
/// response is claimed by its notification request id, its action id, the notification's delivery date, the route's
/// conversation token and SIM, and a fingerprint of its text (this process's seeded hash: the text itself is not kept).
/// A repeated delivery of one response has all of them the same and sends nothing more; a later text that got a reused
/// gateway id (the same request id `sms-<id>`) was delivered at another date, so its reply is not lost. Every claim
/// lives for the process (at most `capacity`, oldest dropped first).
public struct ReplyDedupe: Sendable {
    public static let capacity = 64

    private struct Key: Equatable, Sendable {
        let request: String
        let action: String
        let delivered: Double
        let conversation: String?
        let sim: Data
        let text: Int
    }

    private var claimed: [Key] = []

    public init() {}

    /// True the first time this response is seen; false when it was claimed before. [delivered]: the notification's
    /// delivery date (`UNNotification.date`), the same for every delivery of one response.
    public mutating func claim(requestID: String, actionID: String, delivered: Date, route: SmsNoticeRoute,
                               text: String) -> Bool {
        var h = Hasher()
        h.combine(text)
        let key = Key(request: requestID, action: actionID,
                      delivered: delivered.timeIntervalSince1970,
                      conversation: route.conversation, sim: route.simRef, text: h.finalize())
        guard !claimed.contains(key) else { return false }
        claimed.append(key)
        if claimed.count > Self.capacity { claimed.removeFirst(claimed.count - Self.capacity) }
        return true
    }

    /// Unpair or a new pairing: the earlier pairing's responses are forgotten.
    public mutating func forgetAll() { claimed.removeAll() }
}

/// How a reply from a notification ended; the raw value is the log's outcome class (no text, number or id).
/// ACCEPTED and SUBMITTED are never a sent reply (MESSAGES.md §5.2): only SENT_REPORTED or a later report is.
public enum ReplyOutcome: String, Equatable, Sendable, CaseIterable {
    /// The Android phone reported it sent (SENT_REPORTED, DELIVERY_REPORTED or COMPLETED).
    case sent
    /// Nothing but white space was typed: nothing to send and nothing lost.
    case emptyText = "empty_text"
    /// The same response again (`ReplyDedupe`): nothing more is sent.
    case duplicate
    /// Unpair or a new pairing during the reply: the earlier pairing's data goes, so no notice is posted.
    case forgotten
    /// No authenticated session with the Android phone's status within `ReplyPlan.sessionWaitMs`, or the link was
    /// down when the command was handed over: nothing was sent.
    case noSession = "no_session"
    /// No address that is certainly the sender's within the wait (the text's row not answered, or gone with no exact
    /// match among the held addresses): nothing was sent.
    case noConversation = "no_conversation"
    /// The gateway did not say which SIM the text came in on and the Android phone has several: nothing was sent (the
    /// person picks one in the composer).
    case simUnknown = "sim_unknown"
    /// The text's SIM is not among the Android phone's SIMs now: nothing was sent.
    case simUnavailable = "sim_unavailable"
    /// This iPhone refused the command (text too long, feature not served, …): nothing was sent.
    case refusedLocally = "refused_locally"
    /// The Android phone refused it (REFUSED), or it failed before it was submitted: nothing was sent.
    case refused
    /// It failed after it was submitted, or with a code that does not prove it was not: it may have gone out.
    case failedAfterSubmit = "failed_after_submit"
    /// ACCEPTED or SUBMITTED, but no sent report within `ReplyPlan.answerWaitMs`: it may or may not go out.
    case notReported = "not_reported"
    /// Handed to the link, no answer within `ReplyPlan.answerWaitMs`: it may or may not have been sent.
    case noAnswer = "no_answer"
    /// The gateway reported OUTCOME_UNKNOWN: it may or may not have been sent.
    case outcomeUnknown = "outcome_unknown"
    /// iOS ended the background time (or the bound passed while the app was stopped) before the send: nothing was sent.
    case expiredBeforeSend = "expired_before_send"
    /// iOS ended the background time after the hand-over, before a sent report: it may or may not go out.
    case expiredAfterSend = "expired_after_send"

    public enum Notice: Equatable, Sendable {
        /// No notice: sent, or nothing typed, a duplicate, or the pairing's data is gone.
        case none
        /// "Not sent": nothing went out; a tap opens the composer with the draft.
        case notSent
        /// "Not confirmed": it may have gone out; a tap opens the composer with the draft and the person checks first.
        case unconfirmed
    }

    /// Which notice the person gets: never a silent loss, never a resend without their tap, and "Not sent" only when
    /// nothing can have gone out.
    public var notice: Notice {
        switch self {
        case .sent, .emptyText, .duplicate, .forgotten: return .none
        case .noSession, .noConversation, .simUnknown, .simUnavailable, .refusedLocally, .refused, .expiredBeforeSend:
            return .notSent
        case .noAnswer, .outcomeUnknown, .notReported, .failedAfterSubmit, .expiredAfterSend: return .unconfirmed
        }
    }

    /// The outcome an operation's phase settles; nil while it may still be reported sent (no answer yet, ACCEPTED,
    /// SUBMITTED). [progressed]: it was seen SUBMITTED (or later) or the gateway counted a segment sent.
    public static func settled(_ phase: OperationPhase, progressed: Bool) -> ReplyOutcome? {
        switch phase {
        case .sentReported, .deliveryReported, .completed: return .sent
        case .sending, .accepted, .submitted: return nil
        case .refused: return .refused
        case .failed(let issue):
            // FAILED is "not sent" only when it provably came before the submission (the gateway's codes for that:
            // WireMapping.errorFor NOT_SUBMITTED and INTERRUPTED_BEFORE_SUBMIT) and nothing was seen submitted.
            return !progressed && Self.failedBeforeSubmission.contains(issue) ? .refused : .failedAfterSubmit
        case .notSent: return .noSession
        case .outcomeUnknown: return .outcomeUnknown
        case .noAnswer: return .noAnswer
        }
    }

    static let failedBeforeSubmission: Set<CommandIssue> = [.invalidTarget, .gatewayStorageUnavailable]
}

/// The SIM a reply goes out on: the one the text came in on, never the default SMS SIM.
public enum ReplySim: Equatable, Sendable {
    case use(Data)
    /// The gateway did not say, and the Android phone has several SIMs (or none).
    case unknown
    /// The text's SIM is not among the Android phone's SIMs now.
    case unavailable

    /// [notice]: the SIM the text came in on (empty: unknown); [listed]: the SIMs of the latest `device_status`. A text
    /// whose SIM is unknown goes out on the only SIM when there is exactly one.
    public static func choose(notice: Data, listed: [Data]) -> ReplySim {
        if !notice.isEmpty { return listed.contains(notice) ? .use(notice) : .unavailable }
        return listed.count == 1 ? .use(listed[0]) : .unknown
    }
}

/// The reply handler's bounded wait (NF-2): run under a background task, it waits at most `sessionWaitMs` for an
/// authenticated session with the Android phone's status and the sender's exact address (asking the gateway once for
/// the text's row when this iPhone no longer holds it), sends exactly one `sms_send` on the text's SIM, then waits at
/// most `answerWaitMs` for a sent report. Both bounds together stay well under the time iOS gives a background task
/// (about 30 s); nothing keeps the app awake beyond them. The plan never asks for a second send, never sends at or after
/// its bound (times come from a clock that counts sleep: a wake hours later finds the bound passed), never after
/// `expire` (iOS ended the background time) and never for another pairing than the one it began in.
public struct ReplyPlan: Sendable {
    /// For the session (reconnect and handshake), the Android phone's status and the sender's address.
    public static let sessionWaitMs: UInt64 = 10_000
    /// For the sent report after the hand-over (ACCEPTED and SUBMITTED come first, then SENT_REPORTED).
    public static let answerWaitMs: UInt64 = 12_000

    /// What the app holds now.
    public struct Facts: Equatable, Sendable {
        /// The pairing the app holds now (counts Unpair and new pairings).
        public var pairing: Int
        /// The stored pairing's authenticated session is up (`CommandClient.connected`).
        public var connected: Bool
        /// Its `device_status` arrived (which features it serves, its SIMs).
        public var statusKnown: Bool
        /// Where the reply goes (`ConversationTokens.destination`).
        public var destination: ReplyDestination
        /// The SIMs of the latest `device_status`.
        public var sims: [Data]
        /// The phase of the plan's operation (`operationID`) as the client holds it; nil before the send, or when the
        /// client no longer holds it (Unpair or a new pairing).
        public var phase: OperationPhase?
        /// The operation's segments the gateway counted sent.
        public var segmentsSent: UInt32

        public init(pairing: Int = 0, connected: Bool, statusKnown: Bool, destination: ReplyDestination, sims: [Data],
                    phase: OperationPhase? = nil, segmentsSent: UInt32 = 0) {
            self.pairing = pairing
            self.connected = connected
            self.statusKnown = statusKnown
            self.destination = destination
            self.sims = sims
            self.phase = phase
            self.segmentsSent = segmentsSent
        }
    }

    public enum Step: Equatable, Sendable {
        /// Wait for a change of the client or the store, at most until [untilMs]; then ask `next` again.
        case wait(untilMs: UInt64)
        /// Ask the gateway once for the text's row (`requestFetch`), then ask `next` again.
        case fetchMessage
        /// Send exactly one `sms_send` in this same step (no wait in between) and report it with `sent`.
        case send(to: String, simRef: Data)
        case finish(ReplyOutcome)
    }

    private enum State: Equatable, Sendable {
        case waiting(fetchAsked: Bool)
        case sending
        case handed(untilMs: UInt64)
        case finished(ReplyOutcome)
    }

    public let startedMs: UInt64
    /// The SIM the text came in on (the route's), empty when unknown.
    public let noticeSim: Data
    /// The pairing the reply began in.
    public let pairing: Int
    /// The operation of the one `sms_send`, once handed to the client.
    public private(set) var operationID: Data?
    private var state = State.waiting(fetchAsked: false)
    /// The operation was seen SUBMITTED or later.
    private var submittedSeen = false

    /// [startedMs]: when the action arrived, on a clock that counts sleep; [pairing]: the app's pairing then.
    public init(startedMs: UInt64, noticeSim: Data, pairing: Int = 0) {
        self.startedMs = startedMs
        self.noticeSim = noticeSim
        self.pairing = pairing
    }

    public var sessionDeadlineMs: UInt64 { startedMs + Self.sessionWaitMs }

    public var isFinished: Bool {
        if case .finished = state { return true }
        return false
    }

    public mutating func next(nowMs: UInt64, facts: Facts) -> Step {
        if case .finished(let o) = state { return .finish(o) }
        // Unpair or a new pairing since the reply began: nothing of the earlier pairing is sent.
        if facts.pairing != pairing { return finish(.forgotten) }
        switch state {
        case .finished(let o):
            return .finish(o)
        case .sending:
            // `send` was given and not reported: never a second send; the outcome is not known.
            return finish(.outcomeUnknown)
        case .waiting(let fetchAsked):
            let deadline = sessionDeadlineMs
            let ready = facts.connected && facts.statusKnown
            if nowMs >= deadline {
                // Never a send at or after the bound, whatever the app holds now (it may have been stopped meanwhile).
                if !ready { return finish(.noSession) }
                if case .address = facts.destination { return finish(.expiredBeforeSend) }
                return finish(.noConversation)
            }
            guard ready else { return .wait(untilMs: deadline) }
            let to: String
            switch facts.destination {
            case .address(let a):
                to = a
            case .awaitingRow:
                if !fetchAsked {
                    state = .waiting(fetchAsked: true)
                    return .fetchMessage
                }
                return .wait(untilMs: deadline)
            case .unknown:
                return .wait(untilMs: deadline) // a sync may still bring the sender's texts
            }
            switch ReplySim.choose(notice: noticeSim, listed: facts.sims) {
            case .use(let sim):
                state = .sending
                return .send(to: to, simRef: sim)
            case .unknown: return finish(.simUnknown)
            case .unavailable: return finish(.simUnavailable)
            }
        case .handed(let until):
            guard let phase = facts.phase else { return finish(.forgotten) }
            if Self.isSubmittedOrLater(phase) { submittedSeen = true }
            if let o = ReplyOutcome.settled(phase, progressed: submittedSeen || facts.segmentsSent > 0) {
                return finish(o)
            }
            guard nowMs >= until else { return .wait(untilMs: until) }
            return finish(phase == .sending ? .noAnswer : .notReported)
        }
    }

    /// The app's report of the `send` step: the client's result.
    public mutating func sent(_ result: Result<Data, CommandIssue>, nowMs: UInt64) -> Step {
        guard state == .sending else {
            if case .finished(let o) = state { return .finish(o) }
            return finish(.outcomeUnknown)
        }
        switch result {
        case .failure(let issue):
            return finish(issue == .notConnected || issue == .protocolTooOld ? .noSession : .refusedLocally)
        case .success(let op):
            operationID = op
            let until = nowMs + Self.answerWaitMs
            state = .handed(untilMs: until)
            return .wait(untilMs: until)
        }
    }

    /// iOS ends the reply's background time: the reply ends now. Before the hand-over nothing was sent ("Not sent");
    /// after it, a settled phase decides, else it is not confirmed. Nil when the plan had already finished (its outcome
    /// was reported then). Afterwards `next` only finishes: nothing is sent after the expiry.
    public mutating func expire(phase: OperationPhase?, segmentsSent: UInt32) -> ReplyOutcome? {
        let o: ReplyOutcome
        switch state {
        case .finished:
            return nil
        case .waiting:
            o = .expiredBeforeSend
        case .sending:
            o = .expiredAfterSend
        case .handed:
            if let phase {
                if Self.isSubmittedOrLater(phase) { submittedSeen = true }
                o = ReplyOutcome.settled(phase, progressed: submittedSeen || segmentsSent > 0) ?? .expiredAfterSend
            } else {
                o = .forgotten
            }
        }
        state = .finished(o) // no send after the expiry
        return o
    }

    /// Unpair or a new pairing during the reply: it ends without a notice.
    public mutating func forget() -> Step { finish(.forgotten) }

    private mutating func finish(_ o: ReplyOutcome) -> Step {
        if case .finished(let done) = state { return .finish(done) }
        state = .finished(o)
        return .finish(o)
    }

    private static func isSubmittedOrLater(_ phase: OperationPhase) -> Bool {
        switch phase {
        case .submitted, .sentReported, .deliveryReported, .completed, .outcomeUnknown: return true
        default: return false
        }
    }
}
