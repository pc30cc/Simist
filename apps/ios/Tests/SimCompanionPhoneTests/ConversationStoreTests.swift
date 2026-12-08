// Host tests of the WS-I conversation store, notices and delivery states. Synthetic data only.

import Foundation
import SimCompanionCommands
import SimCompanionPhone
import SimCompanionProtocol
import Testing

private let numberA = "+10000000001"
private let numberB = "+10000000002"

private func sms(_ id: UInt64, _ address: String, _ body: String, box: SCv1_SmsBox = .inbox, at t: UInt64,
                 read: Bool = false, op: Data = Data()) -> SCv1_SmsMessage {
    var m = SCv1_SmsMessage()
    m.id = id
    m.address = address
    m.body = body
    m.box = box
    m.timestampMs = t
    m.read = read
    m.operationID = op
    return m
}

private func page(_ ms: [SCv1_SmsMessage]) -> SCv1_Envelope {
    var p = SCv1_SmsPage()
    p.messages = ms
    p.nextCursor = Data([1])
    var e = SCv1_Envelope()
    e.smsPage = p
    return e
}

private func event(_ kind: SCv1_SmsEventKind, _ m: SCv1_SmsMessage? = nil, removed: UInt64 = 0, seq: UInt64) -> SCv1_Envelope {
    var ev = SCv1_SmsEvent()
    ev.kind = kind
    if let m { ev.message = m }
    ev.removedID = removed
    ev.eventSeq = seq
    var e = SCv1_Envelope()
    e.smsEvent = ev
    return e
}

private func missed(_ ref: UInt8, number: String, presentation: SCv1_NumberPresentation) -> SCv1_Envelope {
    var m = SCv1_MissedCall()
    m.callRef = Data(repeating: ref, count: 12)
    m.number = number
    m.presentation = presentation
    m.startedMs = 1_700_000_000_000
    var e = SCv1_Envelope()
    e.missedCall = m
    return e
}

@Suite struct ConversationStoreTests {
    @Test func nothingIsAppliedOrNotifiedWithoutAnAuthenticatedSession() {
        let s = ConversationStore()
        #expect(s.observe(event(.received, sms(1, numberA, "Hello test", at: 10), seq: 1), authenticated: false).isEmpty)
        #expect(s.observe(missed(1, number: numberA, presentation: .allowed), authenticated: false).isEmpty)
        #expect(s.observe(page([sms(2, numberA, "x", at: 5)]), authenticated: false).isEmpty)
        #expect(s.messages.isEmpty && s.missedCalls.isEmpty && s.conversations.isEmpty)
    }

    @Test func syncPagesFillTheStoreWithoutNotifications() {
        let s = ConversationStore()
        #expect(s.observe(page([sms(1, numberA, "one", at: 10), sms(2, numberB, "two", at: 20)]), authenticated: true).isEmpty)
        #expect(s.conversations.map(\.address) == [numberB, numberA])
    }

    @Test func aReceivedMessageIsNotifiedOnce() {
        let s = ConversationStore()
        let m = sms(7, numberA, "Synthetic text", at: 10)
        #expect(s.observe(event(.received, m, seq: 1), authenticated: true) == [.message(id: 7, address: numberA, body: "Synthetic text")])
        #expect(s.observe(event(.received, m, seq: 2), authenticated: true).isEmpty) // same id: no second notice
        #expect(s.observe(event(.changed, sms(7, numberA, "Synthetic text", at: 10, read: true), seq: 3), authenticated: true).isEmpty)
        // A sent message or one already read is not notified.
        #expect(s.observe(event(.received, sms(8, numberA, "mine", box: .sent, at: 11), seq: 4), authenticated: true).isEmpty)
        #expect(s.observe(event(.received, sms(9, numberA, "read", at: 12, read: true), seq: 5), authenticated: true).isEmpty)
    }

    @Test func removedMessagesLeave() {
        let s = ConversationStore()
        s.observe(page([sms(1, numberA, "one", at: 10)]), authenticated: true)
        s.observe(event(.removed, removed: 1, seq: 1), authenticated: true)
        #expect(s.messages.isEmpty && s.conversations.isEmpty)
    }

    @Test func spellingsOfOneNumberShareAConversationAndUnreadCounts() {
        let s = ConversationStore()
        s.observe(page([sms(1, "+1 000 000 0001", "a", at: 10), sms(2, "0000000001", "b", at: 20),
                        sms(3, numberA, "c", box: .sent, at: 30, read: true)]), authenticated: true)
        #expect(s.conversations.count == 1)
        let c = s.conversations[0]
        #expect(c.unread == 2 && c.preview == "c" && c.lastTimestampMs == 30)
        #expect(s.thread(c.id).map(\.body) == ["a", "b", "c"])
        #expect(s.thread(c.id).map(\.isMine) == [false, false, true])
    }

    @Test func anOutgoingMessageIsShownUntilTheGatewayListsItsOperation() {
        let s = ConversationStore()
        let op = Data(repeating: 0xAB, count: 16)
        s.addOutgoing(OutgoingMessage(operationID: op, address: numberB, body: "Reply text", createdMs: 50))
        s.addOutgoing(OutgoingMessage(operationID: op, address: numberB, body: "Reply text", createdMs: 50))
        #expect(s.outgoing.count == 1)
        let key = s.conversations[0].id
        #expect(s.thread(key).count == 1)
        #expect(s.thread(key)[0].operationID == op)
        s.observe(event(.received, sms(11, numberB, "Reply text", box: .sent, at: 55, op: op), seq: 1), authenticated: true)
        #expect(s.outgoing.isEmpty)
        #expect(s.thread(key).count == 1)
        #expect(s.thread(key)[0].operationID == op)
        // Already listed: adding it again does nothing.
        s.addOutgoing(OutgoingMessage(operationID: op, address: numberB, body: "Reply text", createdMs: 50))
        #expect(s.outgoing.isEmpty)
    }

    @Test func unlistedSendsAreBoundedOldestFirst() {
        // PRIVACY_DATA_MAP RC4: sends the gateway never lists (failed ones, for example) do not pile up.
        let s = ConversationStore()
        let ops = (0..<(ConversationStore.maxOutgoing + 5)).map { i in Data(repeating: UInt8(i % 256), count: 15) + [UInt8(i / 256)] }
        for (i, op) in ops.enumerated() {
            s.addOutgoing(OutgoingMessage(operationID: op, address: numberB, body: "Synthetic \(i)", createdMs: UInt64(i)))
        }
        #expect(s.outgoing.count == ConversationStore.maxOutgoing)
        #expect(s.outgoing.map(\.operationID) == Array(ops.suffix(ConversationStore.maxOutgoing)))
        #expect(ConversationStore.maxOutgoing == 100)
    }

    @Test func missedCallsAreNotifiedOnceAndAWithheldNumberIsNeverCarried() {
        let s = ConversationStore()
        let a = missed(1, number: numberA, presentation: .allowed)
        #expect(s.observe(a, authenticated: true) == [.missedCall(ref: Data(repeating: 1, count: 12), number: numberA)])
        #expect(s.observe(a, authenticated: true).isEmpty)
        #expect(s.observe(missed(2, number: numberA, presentation: .restricted), authenticated: true)
                == [.missedCall(ref: Data(repeating: 2, count: 12), number: "")])
        #expect(s.missedCalls.count == 2)
    }

    @Test func noticeIdentifiersCarryIdsOnly() {
        let n1 = PhoneNotice.message(id: 42, address: numberA, body: "Synthetic secret text")
        let n2 = PhoneNotice.missedCall(ref: Data(repeating: 0x3C, count: 12), number: numberA)
        for n in [n1, n2] {
            #expect(!n.identifier.contains("0000000001"))
            #expect(!n.identifier.contains("secret"))
        }
        #expect(n1.identifier == "sms-42")
    }

    @Test func callLogIsNewestFirstAndBounded() {
        let s = ConversationStore()
        var p = SCv1_CallLogPage()
        p.nextCursor = Data([1])
        for i in 1...3 {
            var c = SCv1_CallLogEntry()
            c.id = UInt64(i)
            c.startedMs = UInt64(100 * i)
            c.type = .incoming
            p.entries.append(c)
        }
        var e = SCv1_Envelope()
        e.callLogPage = p
        s.observe(e, authenticated: true)
        #expect(s.recents.map(\.id) == [3, 2, 1])
    }

    @Test func clearRemovesEverything() {
        let s = ConversationStore()
        s.observe(page([sms(1, numberA, "x", at: 1)]), authenticated: true)
        s.observe(missed(1, number: "", presentation: .unknown), authenticated: true)
        s.addOutgoing(OutgoingMessage(operationID: Data(repeating: 1, count: 16), address: numberB, body: "y", createdMs: 2))
        s.clear()
        #expect(s.messages.isEmpty && s.outgoing.isEmpty && s.missedCalls.isEmpty && s.conversations.isEmpty)
        // After clear a missed call seen before is a new notice again (a new pairing's data).
        #expect(!s.observe(missed(1, number: "", presentation: .unknown), authenticated: true).isEmpty)
    }

    @Test func storeIsBounded() {
        let s = ConversationStore()
        var id: UInt64 = 0
        for _ in 0..<(ConversationStore.maxMessages / 50 + 2) {
            var ms: [SCv1_SmsMessage] = []
            for _ in 0..<50 {
                id += 1
                ms.append(sms(id, numberA, "x", at: id))
            }
            s.observe(page(ms), authenticated: true)
        }
        #expect(s.messages.count == ConversationStore.maxMessages)
        #expect(s.messages[1] == nil && s.messages[id] != nil) // the oldest went first
    }
}

/// The real command client with a recording link, so delivery states come from its own operations.
private final class ClientWorld {
    var now: UInt64 = 1_000
    var sent: [SCv1_Envelope] = []
    lazy var client = CommandClient(nowMs: { [unowned self] in self.now },
                                    random: { n in Data((0..<n).map { _ in UInt8.random(in: 0...255) }) })

    init() {
        client.sessionReady(minor: 1, authenticated: true) { [unowned self] fill in
            var e = SCv1_Envelope()
            e.messageID = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
            fill(&e)
            self.sent.append(e)
            return true
        }
        var s = SCv1_DeviceStatus()
        var sim = SCv1_SimStatus()
        sim.simRef = Data(repeating: 0x5A, count: 12)
        sim.defaultForSms = true
        s.sims = [sim]
        s.features = [.smsSend, .smsSync, .smsEvents, .callDial, .callControl, .callEvents, .callLogSync, .ussd]
        s.revision = 1
        var e = SCv1_Envelope()
        e.deviceStatus = s
        client.receive(e)
    }

    func update(_ op: Data, _ state: SCv1_OperationState, rev: UInt32, code: SCv1_ErrorCode = .unspecified,
                segments: (UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0)) {
        var u = SCv1_OperationUpdate()
        u.operationID = op
        u.kind = .smsSend
        u.state = state
        u.revision = rev
        u.errorCode = code
        (u.segmentCount, u.segmentsSent, u.segmentsDelivered, u.segmentsFailed) = segments
        var e = SCv1_Envelope()
        e.operationUpdate = u
        client.receive(e)
    }
}

@Suite struct DeliveryStatusTests {
    @Test func stepsKeepTheirMeaning() throws {
        let w = ClientWorld()
        let op = try w.client.sendSms(simRef: Data(repeating: 0x5A, count: 12), to: numberA, body: "Synthetic").get()
        #expect(w.sent.count == 1)
        func status() -> DeliveryStatus { DeliveryStatus.of(w.client.operations[op]!) }
        #expect(status() == .sending)
        w.update(op, .accepted, rev: 1)
        #expect(status() == .accepted)
        w.update(op, .submitted, rev: 2)
        #expect(status() == .submitted)
        w.update(op, .sentReported, rev: 3, segments: (1, 1, 0, 0))
        #expect(status() == .sent)
        w.update(op, .deliveryReported, rev: 4, segments: (1, 1, 1, 0))
        #expect(status() == .delivered)
        #expect(w.sent.count == 1) // the client never resent anything
    }

    @Test func partialMultipartAndFailures() throws {
        let w = ClientWorld()
        let sim = Data(repeating: 0x5A, count: 12)
        let a = try w.client.sendSms(simRef: sim, to: numberA, body: "A").get()
        w.update(a, .deliveryReported, rev: 1, segments: (3, 3, 2, 0))
        #expect(DeliveryStatus.of(w.client.operations[a]!) == .partial(delivered: 2, failed: 0, of: 3))
        let b = try w.client.sendSms(simRef: sim, to: numberA, body: "B").get()
        w.update(b, .refused, rev: 1, code: .roleRequired)
        #expect(DeliveryStatus.of(w.client.operations[b]!) == .failed(.roleNotHeld))
        let c = try w.client.sendSms(simRef: sim, to: numberA, body: "C").get()
        w.update(c, .outcomeUnknown, rev: 1)
        #expect(DeliveryStatus.of(w.client.operations[c]!) == .unknown(.outcomeUnknown))
        let d = try w.client.sendSms(simRef: sim, to: numberA, body: "D").get()
        w.now += 20_000
        w.client.tick()
        #expect(DeliveryStatus.of(w.client.operations[d]!) == .unknown(.noAnswer))
    }

    @Test func rowsWithoutAnOperation() {
        let received = ThreadItem.listed(sms(1, numberA, "x", at: 1))
        #expect(DeliveryStatus.of(received, operation: nil) == .received)
        #expect(DeliveryStatus.of(.listed(sms(2, numberA, "x", box: .sent, at: 1)), operation: nil).key == "messages.status.sent")
        #expect(DeliveryStatus.of(.listed(sms(3, numberA, "x", box: .queued, at: 1)), operation: nil).key == "messages.status.queued")
        // An outgoing row whose operation is gone is never shown as sent.
        let o = ThreadItem.outgoing(OutgoingMessage(operationID: Data(repeating: 1, count: 16), address: numberA, body: "x", createdMs: 1))
        #expect(DeliveryStatus.of(o, operation: nil) == .unknown(.outcomeUnknown))
    }

    @Test func everyStatusHasAMessagesKey() {
        let all: [DeliveryStatus] = [.sending, .accepted, .submitted, .sent, .delivered, .partial(delivered: 1, failed: 1, of: 2),
                                     .failed(.failed), .notSent(.notConnected), .unknown(.noAnswer), .received,
                                     .box(.draft), .box(.failed), .box(.outbox), .box(.unspecified)]
        for s in all { #expect(s.key.hasPrefix("messages.status.")) }
    }
}

@Suite struct ContactsTests {
    private func contactsPage(_ cs: [SCv1_Contact]) -> SCv1_Envelope {
        var p = SCv1_ContactsPage()
        p.contacts = cs
        p.nextCursor = Data([1])
        var e = SCv1_Envelope()
        e.contactsPage = p
        return e
    }

    private func contact(_ id: UInt64, _ name: String, _ numbers: [String], starred: Bool = false) -> SCv1_Contact {
        var c = SCv1_Contact()
        c.id = id
        c.displayName = name
        c.starred = starred
        c.phones = numbers.map { n in
            var ph = SCv1_ContactPhone()
            ph.number = n
            ph.type = .mobile
            return ph
        }
        return c
    }

    @Test func namesResolveAcrossNotationsAndPauses() {
        let s = ConversationStore()
        // Ten national digits are a NANP number in a NANP region (ContactNumberMatchTests: every notation); numbers in
        // the +1 202 555-01xx range kept for fiction (a national number never starts with 00, an international prefix).
        s.numberRegion = "us"
        s.observe(contactsPage([contact(1, "Example Person", ["+1 202 555 0101"]), contact(2, "Office Example", ["2025550102,123"])]),
                  authenticated: true)
        #expect(s.name(for: "2025550101") == "Example Person")
        #expect(s.name(for: "+12025550102") == "Office Example")
        #expect(s.name(for: "+12025550109") == nil)
        #expect(s.name(for: "") == nil)
    }

    @Test func listIsStarredFirstThenByNameAndUnauthenticatedPagesAreIgnored() {
        let s = ConversationStore()
        s.observe(contactsPage([contact(1, "Zed Example", ["1"])]), authenticated: false)
        #expect(s.contacts.isEmpty)
        s.observe(contactsPage([contact(1, "Bea Example", ["+10000000001"]), contact(2, "Zed Example", ["+10000000002"], starred: true),
                                contact(3, "Adam Example", ["+10000000003"])]), authenticated: true)
        #expect(s.contactList.map(\.id) == [2, 3, 1])
        // A later page updates a contact by id.
        s.observe(contactsPage([contact(3, "Adam Renamed", ["+10000000003"])]), authenticated: true)
        #expect(s.name(for: "+10000000003") == "Adam Renamed")
        s.clear()
        #expect(s.contacts.isEmpty && s.name(for: "+10000000003") == nil)
    }
}
