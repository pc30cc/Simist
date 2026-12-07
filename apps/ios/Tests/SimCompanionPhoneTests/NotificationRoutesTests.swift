// Host tests of NF-2's pure routes (NotificationRoutes.swift, NoticeKeyFile.swift): the thread per conversation, the
// notice's user info and its parsing, the reply's destination, dedupe, SIM, bounded wait, expiry and outcome classes.
// Fictional +1 555 0100 xx numbers (and the same digits under the unassigned country code +999) and invented texts only.
// The keyed digest is a stand-in (the app's is HMAC-SHA256 from CryptoKit, not on Linux).

import Foundation
import SimCompanionCommands
import SimCompanionPhone
import SimCompanionProtocol
import Testing
#if canImport(UserNotifications)
import UserNotifications
#endif

/// A deterministic keyed stand-in digest (FNV-1a rounds, 32 bytes): only for these tests.
private func standInMac(key: UInt8) -> (Data) -> Data {
    { data in
        var h: UInt64 = 0xcbf2_9ce4_8422_2325 ^ UInt64(key)
        var out = Data()
        for round in 0..<4 {
            for b in data { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01b3 }
            h = (h ^ UInt64(round + 1)) &* 0x0000_0100_0000_01b3
            withUnsafeBytes(of: h.bigEndian) { out.append(contentsOf: $0) }
        }
        return out
    }
}

private var tokens: ConversationTokens { ConversationTokens(mac: standInMac(key: 7)) }
private let simA = Data(repeating: 0xA1, count: 8)
private let simB = Data(repeating: 0xB2, count: 12)
private let alice = "+15550100042" // fictional
private let bob = "+15550100077" // fictional
/// The same last ten digits as `alice` under +999 (a country code ITU-T keeps unassigned): one conversation (the match
/// key keeps ten digits), another person.
private let twin = "+9995550100042"
private let date1 = Date(timeIntervalSince1970: 1_800_000_000)
private let date2 = Date(timeIntervalSince1970: 1_800_000_600)

private func route(_ kind: SmsNoticeRoute.Kind = .message, address: String = alice, id: UInt64 = 41,
                   sim: Data = simA) -> SmsNoticeRoute {
    SmsNoticeRoute(kind: kind, conversation: tokens.token(address: address), sender: tokens.sender(address: address),
                   messageID: id, simRef: sim)!
}

private func sms(_ id: UInt64, from address: String, sim: Data = simA) -> SCv1_SmsMessage {
    var m = SCv1_SmsMessage()
    m.id = id
    m.address = address
    m.box = .inbox
    m.body = "Invented text \(id)"
    m.timestampMs = 1_000 + id
    m.simRef = sim
    return m
}

/// The conversations a store holds after one received text from each of [addresses] (later ones newer).
private func held(_ addresses: String...) -> [Conversation] {
    let store = ConversationStore()
    for (i, a) in addresses.enumerated() {
        var ev = SCv1_SmsEvent()
        ev.kind = .received
        ev.message = sms(UInt64(100 + i), from: a)
        ev.eventSeq = UInt64(i + 1)
        var e = SCv1_Envelope()
        e.smsEvent = ev
        store.observe(e, authenticated: true)
    }
    return store.conversations
}

@Suite struct NotificationRoutesTests {
    @Test func theReplyNeedsAnUnlockUnlessThePersonTurnedLockScreenReplyOn() {
        // Owner decision D27 (NATIVE-FEEL §9 Q1): a setting, off by default; off, iOS asks for an unlock before a reply.
        #expect(!NotificationRoutes.lockScreenReplyDefault)
        let store = MemoryKeyValueStore()
        let s = IntegrationSettings(store: store)
        #expect(!s.lockScreenReply, "off until the person turns it on")
        #expect(NotificationRoutes.replyActionOptions(lockScreenReply: s.lockScreenReply) == [.authenticationRequired])
        #expect(NotificationRoutes.replyActionOptions(lockScreenReply: false) == [.authenticationRequired])
        #expect(NotificationRoutes.replyActionOptions(lockScreenReply: true).isEmpty)
        s.lockScreenReply = true
        #expect(s.lockScreenReply)
        #expect(store.values[IntegrationSettings.lockScreenReplyKey] as? Bool == true)
        #expect(NotificationRoutes.replyActionOptions(lockScreenReply: s.lockScreenReply).isEmpty)
        s.lockScreenReply = false
        #expect(NotificationRoutes.replyActionOptions(lockScreenReply: s.lockScreenReply) == [.authenticationRequired])
        // Anything but a stored Bool reads off.
        for v in ["true", 1, "YES"] as [Any] {
            #expect(!IntegrationSettings(store: MemoryKeyValueStore([IntegrationSettings.lockScreenReplyKey: v])).lockScreenReply)
        }
        #if canImport(UserNotifications)
        // The options iOS gets (built and checked where the framework exists: the macOS CI job).
        #expect(NotificationRoutes.replyNotificationOptions(lockScreenReply: false) == .authenticationRequired)
        #expect(NotificationRoutes.replyNotificationOptions(lockScreenReply: true) == [])
        #endif
        #expect(NotificationRoutes.smsCategory == "sc.sms")
        #expect(NotificationRoutes.replyAction == "sc.sms.reply")
    }

    @Test func oneThreadPerConversationWhateverTheAddressFormat() throws {
        let a1 = NotificationRoutes.threadIdentifier(tokens.token(address: alice))
        let a2 = NotificationRoutes.threadIdentifier(tokens.token(address: "555-010-0042"))
        let b = NotificationRoutes.threadIdentifier(tokens.token(address: bob))
        #expect(a1 == a2)
        #expect(a1 != b)
        #expect(a1.hasPrefix("sms-c-") && a1.count == 6 + 32)
        for t in [a1, b] {
            #expect(!t.contains("5550100042") && !t.contains("5550100077") && !t.contains("0042"),
                    "never the number in clear")
        }
        // Missed calls and calls keep their own threads (LocalNotifier); a notice without a token keeps the shared one.
        #expect(NotificationRoutes.threadIdentifier(nil) == "messages")
        #expect(NotificationRoutes.threadIdentifier("not-a-token") == "messages")
        #expect(NotificationRoutes.threadIdentifier(String(repeating: "A", count: 32)) == "messages")
        #expect(a1 != "messages" && a1 != "missed-calls" && a1 != "calls")
    }

    @Test func theTokenIsOpaqueAndDependsOnTheKey() throws {
        let t = try #require(tokens.token(address: alice))
        #expect(ConversationTokens.isToken(t))
        #expect(t != tokens.token(address: bob))
        #expect(t != ConversationTokens(mac: standInMac(key: 8)).token(address: alice), "another key, another token")
        // An alphanumeric sender has a conversation too.
        #expect(ConversationTokens.isToken(tokens.token(address: "ExampleBank") ?? ""))
        // A digest shorter than a token makes none.
        #expect(ConversationTokens(mac: { _ in Data(count: 15) }).token(address: alice) == nil)
        #expect(ConversationTokens(mac: { _ in Data(count: 15) }).sender(address: alice) == nil)
        // The digest sees the conversation id (the match key), never the address as typed.
        var seen: [Data] = []
        _ = ConversationTokens(mac: { seen.append($0); return Data(count: 32) }).token(address: "+1 (555) 010-0042")
        #expect(seen == [Data("sc-nf2-conversation-v1:n:5550100042".utf8)])
    }

    @Test func theSenderDigestTellsLookAlikeNumbersApart() throws {
        // One conversation (the last ten digits), two senders.
        #expect(tokens.token(address: alice) == tokens.token(address: twin))
        let s = try #require(tokens.sender(address: alice))
        #expect(ConversationTokens.isToken(s))
        #expect(s != tokens.sender(address: twin))
        #expect(s != tokens.token(address: alice), "another domain than the token")
        // The same number with separators is the same sender; without its country code it is not.
        #expect(tokens.sender(address: "+1 (555) 010-0042") == s)
        #expect(tokens.sender(address: "5550100042") != s)
        // The digest sees the full number, in its own domain.
        var seen: [Data] = []
        _ = ConversationTokens(mac: { seen.append($0); return Data(count: 32) }).sender(address: "+1 (555) 010-0042")
        #expect(seen == [Data("sc-nf2-sender-v1:n:+15550100042".utf8)])
    }

    @Test func theUserInfoHoldsTokensTheMessageIdAndTheSimOnly() throws {
        let r = route(id: 41)
        let info = r.userInfo
        #expect(Set(info.keys.compactMap { $0.base as? String }) == ["sc_conversation", "sc_sender", "sc_message", "sc_sim"])
        #expect(info["sc_message"] as? String == "41")
        #expect(info["sc_sim"] as? String == String(repeating: "a1", count: 8))
        #expect(info["sc_conversation"] as? String == tokens.token(address: alice))
        #expect(info["sc_sender"] as? String == tokens.sender(address: alice))
        for v in info.values {
            let s = try #require(v as? String)
            #expect(!s.contains("5550100042") && !s.contains("Invented"))
        }
        #expect(r.canReply)
        // Without tokens: two keys, and no Reply.
        let bare = try #require(SmsNoticeRoute(kind: .message, conversation: nil, messageID: 9, simRef: Data()))
        #expect(Set(bare.userInfo.keys.compactMap { $0.base as? String }) == ["sc_message", "sc_sim"])
        #expect(SmsNoticeRoute.parse(identifier: "sms-9", userInfo: bare.userInfo) == bare)
        #expect(!bare.canReply)
        let noSender = try #require(SmsNoticeRoute(kind: .message, conversation: r.conversation, messageID: 9,
                                                   simRef: Data()))
        #expect(!noSender.canReply, "a reply needs the sender digest")
        // A reply notice adds its class word (review round 4), nothing else.
        #expect(r.replyClass == nil)
        for (c, word) in [(SmsNoticeRoute.ReplyClass.notSent, "not_sent"), (.unconfirmed, "unconfirmed")] {
            let ri = r.reply(c).userInfo
            #expect(Set(ri.keys.compactMap { $0.base as? String })
                    == ["sc_conversation", "sc_sender", "sc_message", "sc_sim", "sc_reply"])
            #expect(ri["sc_reply"] as? String == word)
        }
    }

    @Test func aNoticeIsParsedBackFromItsIdentifierAndUserInfo() throws {
        let r = route(id: 41)
        #expect(SmsNoticeRoute.parse(identifier: "sms-41", userInfo: r.userInfo) == r)
        let ns = r.reply(.notSent)
        #expect(ns.kind == .notSent && ns.conversation == r.conversation && ns.sender == r.sender && ns.messageID == 41
                && ns.simRef == simA && ns.replyClass == .notSent)
        let id = NotificationRoutes.notSentIdentifier(messageID: 41, nonce: 0xbeef)
        #expect(id == "sms-reply-41-0000beef")
        #expect(SmsNoticeRoute.parse(identifier: id, userInfo: ns.userInfo) == ns)
        let nc = r.reply(.unconfirmed)
        #expect(SmsNoticeRoute.parse(identifier: id, userInfo: nc.userInfo) == nc)
        #expect(nc.replyClass == .unconfirmed && nc != ns)
        // A reply notice of an earlier build (no class): "Not confirmed", the safe side; a received SMS has no class.
        var old = ns.userInfo
        old["sc_reply"] = nil
        #expect(SmsNoticeRoute.parse(identifier: id, userInfo: old)?.replyClass == .unconfirmed)
        #expect(SmsNoticeRoute.parse(identifier: "sms-41", userInfo: ns.userInfo)?.replyClass == nil)
        // A damaged class is not a route.
        for bad in [7, "sent", "NOT_SENT"] as [Any] {
            var b = ns.userInfo
            b["sc_reply"] = bad
            #expect(SmsNoticeRoute.parse(identifier: id, userInfo: b) == nil)
        }
        #expect(NotificationRoutes.notSentIdentifier(messageID: 41, nonce: 1) != id)
        // An empty SIM (the gateway did not say) round-trips.
        let noSim = route(id: 5, sim: Data())
        #expect(SmsNoticeRoute.parse(identifier: "sms-5", userInfo: noSim.userInfo) == noSim)
    }

    @Test func otherNoticesAndDamagedValuesAreNotRoutes() {
        let info = route(id: 41).userInfo
        for other in ["sms-more-41", "missed-0a0b0c", "call-incoming-0a0b0c", "sc-synthetic-1-2-3", "sms-041", "sms-",
                      "sms-reply-41", "sms-reply-41-xyz", "sms-reply-41-0000BEEF", "sms-reply-41-0000beef-1"] {
            #expect(SmsNoticeRoute.parse(identifier: other, userInfo: info) == nil, "\(other)")
        }
        // The identifier's gateway id must be the user info's.
        #expect(SmsNoticeRoute.parse(identifier: "sms-42", userInfo: info) == nil)
        #expect(SmsNoticeRoute.parse(identifier: "sms-reply-42-0000beef", userInfo: info) == nil)
        func damaged(_ key: String, _ value: Any?) -> [AnyHashable: Any] {
            var i = info
            i[key] = value
            return i
        }
        let bad: [[AnyHashable: Any]] = [
            damaged("sc_message", nil), damaged("sc_message", 41), damaged("sc_message", "+41"),
            damaged("sc_sim", nil), damaged("sc_sim", "a1a1"), damaged("sc_sim", "A1A1A1A1A1A1A1A1"),
            damaged("sc_sim", String(repeating: "a1", count: 17)), damaged("sc_sim", "a1a"),
            damaged("sc_conversation", 7), damaged("sc_conversation", alice),
            damaged("sc_conversation", String(repeating: "f", count: 31)),
            damaged("sc_sender", 7), damaged("sc_sender", alice), damaged("sc_sender", String(repeating: "F", count: 32)),
        ]
        for b in bad { #expect(SmsNoticeRoute.parse(identifier: "sms-41", userInfo: b) == nil) }
        #expect(SmsNoticeRoute(kind: .message, conversation: nil, messageID: 0, simRef: Data()) == nil)
        #expect(SmsNoticeRoute(kind: .message, conversation: "5550100042", messageID: 1, simRef: Data()) == nil)
        #expect(SmsNoticeRoute(kind: .message, conversation: nil, sender: "5550100042", messageID: 1, simRef: Data()) == nil)
        #expect(SmsNoticeRoute(kind: .message, conversation: nil, messageID: 1, simRef: Data(count: 7)) == nil)
        #expect(SmsNoticeRoute(kind: .message, conversation: nil, messageID: 1, simRef: Data(count: 17)) == nil)
    }

    @Test func theReplyGoesToTheConversationOfTheTokenNeverToAnotherSender() {
        let r = route(address: alice, id: 41)
        func dest(_ row: SCv1_SmsMessage?, gone: Bool = false, _ addresses: String...) -> ReplyDestination {
            tokens.destination(for: r, row: row, rowGone: gone, held: addresses)
        }
        // The text replied to is held: exactly its sender.
        #expect(dest(sms(41, from: alice)) == .address(alice))
        // The Android SMS table reused id 41 for a text of the look-alike number (same last ten digits, same
        // conversation): never that number; only an address of exactly the sender's, or nothing.
        #expect(dest(sms(41, from: twin), twin) == .unknown)
        #expect(dest(sms(41, from: twin), twin, alice) == .address(alice))
        // ... or for another conversation's text: the same.
        #expect(dest(sms(41, from: bob), bob) == .unknown)
        #expect(dest(sms(41, from: bob), bob, alice) == .address(alice))
        // Not held (iOS ended the app): wait for the gateway's answer to the fetch, whatever the conversation holds.
        #expect(dest(nil, alice, twin) == .awaitingRow)
        // The gateway said the row is gone: an exact match only; the look-alike or the same digits without the
        // country code are not the sender.
        #expect(dest(nil, gone: true, twin) == .unknown)
        #expect(dest(nil, gone: true, "5550100042") == .unknown)
        #expect(dest(nil, gone: true, twin, "+1 555 010 0042") == .address("+1 555 010 0042"))
        #expect(dest(nil, gone: true) == .unknown)
        // No tokens in the route: no reply.
        let bare = SmsNoticeRoute(kind: .message, conversation: nil, messageID: 41, simRef: simA)!
        #expect(tokens.destination(for: bare, row: sms(41, from: alice), rowGone: false, held: [alice]) == .unknown)
        let noSender = SmsNoticeRoute(kind: .message, conversation: r.conversation, messageID: 41, simRef: simA)!
        #expect(tokens.destination(for: noSender, row: sms(41, from: alice), rowGone: false, held: [alice]) == .unknown)
        // A tap finds the conversation by its token.
        #expect(tokens.conversation(r.conversation, in: held(bob, alice))?.address == alice)
        #expect(tokens.conversation(nil, in: held(alice)) == nil)
    }

    @Test func aRepeatedDeliveryOfOneResponseIsClaimedOnce() {
        var d = ReplyDedupe()
        let r = route(id: 41)
        let s1 = d.claim(requestID: "sms-41", actionID: "sc.sms.reply", delivered: date1, route: r, text: "On my way")
        #expect(s1)
        let s2 = d.claim(requestID: "sms-41", actionID: "sc.sms.reply", delivered: date1, route: r, text: "On my way")
        #expect(!s2, "iOS delivered it twice")
        let s3 = d.claim(requestID: "sms-41", actionID: "sc.sms.reply", delivered: date1, route: r, text: "Another reply")
        #expect(s3, "another text is not lost")
        let s4 = d.claim(requestID: "sms-42", actionID: "sc.sms.reply", delivered: date1, route: route(id: 42),
                         text: "On my way")
        #expect(s4)
        let s5 = d.claim(requestID: "sms-41", actionID: "other", delivered: date1, route: r, text: "On my way")
        #expect(s5)
        d.forgetAll()
        let s6 = d.claim(requestID: "sms-41", actionID: "sc.sms.reply", delivered: date1, route: r, text: "On my way")
        #expect(s6)
    }

    @Test func aReusedMessageIdIsNotADuplicate() {
        // The Android SMS table gave id 41 again to a later text: the notice has the same request id ("sms-41").
        var d = ReplyDedupe()
        let s1 = d.claim(requestID: "sms-41", actionID: "sc.sms.reply", delivered: date1, route: route(address: alice),
                         text: "OK")
        #expect(s1)
        // ... from another conversation: both replies go.
        let s2 = d.claim(requestID: "sms-41", actionID: "sc.sms.reply", delivered: date2, route: route(address: bob),
                         text: "OK")
        #expect(s2)
        // ... from the same person on the same SIM: the delivery date alone tells the two notices apart.
        let s3 = d.claim(requestID: "sms-41", actionID: "sc.sms.reply", delivered: date2, route: route(address: alice),
                         text: "OK")
        #expect(s3)
        // ... on another SIM.
        let s4 = d.claim(requestID: "sms-41", actionID: "sc.sms.reply", delivered: date1,
                         route: route(address: alice, sim: simB), text: "OK")
        #expect(s4)
        let s5 = d.claim(requestID: "sms-41", actionID: "sc.sms.reply", delivered: date2, route: route(address: bob),
                         text: "OK")
        #expect(!s5, "each of them still once")
    }

    @Test func theDedupeIsBoundedOldestFirst() {
        var d = ReplyDedupe()
        for i in 0...ReplyDedupe.capacity {
            let claimed = d.claim(requestID: "sms-\(i + 1)", actionID: "a", delivered: date1, route: route(id: UInt64(i + 1)),
                                  text: "t")
            #expect(claimed)
        }
        let n = UInt64(ReplyDedupe.capacity + 1)
        let s7 = d.claim(requestID: "sms-\(n)", actionID: "a", delivered: date1, route: route(id: n), text: "t")
        #expect(!s7)
        let s8 = d.claim(requestID: "sms-1", actionID: "a", delivered: date1, route: route(id: 1), text: "t")
        #expect(s8, "the oldest was dropped")
    }

    @Test func outcomeClassesAndTheirNotices() {
        #expect(ReplyOutcome.settled(.sending, progressed: false) == nil)
        // ACCEPTED and SUBMITTED are never a sent reply (MESSAGES.md §5.2).
        #expect(ReplyOutcome.settled(.accepted, progressed: false) == nil)
        #expect(ReplyOutcome.settled(.submitted, progressed: true) == nil)
        for p in [OperationPhase.sentReported, .deliveryReported, .completed] {
            #expect(ReplyOutcome.settled(p, progressed: true) == .sent)
        }
        #expect(ReplyOutcome.settled(.refused(.simUnavailable), progressed: false) == .refused)
        #expect(ReplyOutcome.settled(.failed(.invalidTarget), progressed: false) == .refused)
        #expect(ReplyOutcome.settled(.failed(.gatewayStorageUnavailable), progressed: false) == .refused)
        #expect(ReplyOutcome.settled(.failed(.invalidTarget), progressed: true) == .failedAfterSubmit)
        #expect(ReplyOutcome.settled(.failed(.carrierRejected), progressed: false) == .failedAfterSubmit,
                "a code that does not prove it was not submitted")
        #expect(ReplyOutcome.settled(.failed(.noService), progressed: false) == .failedAfterSubmit)
        #expect(ReplyOutcome.settled(.notSent(.notConnected), progressed: false) == .noSession)
        #expect(ReplyOutcome.settled(.outcomeUnknown, progressed: true) == .outcomeUnknown)
        #expect(ReplyOutcome.settled(.noAnswer, progressed: false) == .noAnswer)
        let expected: [ReplyOutcome: ReplyOutcome.Notice] = [
            .sent: .none, .emptyText: .none, .duplicate: .none, .forgotten: .none,
            .noSession: .notSent, .noConversation: .notSent, .simUnknown: .notSent, .simUnavailable: .notSent,
            .refusedLocally: .notSent, .refused: .notSent, .expiredBeforeSend: .notSent,
            .failedAfterSubmit: .unconfirmed, .notReported: .unconfirmed, .noAnswer: .unconfirmed,
            .outcomeUnknown: .unconfirmed, .expiredAfterSend: .unconfirmed,
        ]
        #expect(expected.count == ReplyOutcome.allCases.count)
        for o in ReplyOutcome.allCases { #expect(o.notice == expected[o], "\(o)") }
        // Log words are classes: lower case and underscores only.
        for o in ReplyOutcome.allCases {
            #expect(o.rawValue.utf8.allSatisfy { (97...122).contains($0) || $0 == 95 })
        }
    }

    @Test func theReplyUsesTheSimTheTextCameInOn() {
        #expect(ReplySim.choose(notice: simB, listed: [simA, simB]) == .use(simB), "not the default SMS SIM")
        #expect(ReplySim.choose(notice: simB, listed: [simA]) == .unavailable)
        #expect(ReplySim.choose(notice: simB, listed: []) == .unavailable)
        #expect(ReplySim.choose(notice: Data(), listed: [simA]) == .use(simA), "one SIM: the text came in on it")
        #expect(ReplySim.choose(notice: Data(), listed: [simA, simB]) == .unknown, "never a guess between SIMs")
        #expect(ReplySim.choose(notice: Data(), listed: []) == .unknown)
    }
}

@Suite struct ReplyPlanTests {
    private func facts(pairing: Int = 0, connected: Bool = true, status: Bool = true,
                       to: ReplyDestination = .address(alice), sims: [Data] = [simA, simB],
                       phase: OperationPhase? = nil, segmentsSent: UInt32 = 0) -> ReplyPlan.Facts {
        ReplyPlan.Facts(pairing: pairing, connected: connected, statusKnown: status, destination: to, sims: sims,
                        phase: phase, segmentsSent: segmentsSent)
    }

    /// A plan whose one send was handed to the client at 100 ms.
    private func handed() -> ReplyPlan {
        var p = ReplyPlan(startedMs: 0, noticeSim: simA)
        _ = p.next(nowMs: 0, facts: facts())
        _ = p.sent(.success(Data(count: 16)), nowMs: 100)
        return p
    }

    @Test func bothBoundsStayWellUnderTheBackgroundTime() {
        #expect(ReplyPlan.sessionWaitMs + ReplyPlan.answerWaitMs <= 22_000, "iOS gives about 30 s")
        #expect(ReplyPlan.answerWaitMs >= 10_000, "room for a real sent report after ACCEPTED and SUBMITTED")
        #expect(ReplyPlan.sessionWaitMs >= 5_000, "room for a reconnect and a handshake")
    }

    @Test func connectedItSendsOnceOnTheTextsSimAndWaitsForTheSentReport() {
        var p = ReplyPlan(startedMs: 1_000, noticeSim: simB)
        let s9 = p.next(nowMs: 1_000, facts: facts())
        #expect(s9 == .send(to: alice, simRef: simB))
        let op = Data(repeating: 9, count: 16)
        let s10 = p.sent(.success(op), nowMs: 1_200)
        let until = 1_200 + ReplyPlan.answerWaitMs
        #expect(s10 == .wait(untilMs: until))
        #expect(p.operationID == op)
        let s11 = p.next(nowMs: 1_500, facts: facts(phase: .sending))
        #expect(s11 == .wait(untilMs: until))
        let s12 = p.next(nowMs: 1_600, facts: facts(phase: .accepted))
        #expect(s12 == .wait(untilMs: until), "ACCEPTED is not sent")
        let s13 = p.next(nowMs: 1_700, facts: facts(phase: .submitted))
        #expect(s13 == .wait(untilMs: until), "SUBMITTED is not sent")
        let s14 = p.next(nowMs: 4_000, facts: facts(phase: .sentReported))
        #expect(s14 == .finish(.sent))
        let s15 = p.next(nowMs: 4_100, facts: facts(phase: .failed(.carrierRejected)))
        #expect(s15 == .finish(.sent), "finished stays")
    }

    @Test func acceptedOrSubmittedAtTheBoundIsNotConfirmed() {
        var p = handed()
        let until = 100 + ReplyPlan.answerWaitMs
        let s1 = p.next(nowMs: until - 1, facts: facts(phase: .accepted))
        #expect(s1 == .wait(untilMs: until))
        let s2 = p.next(nowMs: until, facts: facts(phase: .accepted))
        #expect(s2 == .finish(.notReported))
        #expect(ReplyOutcome.notReported.notice == .unconfirmed)
        var q = handed()
        let s3 = q.next(nowMs: until, facts: facts(phase: .submitted))
        #expect(s3 == .finish(.notReported))
        var r = handed()
        let s4 = r.next(nowMs: until, facts: facts(phase: .sending))
        #expect(s4 == .finish(.noAnswer))
    }

    @Test func aFailureAfterTheSubmissionIsNotConfirmed() {
        // FAILED after SUBMITTED (no signal, the carrier refused it): it may have gone out.
        var p = handed()
        let s1 = p.next(nowMs: 200, facts: facts(phase: .submitted))
        #expect(s1 == .wait(untilMs: 100 + ReplyPlan.answerWaitMs))
        let s2 = p.next(nowMs: 300, facts: facts(phase: .failed(.invalidTarget)))
        #expect(s2 == .finish(.failedAfterSubmit))
        // SUBMITTED not seen (two updates between two looks), but a segment counted sent.
        var q = handed()
        let s3 = q.next(nowMs: 300, facts: facts(phase: .failed(.invalidTarget), segmentsSent: 1))
        #expect(s3 == .finish(.failedAfterSubmit))
        // Neither seen, and a code that does not prove it came before the submission.
        var r = handed()
        let s4 = r.next(nowMs: 300, facts: facts(phase: .failed(.carrierRejected)))
        #expect(s4 == .finish(.failedAfterSubmit))
        // Only a failure provably before the submission is "Not sent".
        var t = handed()
        let s5 = t.next(nowMs: 300, facts: facts(phase: .failed(.invalidTarget)))
        #expect(s5 == .finish(.refused))
        #expect(ReplyOutcome.failedAfterSubmit.notice == .unconfirmed && ReplyOutcome.refused.notice == .notSent)
    }

    @Test func itNeverAsksForASecondSend() {
        var p = ReplyPlan(startedMs: 0, noticeSim: simA)
        let s14 = p.next(nowMs: 0, facts: facts())
        #expect(s14 == .send(to: alice, simRef: simA))
        // Asked again before the send was reported (or iOS woke it twice): no second send.
        let s15 = p.next(nowMs: 10, facts: facts())
        #expect(s15 == .finish(.outcomeUnknown))
        let s16 = p.next(nowMs: 20, facts: facts())
        #expect(s16 == .finish(.outcomeUnknown))
        let s17 = p.sent(.success(Data(count: 16)), nowMs: 30)
        #expect(s17 == .finish(.outcomeUnknown))
        var q = handed()
        for t in stride(from: UInt64(200), to: 40_000, by: 997) {
            if case .send = q.next(nowMs: t, facts: facts(phase: .accepted)) { Issue.record("a second send at \(t)") }
        }
    }

    @Test func withoutASessionItGivesUpAtTheBound() {
        var p = ReplyPlan(startedMs: 5_000, noticeSim: simA)
        let deadline = 5_000 + ReplyPlan.sessionWaitMs
        let s18 = p.next(nowMs: 5_000, facts: facts(connected: false))
        #expect(s18 == .wait(untilMs: deadline))
        let s19 = p.next(nowMs: deadline - 1, facts: facts(connected: false))
        #expect(s19 == .wait(untilMs: deadline))
        let s20 = p.next(nowMs: deadline, facts: facts(connected: false))
        #expect(s20 == .finish(.noSession))
        let s21 = p.next(nowMs: deadline + 1, facts: facts())
        #expect(s21 == .finish(.noSession), "never sent after giving up")
        // Connected, but the Android phone's status has not come: it waits for it, within the same bound.
        var q = ReplyPlan(startedMs: 0, noticeSim: simA)
        let s22 = q.next(nowMs: 0, facts: facts(status: false))
        #expect(s22 == .wait(untilMs: ReplyPlan.sessionWaitMs))
        let s23 = q.next(nowMs: 3_000, facts: facts())
        #expect(s23 == .send(to: alice, simRef: simA))
    }

    @Test func aWakeAfterTheBoundNeverSends() {
        // iOS stopped the app while it waited (the clock counts sleep): hours later the session is back, the row is
        // held, the SIM is listed, and still nothing is sent.
        var p = ReplyPlan(startedMs: 0, noticeSim: simA)
        let s1 = p.next(nowMs: 0, facts: facts(connected: false))
        #expect(s1 == .wait(untilMs: ReplyPlan.sessionWaitMs))
        let s2 = p.next(nowMs: 3 * 3_600_000, facts: facts())
        #expect(s2 == .finish(.expiredBeforeSend))
        #expect(ReplyOutcome.expiredBeforeSend.notice == .notSent)
        var q = ReplyPlan(startedMs: 0, noticeSim: simA)
        let s3 = q.next(nowMs: 3 * 3_600_000, facts: facts(to: .awaitingRow))
        #expect(s3 == .finish(.noConversation))
    }

    @Test func expiryEndsTheReplyAndNothingIsSentAfterIt() {
        // Before the hand-over: "Not sent", and no send afterwards whatever comes.
        var p = ReplyPlan(startedMs: 0, noticeSim: simA)
        let s1 = p.next(nowMs: 0, facts: facts(connected: false))
        #expect(s1 == .wait(untilMs: ReplyPlan.sessionWaitMs))
        let e1 = p.expire(phase: nil, segmentsSent: 0)
        #expect(e1 == .expiredBeforeSend)
        #expect(p.isFinished)
        let s2 = p.next(nowMs: 1, facts: facts())
        #expect(s2 == .finish(.expiredBeforeSend), "nothing is sent after the expiry")
        let e2 = p.expire(phase: nil, segmentsSent: 0)
        #expect(e2 == nil, "reported once")
        // After the hand-over, still ACCEPTED: "Not confirmed".
        var q = handed()
        let e3 = q.expire(phase: .accepted, segmentsSent: 0)
        #expect(e3 == .expiredAfterSend)
        #expect(ReplyOutcome.expiredAfterSend.notice == .unconfirmed)
        // Reported sent already, or failed after the submission: that outcome.
        var r = handed()
        let e4 = r.expire(phase: .sentReported, segmentsSent: 1)
        #expect(e4 == .sent)
        var t = handed()
        let e5 = t.expire(phase: .failed(.carrierRejected), segmentsSent: 0)
        #expect(e5 == .failedAfterSubmit)
        // The client no longer holds the operation (Unpair): no notice.
        var u = handed()
        let e6 = u.expire(phase: nil, segmentsSent: 0)
        #expect(e6 == .forgotten)
        // A plan that had finished: its outcome was reported then.
        var v = handed()
        _ = v.next(nowMs: 300, facts: facts(phase: .sentReported))
        let e7 = v.expire(phase: .sentReported, segmentsSent: 1)
        #expect(e7 == nil)
    }

    @Test func aSessionThatComesInTimeSends() {
        var p = ReplyPlan(startedMs: 0, noticeSim: simA)
        let s24 = p.next(nowMs: 0, facts: facts(connected: false))
        #expect(s24 == .wait(untilMs: ReplyPlan.sessionWaitMs))
        let s25 = p.next(nowMs: 4_000, facts: facts())
        #expect(s25 == .send(to: alice, simRef: simA))
    }

    @Test func aTextNoLongerHeldIsAskedForOnceThenTheBoundEndsIt() {
        var p = ReplyPlan(startedMs: 0, noticeSim: simA)
        let s26 = p.next(nowMs: 0, facts: facts(to: .awaitingRow))
        #expect(s26 == .fetchMessage)
        let s27 = p.next(nowMs: 1, facts: facts(to: .awaitingRow))
        #expect(s27 == .wait(untilMs: ReplyPlan.sessionWaitMs))
        let s28 = p.next(nowMs: 500, facts: facts(to: .awaitingRow))
        #expect(s28 == .wait(untilMs: ReplyPlan.sessionWaitMs), "asked once")
        let s29 = p.next(nowMs: ReplyPlan.sessionWaitMs, facts: facts(to: .awaitingRow))
        #expect(s29 == .finish(.noConversation))
        // Its row came.
        var q = ReplyPlan(startedMs: 0, noticeSim: simA)
        let s30 = q.next(nowMs: 0, facts: facts(to: .awaitingRow))
        #expect(s30 == .fetchMessage)
        let s31 = q.next(nowMs: 800, facts: facts())
        #expect(s31 == .send(to: alice, simRef: simA))
        // Gone, and no exact match among the held addresses: it waits (a sync may bring one), then "Not sent".
        var r = ReplyPlan(startedMs: 0, noticeSim: simA)
        let s32 = r.next(nowMs: 0, facts: facts(to: .unknown))
        #expect(s32 == .wait(untilMs: ReplyPlan.sessionWaitMs))
        let s33 = r.next(nowMs: ReplyPlan.sessionWaitMs, facts: facts(to: .unknown))
        #expect(s33 == .finish(.noConversation))
        #expect(ReplyOutcome.noConversation.notice == .notSent)
    }

    @Test func refusalsAndSilenceAreClassified() {
        func handedWith(_ r: Result<Data, CommandIssue>) -> (ReplyPlan, ReplyPlan.Step) {
            var p = ReplyPlan(startedMs: 0, noticeSim: simA)
            _ = p.next(nowMs: 0, facts: facts())
            let s = p.sent(r, nowMs: 100)
            return (p, s)
        }
        #expect(handedWith(.failure(.notConnected)).1 == .finish(.noSession))
        #expect(handedWith(.failure(.protocolTooOld)).1 == .finish(.noSession))
        #expect(handedWith(.failure(.featureNotServed)).1 == .finish(.refusedLocally))
        #expect(handedWith(.failure(.invalidTarget)).1 == .finish(.refusedLocally))
        var p = handed()
        let s32 = p.next(nowMs: 100 + ReplyPlan.answerWaitMs, facts: facts(phase: .sending))
        #expect(s32 == .finish(.noAnswer))
        p = handed()
        let s33 = p.next(nowMs: 200, facts: facts(phase: .refused(.simUnavailable)))
        #expect(s33 == .finish(.refused))
        p = handed()
        let s34 = p.next(nowMs: 200, facts: facts(phase: .notSent(.notConnected)))
        #expect(s34 == .finish(.noSession))
        p = handed()
        let s35 = p.next(nowMs: 200, facts: facts(phase: .outcomeUnknown))
        #expect(s35 == .finish(.outcomeUnknown))
        p = handed()
        // The session dropped after the hand-over: it waits for the answer bound, then says it is not confirmed.
        let s36 = p.next(nowMs: 200, facts: facts(connected: false, phase: .sending))
        #expect(s36 == .wait(untilMs: 100 + ReplyPlan.answerWaitMs))
        p = handed()
        // The client no longer holds the operation: Unpair or a new pairing.
        let s37 = p.next(nowMs: 200, facts: facts(phase: nil))
        #expect(s37 == .finish(.forgotten))
    }

    @Test func theSimDecidesBeforeAnythingIsSent() {
        var p = ReplyPlan(startedMs: 0, noticeSim: Data())
        let s38 = p.next(nowMs: 0, facts: facts(sims: [simA, simB]))
        #expect(s38 == .finish(.simUnknown))
        var q = ReplyPlan(startedMs: 0, noticeSim: Data())
        let s39 = q.next(nowMs: 0, facts: facts(sims: [simB]))
        #expect(s39 == .send(to: alice, simRef: simB))
        var r = ReplyPlan(startedMs: 0, noticeSim: simB)
        let s40 = r.next(nowMs: 0, facts: facts(sims: [simA]))
        #expect(s40 == .finish(.simUnavailable))
    }

    @Test func thePairingIsCheckedBeforeTheSend() {
        // Unpair or a new pairing while it waited: nothing of the earlier pairing is sent, and no notice.
        var p = ReplyPlan(startedMs: 0, noticeSim: simA, pairing: 3)
        let s1 = p.next(nowMs: 0, facts: facts(pairing: 3, connected: false))
        #expect(s1 == .wait(untilMs: ReplyPlan.sessionWaitMs))
        let s2 = p.next(nowMs: 10, facts: facts(pairing: 4))
        #expect(s2 == .finish(.forgotten))
        let s3 = p.next(nowMs: 20, facts: facts(pairing: 3))
        #expect(s3 == .finish(.forgotten), "nothing sent after it")
        // After the hand-over: no notice either.
        var q = ReplyPlan(startedMs: 0, noticeSim: simA, pairing: 3)
        _ = q.next(nowMs: 0, facts: facts(pairing: 3))
        _ = q.sent(.success(Data(count: 16)), nowMs: 100)
        let s4 = q.next(nowMs: 200, facts: facts(pairing: 4, phase: .accepted))
        #expect(s4 == .finish(.forgotten))
    }

    @Test func unpairEndsItWithoutANotice() {
        var p = ReplyPlan(startedMs: 0, noticeSim: simA)
        let s41 = p.next(nowMs: 0, facts: facts(connected: false))
        #expect(s41 == .wait(untilMs: ReplyPlan.sessionWaitMs))
        let s42 = p.forget()
        #expect(s42 == .finish(.forgotten))
        let s43 = p.next(nowMs: 1, facts: facts())
        #expect(s43 == .finish(.forgotten), "nothing sent after it")
        #expect(ReplyOutcome.forgotten.notice == .none)
    }

    @Test func atTheExpiryAFailureAfterTheSubmissionIsNotConfirmed() {
        // Seen SUBMITTED before iOS ended the time, then FAILED with a code of before the submission: it may have gone.
        var p = handed()
        let s1 = p.next(nowMs: 200, facts: facts(phase: .submitted))
        #expect(s1 == .wait(untilMs: 100 + ReplyPlan.answerWaitMs))
        let e1 = p.expire(phase: .failed(.invalidTarget), segmentsSent: 0)
        #expect(e1 == .failedAfterSubmit)
        // SUBMITTED not seen, but a segment counted sent.
        var q = handed()
        let e2 = q.expire(phase: .failed(.invalidTarget), segmentsSent: 1)
        #expect(e2 == .failedAfterSubmit)
        // Neither: provably before the submission, "Not sent".
        var r = handed()
        let e3 = r.expire(phase: .failed(.invalidTarget), segmentsSent: 0)
        #expect(e3 == .refused)
        // SUBMITTED seen only at the expiry, then nothing settled: not confirmed.
        var t = handed()
        let e4 = t.expire(phase: .submitted, segmentsSent: 0)
        #expect(e4 == .expiredAfterSend)
    }
}

/// NF-2 review round 3: where a tapped notice opens (exactly the sender, never a look-alike) and the queue of tapped
/// notices waiting for their sheet.
@Suite struct ThreadTargetsTests {
    private struct T: Identifiable, Sendable, Equatable {
        let id: Int
    }

    private func ids(_ q: PendingThreads<T>) -> [Int] { q.targets.map(\.id) }

    @Test func aTappedDraftGoesToExactlyTheSenderNeverToALookAlike() {
        let r = route(address: alice, id: 41).reply(.notSent)
        // Alice's text and then the look-alike's: one conversation (same last ten digits) whose newest address is the
        // look-alike's. The composer gets Alice's number all the same.
        let both = held(alice, twin)
        #expect(both.count == 1 && both.first?.address == twin)
        #expect(tokens.threadOpen(for: r, row: nil, held: [alice, twin], conversations: both)
                == .thread(conversationID: PhoneFormat.matchKey(alice), address: alice))
        // The text itself is held and is Alice's: her number, whatever else is held.
        #expect(tokens.threadOpen(for: r, row: sms(41, from: alice), held: [twin], conversations: held(twin))
                == .thread(conversationID: PhoneFormat.matchKey(alice), address: alice))
        // Only the look-alike is held (the same conversation): no composer to anyone; the draft is shown as text.
        #expect(tokens.threadOpen(for: r, row: nil, held: [twin], conversations: held(twin)) == .unmatched)
        #expect(tokens.threadOpen(for: r, row: sms(41, from: twin), held: [twin], conversations: held(twin))
                == .unmatched)
        // The look-alike's own notice opens the look-alike's number.
        #expect(tokens.threadOpen(for: route(address: twin, id: 42).reply(.notSent), row: nil, held: [alice, twin],
                                  conversations: both)
                == .thread(conversationID: PhoneFormat.matchKey(twin), address: twin))
        // Nothing held yet: waiting (the sync or the fetch may bring it).
        #expect(tokens.threadOpen(for: r, row: nil, held: [], conversations: []) == .waiting)
        #expect(tokens.threadOpen(for: r, row: nil, held: [bob], conversations: held(bob)) == .waiting)
        // A route without a sender digest (a notice of an earlier build): never the conversation's newest address.
        let noSender = SmsNoticeRoute(kind: .notSent, conversation: r.conversation, messageID: 41, simRef: simA,
                                      replyClass: .notSent)!
        #expect(tokens.threadOpen(for: noSender, row: nil, held: [alice], conversations: held(alice)) == .unmatched)
        // A received SMS's notice: the composer to exactly its sender too (empty).
        #expect(tokens.threadOpen(for: route(address: alice, id: 41), row: nil, held: [alice, twin], conversations: both)
                == .thread(conversationID: PhoneFormat.matchKey(alice), address: alice))
    }

    @Test func aNotConfirmedDraftNeverGoesIntoAComposer() {
        // It may have gone out: shown as text only, whatever this iPhone holds, even exactly the sender's number.
        let r = route(address: alice, id: 41).reply(.unconfirmed)
        #expect(tokens.threadOpen(for: r, row: sms(41, from: alice), held: [alice], conversations: held(alice))
                == .unconfirmed)
        #expect(tokens.threadOpen(for: r, row: nil, held: [], conversations: []) == .unconfirmed)
        // A reply notice of an earlier build (no class) counts as not confirmed.
        let old = SmsNoticeRoute(kind: .notSent, conversation: r.conversation, sender: r.sender, messageID: 41,
                                 simRef: simA)!
        #expect(tokens.threadOpen(for: old, row: sms(41, from: alice), held: [alice], conversations: held(alice))
                == .unconfirmed)
        // "Not sent": the composer, to exactly the sender.
        #expect(tokens.threadOpen(for: route(address: alice, id: 41).reply(.notSent), row: sms(41, from: alice),
                                  held: [alice], conversations: held(alice))
                == .thread(conversationID: PhoneFormat.matchKey(alice), address: alice))
    }

    @Test func aSecondTapNeverReplacesAWaitingDraft() {
        var q = PendingThreads<T>()
        #expect(q.isEmpty && q.head == nil)
        #expect(q.add(T(id: 1), keeping: nil) == nil)
        #expect(q.add(T(id: 2), keeping: nil) == nil)
        #expect(ids(q) == [1, 2], "both kept, oldest first")
        #expect(q.head == T(id: 1))
        q.remove(1)
        #expect(q.head == T(id: 2))
        q.remove(7)
        #expect(ids(q) == [2], "an unknown id changes nothing")
    }

    @Test func theQueueIsBoundedAndHandsTheOldestBack() {
        var q = PendingThreads<T>()
        #expect(PendingThreads<T>.capacity == 4)
        for i in 1...4 { #expect(q.add(T(id: i), keeping: nil) == nil) }
        #expect(q.add(T(id: 5), keeping: nil) == T(id: 1), "handed back, so its draft can be posted again")
        #expect(ids(q) == [2, 3, 4, 5])
    }

    @Test func aFullQueueNeverEvictsTheSheetOnScreen() {
        var q = PendingThreads<T>()
        for i in 1...4 { _ = q.add(T(id: i), keeping: nil) }
        // 1's sheet is on screen: the oldest of the others leaves, never 1.
        #expect(q.add(T(id: 5), keeping: 1) == T(id: 2))
        #expect(ids(q) == [1, 3, 4, 5])
        #expect(q.add(T(id: 6), keeping: 1) == T(id: 3))
        #expect(ids(q) == [1, 4, 5, 6])
        #expect(q.head == T(id: 1))
        // Once 1 is closed, the oldest leaves again.
        q.remove(1)
        _ = q.add(T(id: 7), keeping: nil)
        #expect(q.add(T(id: 8), keeping: nil) == T(id: 4))
    }

    @Test func unshownTargetsLeaveAtTheBackgroundAndUnpairClearsAll() {
        var q = PendingThreads<T>()
        for i in 1...3 { _ = q.add(T(id: i), keeping: nil) }
        #expect(q.leaveUnshown(keeping: 1).map(\.id) == [2, 3])
        #expect(ids(q) == [1])
        #expect(q.leaveUnshown(keeping: nil).map(\.id) == [1])
        #expect(q.isEmpty)
        for i in 1...2 { _ = q.add(T(id: i), keeping: nil) }
        q.clear()
        #expect(q.isEmpty && q.head == nil)
    }
}


@Suite struct NoticeKeyFileTests {
    private func directory() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("sc-notice-key-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    @Test func createdOnceKeptAcrossLaunchesAndCleared() throws {
        let d = directory()
        defer { try? FileManager.default.removeItem(at: d) }
        let file = NoticeKeyFile(directory: d)
        #expect(file.load() == nil)
        var asked = 0
        let key = try #require(file.loadOrCreate { n in asked += 1; return Data(repeating: 0x5A, count: n) })
        #expect(key.count == NoticeKeyFile.keyBytes && asked == 1)
        // A later process reads the same key and makes none.
        #expect(NoticeKeyFile(directory: d).loadOrCreate { _ in Issue.record("no new key"); return Data() } == key)
        #expect(NoticeKeyFile(directory: d).load() == key)
        #expect(try Data(contentsOf: file.url!) == key, "32 random bytes, nothing else")
        file.clear()
        #expect(file.load() == nil)
        #expect(!FileManager.default.fileExists(atPath: file.url!.path))
        file.clear() // nothing there: no error
    }

    @Test func aDamagedKeyIsReplacedAndAWrongLengthIsRefused() throws {
        let d = directory()
        defer { try? FileManager.default.removeItem(at: d) }
        let file = NoticeKeyFile(directory: d)
        try Data(repeating: 1, count: 5).write(to: file.url!)
        #expect(file.load() == nil)
        let key = file.loadOrCreate { n in Data(repeating: 0x33, count: n) }
        #expect(key == Data(repeating: 0x33, count: 32))
        file.clear()
        #expect(file.loadOrCreate { _ in Data(count: 31) } == nil)
        #expect(!FileManager.default.fileExists(atPath: file.url!.path))
    }

    @Test func aKeyThatIsThereButCannotBeReadIsNeverReplaced() throws {
        let d = directory()
        defer { try? FileManager.default.removeItem(at: d) }
        let file = NoticeKeyFile(directory: d)
        // A directory in its place stands for a file that cannot be read now (before the first unlock).
        try FileManager.default.createDirectory(at: file.url!, withIntermediateDirectories: true)
        #expect(file.loadOrCreate { n in Data(repeating: 0x44, count: n) } == nil)
        var isDir: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: file.url!.path, isDirectory: &isDir) && isDir.boolValue)
        #expect(NoticeKeyFile(directory: nil).loadOrCreate { n in Data(count: n) } == nil)
    }
}
