// Host tests of NF-2's pure routes (NotificationRoutes.swift, NoticeKeyFile.swift): the thread per conversation, the
// notice's user info and its parsing, the reply's dedupe, SIM, bounded wait and outcome classes. Fictional +1 555 0100 xx
// numbers and invented texts only. The keyed digest is a stand-in (the app's is HMAC-SHA256 from CryptoKit, not on Linux).

import Foundation
import SimCompanionCommands
import SimCompanionPhone
import SimCompanionProtocol
import Testing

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

private func route(_ kind: SmsNoticeRoute.Kind = .message, address: String = alice, id: UInt64 = 41,
                   sim: Data = simA) -> SmsNoticeRoute {
    SmsNoticeRoute(kind: kind, conversation: tokens.token(address: address), messageID: id, simRef: sim)!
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
    @Test func theReplyNeedsAnUnlockUntilTheOwnerAnswers() {
        // NATIVE-FEEL §9 Q1 is open: the safe default asks iOS for an unlock before a reply runs.
        #expect(NotificationRoutes.replyRequiresUnlock)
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
        // The digest sees the conversation id (the match key), never the address as typed.
        var seen: [Data] = []
        _ = ConversationTokens(mac: { seen.append($0); return Data(count: 32) }).token(address: "+1 (555) 010-0042")
        #expect(seen == [Data("sc-nf2-conversation-v1:n:5550100042".utf8)])
    }

    @Test func theUserInfoHoldsTheTokenTheMessageIdAndTheSimOnly() throws {
        let r = route(id: 41)
        let info = r.userInfo
        #expect(Set(info.keys.compactMap { $0.base as? String }) == ["sc_conversation", "sc_message", "sc_sim"])
        #expect(info["sc_message"] as? String == "41")
        #expect(info["sc_sim"] as? String == String(repeating: "a1", count: 8))
        #expect(info["sc_conversation"] as? String == tokens.token(address: alice))
        for v in info.values {
            let s = try #require(v as? String)
            #expect(!s.contains("5550100042") && !s.contains("Invented"))
        }
        // Without a token: two keys.
        let bare = try #require(SmsNoticeRoute(kind: .message, conversation: nil, messageID: 9, simRef: Data()))
        #expect(Set(bare.userInfo.keys.compactMap { $0.base as? String }) == ["sc_message", "sc_sim"])
        #expect(SmsNoticeRoute.parse(identifier: "sms-9", userInfo: bare.userInfo) == bare)
    }

    @Test func aNoticeIsParsedBackFromItsIdentifierAndUserInfo() throws {
        let r = route(id: 41)
        #expect(SmsNoticeRoute.parse(identifier: "sms-41", userInfo: r.userInfo) == r)
        let ns = r.notSent
        #expect(ns.kind == .notSent && ns.conversation == r.conversation && ns.messageID == 41 && ns.simRef == simA)
        let id = NotificationRoutes.notSentIdentifier(messageID: 41, nonce: 0xbeef)
        #expect(id == "sms-reply-41-0000beef")
        #expect(SmsNoticeRoute.parse(identifier: id, userInfo: ns.userInfo) == ns)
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
        ]
        for b in bad { #expect(SmsNoticeRoute.parse(identifier: "sms-41", userInfo: b) == nil) }
        #expect(SmsNoticeRoute(kind: .message, conversation: nil, messageID: 0, simRef: Data()) == nil)
        #expect(SmsNoticeRoute(kind: .message, conversation: "5550100042", messageID: 1, simRef: Data()) == nil)
        #expect(SmsNoticeRoute(kind: .message, conversation: nil, messageID: 1, simRef: Data(count: 7)) == nil)
        #expect(SmsNoticeRoute(kind: .message, conversation: nil, messageID: 1, simRef: Data(count: 17)) == nil)
    }

    @Test func theReplyGoesToTheConversationOfTheTokenNeverToAnotherSender() {
        let r = route(address: alice, id: 41)
        // The text replied to is held: its sender.
        #expect(tokens.destination(for: r, message: sms(41, from: alice), conversations: []) == alice)
        // The Android SMS table reused id 41 for another sender's text: never that sender; the conversation instead.
        #expect(tokens.destination(for: r, message: sms(41, from: bob), conversations: held(bob)) == nil)
        #expect(tokens.destination(for: r, message: sms(41, from: bob),
                                   conversations: held(bob, "555 010 0042")) == "555 010 0042")
        // Not held any more (iOS ended the app): its conversation, found by the token.
        #expect(tokens.destination(for: r, message: nil, conversations: held(bob, alice)) == alice)
        #expect(tokens.destination(for: r, message: nil, conversations: held(bob)) == nil)
        // No token in the route: no reply.
        let bare = SmsNoticeRoute(kind: .message, conversation: nil, messageID: 41, simRef: simA)!
        #expect(tokens.destination(for: bare, message: sms(41, from: alice), conversations: held(alice)) == nil)
        // A tap finds the conversation by its token.
        #expect(tokens.conversation(r.conversation, in: held(bob, alice))?.address == alice)
        #expect(tokens.conversation(nil, in: held(alice)) == nil)
    }

    @Test func aRepeatedDeliveryOfOneResponseIsClaimedOnce() {
        var d = ReplyDedupe()
        let s1 = d.claim(requestID: "sms-41", actionID: "sc.sms.reply", text: "On my way")
        #expect(s1)
        let s2 = d.claim(requestID: "sms-41", actionID: "sc.sms.reply", text: "On my way")
        #expect(!s2, "iOS delivered it twice")
        let s3 = d.claim(requestID: "sms-41", actionID: "sc.sms.reply", text: "Another reply")
        #expect(s3, "another text is not lost")
        let s4 = d.claim(requestID: "sms-42", actionID: "sc.sms.reply", text: "On my way")
        #expect(s4)
        let s5 = d.claim(requestID: "sms-41", actionID: "other", text: "On my way")
        #expect(s5)
        d.forgetAll()
        let s6 = d.claim(requestID: "sms-41", actionID: "sc.sms.reply", text: "On my way")
        #expect(s6)
    }

    @Test func theDedupeIsBoundedOldestFirst() {
        var d = ReplyDedupe()
        for i in 0...ReplyDedupe.capacity {
            let claimed = d.claim(requestID: "sms-\(i + 1)", actionID: "a", text: "t")
            #expect(claimed)
        }
        let s7 = d.claim(requestID: "sms-\(ReplyDedupe.capacity + 1)", actionID: "a", text: "t")
        #expect(!s7)
        let s8 = d.claim(requestID: "sms-1", actionID: "a", text: "t")
        #expect(s8, "the oldest was dropped")
    }

    @Test func outcomeClassesAndTheirNotices() {
        #expect(ReplyOutcome.of(.sending) == nil)
        for p in [OperationPhase.accepted, .submitted, .sentReported, .deliveryReported, .completed] {
            #expect(ReplyOutcome.of(p) == .sent)
        }
        #expect(ReplyOutcome.of(.refused(.simUnavailable)) == .refused)
        #expect(ReplyOutcome.of(.failed(.noService)) == .refused)
        #expect(ReplyOutcome.of(.notSent(.notConnected)) == .noSession)
        #expect(ReplyOutcome.of(.outcomeUnknown) == .outcomeUnknown)
        #expect(ReplyOutcome.of(.noAnswer) == .noAnswer)
        let expected: [ReplyOutcome: ReplyOutcome.Notice] = [
            .sent: .none, .emptyText: .none, .duplicate: .none, .forgotten: .none,
            .noSession: .notSent, .noConversation: .notSent, .simUnknown: .notSent, .simUnavailable: .notSent,
            .refusedLocally: .notSent, .refused: .notSent, .noAnswer: .unconfirmed, .outcomeUnknown: .unconfirmed,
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
    private func facts(connected: Bool = true, status: Bool = true, to: String? = alice, sims: [Data] = [simA, simB],
                       phase: OperationPhase? = nil) -> ReplyPlan.Facts {
        ReplyPlan.Facts(connected: connected, statusKnown: status, destination: to, sims: sims, phase: phase)
    }

    @Test func bothBoundsStayWellUnderTheBackgroundTime() {
        #expect(ReplyPlan.sessionWaitMs + ReplyPlan.answerWaitMs <= 20_000)
        #expect(ReplyPlan.answerWaitMs < CommandDeadlines().firstAnswerMs)
        #expect(ReplyPlan.sessionWaitMs >= 5_000, "room for a reconnect and a handshake")
    }

    @Test func connectedItSendsOnceOnTheTextsSimAndWaitsForTheAnswer() {
        var p = ReplyPlan(startedMs: 1_000, noticeSim: simB)
        let s9 = p.next(nowMs: 1_000, facts: facts())
        #expect(s9 == .send(to: alice, simRef: simB))
        let op = Data(repeating: 9, count: 16)
        let s10 = p.sent(.success(op), nowMs: 1_200)
        #expect(s10 == .wait(untilMs: 1_200 + ReplyPlan.answerWaitMs))
        #expect(p.operationID == op)
        let s11 = p.next(nowMs: 1_500, facts: facts(phase: .sending))
        #expect(s11 == .wait(untilMs: 1_200 + ReplyPlan.answerWaitMs))
        let s12 = p.next(nowMs: 1_600, facts: facts(phase: .accepted))
        #expect(s12 == .finish(.sent))
        let s13 = p.next(nowMs: 1_700, facts: facts(phase: .refused(.busy)))
        #expect(s13 == .finish(.sent), "finished stays")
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
        var q = ReplyPlan(startedMs: 0, noticeSim: simA)
        _ = q.next(nowMs: 0, facts: facts())
        _ = q.sent(.success(Data(count: 16)), nowMs: 1)
        for t in stride(from: UInt64(2), to: 40_000, by: 997) {
            if case .send = q.next(nowMs: t, facts: facts(phase: .sending)) { Issue.record("a second send at \(t)") }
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

    @Test func aSessionThatComesInTimeSends() {
        var p = ReplyPlan(startedMs: 0, noticeSim: simA)
        let s24 = p.next(nowMs: 0, facts: facts(connected: false))
        #expect(s24 == .wait(untilMs: ReplyPlan.sessionWaitMs))
        let s25 = p.next(nowMs: 4_000, facts: facts())
        #expect(s25 == .send(to: alice, simRef: simA))
    }

    @Test func aTextNoLongerHeldIsAskedForOnceThenTheBoundEndsIt() {
        var p = ReplyPlan(startedMs: 0, noticeSim: simA)
        let s26 = p.next(nowMs: 0, facts: facts(to: nil))
        #expect(s26 == .fetchMessage)
        let s27 = p.next(nowMs: 1, facts: facts(to: nil))
        #expect(s27 == .wait(untilMs: ReplyPlan.sessionWaitMs))
        let s28 = p.next(nowMs: 500, facts: facts(to: nil))
        #expect(s28 == .wait(untilMs: ReplyPlan.sessionWaitMs), "asked once")
        let s29 = p.next(nowMs: ReplyPlan.sessionWaitMs, facts: facts(to: nil))
        #expect(s29 == .finish(.noConversation))
        var q = ReplyPlan(startedMs: 0, noticeSim: simA)
        let s30 = q.next(nowMs: 0, facts: facts(to: nil))
        #expect(s30 == .fetchMessage)
        let s31 = q.next(nowMs: 800, facts: facts())
        #expect(s31 == .send(to: alice, simRef: simA), "its row came")
    }

    @Test func refusalsAndSilenceAreClassified() {
        func handed(_ r: Result<Data, CommandIssue>) -> (ReplyPlan, ReplyPlan.Step) {
            var p = ReplyPlan(startedMs: 0, noticeSim: simA)
            _ = p.next(nowMs: 0, facts: facts())
            let s = p.sent(r, nowMs: 100)
            return (p, s)
        }
        #expect(handed(.failure(.notConnected)).1 == .finish(.noSession))
        #expect(handed(.failure(.protocolTooOld)).1 == .finish(.noSession))
        #expect(handed(.failure(.featureNotServed)).1 == .finish(.refusedLocally))
        #expect(handed(.failure(.invalidTarget)).1 == .finish(.refusedLocally))
        var (p, _) = handed(.success(Data(count: 16)))
        let s32 = p.next(nowMs: 100 + ReplyPlan.answerWaitMs, facts: facts(phase: .sending))
        #expect(s32 == .finish(.noAnswer))
        (p, _) = handed(.success(Data(count: 16)))
        let s33 = p.next(nowMs: 200, facts: facts(phase: .refused(.simUnavailable)))
        #expect(s33 == .finish(.refused))
        (p, _) = handed(.success(Data(count: 16)))
        let s34 = p.next(nowMs: 200, facts: facts(phase: .notSent(.notConnected)))
        #expect(s34 == .finish(.noSession))
        (p, _) = handed(.success(Data(count: 16)))
        let s35 = p.next(nowMs: 200, facts: facts(phase: .outcomeUnknown))
        #expect(s35 == .finish(.outcomeUnknown))
        (p, _) = handed(.success(Data(count: 16)))
        // The session dropped after the hand-over: it waits for the answer bound, then says it is not confirmed.
        let s36 = p.next(nowMs: 200, facts: facts(connected: false, phase: .sending))
        #expect(s36 == .wait(untilMs: 100 + ReplyPlan.answerWaitMs))
        (p, _) = handed(.success(Data(count: 16)))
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
