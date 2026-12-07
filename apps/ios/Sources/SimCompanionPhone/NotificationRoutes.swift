// NF-2 (docs/product/NATIVE-FEEL.md): reply, open and group from the text notification. The pure part, host-tested:
// the category and action identifiers, one thread per conversation, the user info of an SMS notice and its parsing, the
// opaque conversation token, the reply's dedupe, its bounded wait and its outcome classes. The app (`LocalNotifier`,
// `PhoneCenter`, the notification delegate) only applies what these say.
//
// Nothing here puts a number, a text or a name in a notification's identifier, thread or user info: they carry an
// opaque conversation token (a keyed digest of the conversation id, `ConversationTokens`), the gateway message id and
// the SIM reference (`sim_ref`, the gateway's opaque SIM id). Log words (`ReplyOutcome.rawValue`) are classes only.

import Foundation
import SimCompanionCommands
import SimCompanionProtocol

/// The identifiers of the SMS notification category, its Reply action, and the notices' threads and identifiers.
public enum NotificationRoutes {
    /// The category of a received SMS whose sender can get a reply (`NumberShape.canReply`): one Reply action. Notices of
    /// other senders (alphanumeric, short codes) and of a conversation without a token carry no category, so no Reply
    /// that could only fail is offered. No "Mark as read" action: the iPhone has no read state yet (NF-3).
    public static let smsCategory = "sc.sms"
    /// The Reply action (`UNTextInputNotificationAction`).
    public static let replyAction = "sc.sms.reply"

    /// NATIVE-FEEL §9 Q1, an open owner question: may a reply be sent from a locked iPhone (as Messages allows), or only
    /// after an unlock? Until the owner answers, the safe default: iOS asks for an unlock before the reply runs (the app
    /// maps true to `UNNotificationActionOptions.authenticationRequired`). False would let a locked iPhone send an SMS on
    /// the Android phone's SIM. This one constant is the whole switch.
    public static let replyRequiresUnlock = true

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

/// The opaque token of a conversation: the first 16 bytes of a keyed digest of its id (`Conversation.id`, i.e.
/// `PhoneFormat.matchKey` of the address), in lower-case hex. Without the key it cannot be turned back into the number,
/// even by trying every number (the app's key: `NoticeKeyFile`, its digest HMAC-SHA256). Notices of one conversation
/// share it whatever the address's format, so they stack together and a tap or a reply finds the conversation again.
public struct ConversationTokens {
    public static let tokenBytes = 16
    /// Domain separation: these digests are used for nothing else.
    static let domain = "sc-nf2-conversation-v1:"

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

    /// 32 lower-case hex characters.
    public static func isToken(_ s: String) -> Bool {
        s.utf8.count == tokenBytes * 2 && s.utf8.allSatisfy(NotificationRoutes.isLowerHex)
    }

    /// The address a reply to [route] goes to, from what this iPhone holds now; nil when it holds neither the message
    /// nor its conversation. The message replied to counts only while its conversation still has the route's token
    /// (the Android SMS table can reuse the id of a deleted newest row for another sender's text); else the held
    /// conversation with that token (newest first). Without a token in the route: nil (no reply without it).
    public func destination(for route: SmsNoticeRoute, message: SCv1_SmsMessage?, conversations: [Conversation]) -> String? {
        guard let want = route.conversation else { return nil }
        if let m = message, m.id == route.messageID, token(address: m.address) == want { return m.address }
        return conversations.first { token(conversationID: $0.id) == want }?.address
    }

    /// The held conversation with [token] (a tap on a notice opens it).
    public func conversation(_ token: String?, in conversations: [Conversation]) -> Conversation? {
        guard let token else { return nil }
        return conversations.first { self.token(conversationID: $0.id) == token }
    }
}

/// Where a tap or a reply on an SMS notice, or a tap on a "Not sent" notice, goes. Its user info holds exactly three
/// values: the conversation token (absent when none could be made), the gateway message id and the SIM the text came in
/// on (`sim_ref` hex; empty when the gateway did not say). The kind comes from the notice's identifier.
public struct SmsNoticeRoute: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        /// A received SMS (`sms-<gateway id>`).
        case message = "sms"
        /// A reply that was not sent or not confirmed (`sms-reply-<gateway id>-<nonce>`); its body is the draft.
        case notSent = "sms_not_sent"
    }

    public let kind: Kind
    /// The conversation's token (`ConversationTokens`), nil when none could be made.
    public let conversation: String?
    /// The gateway id of the received text (for a "Not sent" notice: of the text replied to).
    public let messageID: UInt64
    /// The SIM the text came in on, empty when unknown.
    public let simRef: Data

    static let conversationKey = "sc_conversation"
    static let messageKey = "sc_message"
    static let simKey = "sc_sim"

    /// Nil unless [conversation] is a token or nil, [messageID] is at least 1 and [simRef] is empty or 8 to 16 bytes.
    public init?(kind: Kind, conversation: String?, messageID: UInt64, simRef: Data) {
        if let conversation, !ConversationTokens.isToken(conversation) { return nil }
        guard messageID >= 1, simRef.isEmpty
                || (CatalogueLimits.minRefBytes...CatalogueLimits.maxRefBytes).contains(simRef.count) else { return nil }
        self.kind = kind
        self.conversation = conversation
        self.messageID = messageID
        self.simRef = simRef
    }

    /// The same route for the "Not sent" notice of a reply to it.
    public var notSent: SmsNoticeRoute {
        SmsNoticeRoute(kind: .notSent, conversation: conversation, messageID: messageID, simRef: simRef)!
    }

    /// The notice's `userInfo`: ids only, never a number, a text or a name.
    public var userInfo: [AnyHashable: Any] {
        var info: [AnyHashable: Any] = [Self.messageKey: String(messageID), Self.simKey: NotificationRoutes.hex(simRef)]
        if let conversation { info[Self.conversationKey] = conversation }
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
        return SmsNoticeRoute(kind: kind, conversation: conversation, messageID: id, simRef: sim)
    }
}

/// One reply per notification response: iOS may deliver one action twice (a relaunch while the first was handled). A
/// response is claimed by its notification request id, its action id and a fingerprint of its text (this process's
/// seeded hash: the text itself is not kept), so a repeated delivery sends nothing more, and every claim lives for the
/// process (at most `capacity`, oldest dropped first).
public struct ReplyDedupe: Sendable {
    public static let capacity = 64

    private struct Key: Equatable, Sendable {
        let request: String
        let action: String
        let text: Int
    }

    private var claimed: [Key] = []

    public init() {}

    /// True the first time this response is seen; false when it was claimed before.
    public mutating func claim(requestID: String, actionID: String, text: String) -> Bool {
        var h = Hasher()
        h.combine(text)
        let key = Key(request: requestID, action: actionID, text: h.finalize())
        guard !claimed.contains(key) else { return false }
        claimed.append(key)
        if claimed.count > Self.capacity { claimed.removeFirst(claimed.count - Self.capacity) }
        return true
    }

    /// Unpair or a new pairing: the earlier pairing's responses are forgotten.
    public mutating func forgetAll() { claimed.removeAll() }
}

/// How a reply from a notification ended; the raw value is the log's outcome class (no text, number or id).
public enum ReplyOutcome: String, Equatable, Sendable, CaseIterable {
    /// The Android phone accepted the `sms_send` (ACCEPTED or a later state).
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
    /// Neither the text replied to nor its conversation could be found within the wait: nothing was sent.
    case noConversation = "no_conversation"
    /// The gateway did not say which SIM the text came in on and the Android phone has several: nothing was sent (the
    /// person picks one in the composer).
    case simUnknown = "sim_unknown"
    /// The text's SIM is not among the Android phone's SIMs now: nothing was sent.
    case simUnavailable = "sim_unavailable"
    /// This iPhone refused the command (text too long, feature not served, …): nothing was sent.
    case refusedLocally = "refused_locally"
    /// The Android phone refused or failed it.
    case refused
    /// Handed to the link, no answer within `ReplyPlan.answerWaitMs`: it may or may not have been sent.
    case noAnswer = "no_answer"
    /// The gateway reported OUTCOME_UNKNOWN, or the client's own deadline passed: it may or may not have been sent.
    case outcomeUnknown = "outcome_unknown"

    public enum Notice: Equatable, Sendable {
        /// No notice: sent, or nothing typed, a duplicate, or the pairing's data is gone.
        case none
        /// "Not sent": nothing went out; a tap opens the composer with the draft.
        case notSent
        /// "Not confirmed": it may have gone out; a tap opens the composer with the draft and the person checks first.
        case unconfirmed
    }

    /// Which notice the person gets: never a silent loss, never a resend without their tap.
    public var notice: Notice {
        switch self {
        case .sent, .emptyText, .duplicate, .forgotten: return .none
        case .noSession, .noConversation, .simUnknown, .simUnavailable, .refusedLocally, .refused: return .notSent
        case .noAnswer, .outcomeUnknown: return .unconfirmed
        }
    }

    /// The outcome an operation's phase settles; nil while it still waits for the Android phone's first answer.
    public static func of(_ phase: OperationPhase) -> ReplyOutcome? {
        switch phase {
        case .sending: return nil
        case .accepted, .submitted, .sentReported, .deliveryReported, .completed: return .sent
        case .failed, .refused: return .refused
        case .notSent: return .noSession
        case .outcomeUnknown: return .outcomeUnknown
        case .noAnswer: return .noAnswer
        }
    }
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
/// authenticated session with the Android phone's status and the conversation's address (asking the gateway once for
/// the text's row when this iPhone no longer holds it), sends exactly one `sms_send` on the text's SIM, then waits at
/// most `answerWaitMs` for the gateway's first answer. Both bounds together stay well under the time iOS gives a
/// background task (about 30 s); nothing keeps the app awake beyond them. The plan never asks for a second send.
public struct ReplyPlan: Sendable {
    /// For the session (reconnect and handshake), the Android phone's status and the conversation's row.
    public static let sessionWaitMs: UInt64 = 10_000
    /// For the gateway's first answer to the `sms_send` (shorter than the client's own first-answer deadline).
    public static let answerWaitMs: UInt64 = 6_000

    /// What the app holds now.
    public struct Facts: Equatable, Sendable {
        /// The stored pairing's authenticated session is up (`CommandClient.connected`).
        public var connected: Bool
        /// Its `device_status` arrived (which features it serves, its SIMs).
        public var statusKnown: Bool
        /// The address the reply goes to (`ConversationTokens.destination`), nil while unknown.
        public var destination: String?
        /// The SIMs of the latest `device_status`.
        public var sims: [Data]
        /// The phase of the plan's operation (`operationID`) as the client holds it; nil before the send, or when the
        /// client no longer holds it (Unpair or a new pairing).
        public var phase: OperationPhase?

        public init(connected: Bool, statusKnown: Bool, destination: String?, sims: [Data], phase: OperationPhase? = nil) {
            self.connected = connected
            self.statusKnown = statusKnown
            self.destination = destination
            self.sims = sims
            self.phase = phase
        }
    }

    public enum Step: Equatable, Sendable {
        /// Wait for a change of the client or the store, at most until [untilMs]; then ask `next` again.
        case wait(untilMs: UInt64)
        /// Ask the gateway once for the text's row (`requestFetch`), then ask `next` again.
        case fetchMessage
        /// Send exactly one `sms_send` and report it with `sent`.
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
    /// The operation of the one `sms_send`, once handed to the client.
    public private(set) var operationID: Data?
    private var state = State.waiting(fetchAsked: false)

    /// [startedMs]: monotonic time when the action arrived.
    public init(startedMs: UInt64, noticeSim: Data) {
        self.startedMs = startedMs
        self.noticeSim = noticeSim
    }

    public var sessionDeadlineMs: UInt64 { startedMs + Self.sessionWaitMs }

    public mutating func next(nowMs: UInt64, facts: Facts) -> Step {
        switch state {
        case .finished(let o):
            return .finish(o)
        case .sending:
            // `send` was given and not reported: never a second send; the outcome is not known.
            return finish(.outcomeUnknown)
        case .waiting(let fetchAsked):
            let deadline = sessionDeadlineMs
            guard facts.connected, facts.statusKnown else {
                return nowMs >= deadline ? finish(.noSession) : .wait(untilMs: deadline)
            }
            guard let to = facts.destination else {
                if nowMs >= deadline { return finish(.noConversation) }
                if !fetchAsked {
                    state = .waiting(fetchAsked: true)
                    return .fetchMessage
                }
                return .wait(untilMs: deadline)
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
            if let o = ReplyOutcome.of(phase) { return finish(o) }
            return nowMs >= until ? finish(.noAnswer) : .wait(untilMs: until)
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

    /// Unpair or a new pairing during the reply: it ends without a notice.
    public mutating func forget() -> Step { finish(.forgotten) }

    private mutating func finish(_ o: ReplyOutcome) -> Step {
        if case .finished(let done) = state { return .finish(done) }
        state = .finished(o)
        return .finish(o)
    }
}
