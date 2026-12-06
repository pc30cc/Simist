// Host tests of the companion's command client (WS-C). Synthetic data only: numbers in the fictional
// +1 000 000 000x range, made-up texts. Every envelope the client builds must pass the gateway's EV1 + catalogue
// pipeline (EnvelopeReceiver), so the client cannot drift from the contract.

import Foundation
import SimCompanionCommands
import SimCompanionProtocol
import Testing

private let numberA = "+10000000001"
private let simRef = Data(repeating: 0x5A, count: 12)
private let callRef = Data(repeating: 0x3C, count: 12)
private let session = Data(repeating: 7, count: 16)

/// A link that records what the client sends and checks it like the gateway would.
private final class Link {
    var sent: [SCv1_Envelope] = []
    var up = true
    var seq: UInt64 = 0
    var sessionMs: UInt64 = 0
    var gateway = try! EnvelopeReceiver(localRole: .androidGateway, sessionID: [UInt8](session))

    func send(_ fill: (inout SCv1_Envelope) -> Void) -> Bool {
        guard up else { return false }
        var e = SCv1_Envelope()
        e.protocolMajor = 1
        e.protocolMinor = 1
        e.messageID = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        e.sessionID = session
        e.direction = .companionToGateway
        e.channel = .control
        seq += 1
        e.sequence = seq
        e.sentSessionMs = sessionMs
        fill(&e)
        let bytes: [UInt8] = try! e.serializedBytes()
        guard case .accepted = gateway.accept(arrivalChannel: SCv1_Channel.control.rawValue, payload: bytes) else {
            Issue.record("the gateway would reject \(String(describing: e.body))")
            return false
        }
        sent.append(e)
        return true
    }
}

private final class World {
    var now: UInt64 = 1_000
    let link = Link()
    let store = MemoryOperationStore()
    lazy var client = CommandClient(nowMs: { [unowned self] in self.now },
                                    random: { n in Data((0..<n).map { _ in UInt8.random(in: 0...255) }) },
                                    store: store)
    var changes = 0

    init(features: [SCv1_CatalogueFeature] = [.smsSend, .callDial, .callControl, .callEvents, .ussd, .smsSync]) {
        client.onChange = { [unowned self] in self.changes += 1 }
        client.sessionReady(minor: 1, authenticated: true, send: { [unowned self] f in self.link.send(f) })
        var s = SCv1_DeviceStatus()
        s.revision = 5
        s.features = features
        var sim = SCv1_SimStatus()
        sim.simRef = simRef
        sim.serviceState = .inService
        s.sims = [sim]
        client.receive(envelope { $0.deviceStatus = s })
    }

    func envelope(correlation: Data = Data(), _ fill: (inout SCv1_Envelope) -> Void) -> SCv1_Envelope {
        var e = SCv1_Envelope()
        e.protocolMajor = 1
        e.protocolMinor = 1
        e.correlationID = correlation
        fill(&e)
        return e
    }

    func update(_ id: Data, _ state: SCv1_OperationState, rev: UInt32, code: SCv1_ErrorCode = .unspecified,
                kind: SCv1_OperationKind = .smsSend, duplicate: Bool = false) {
        var u = SCv1_OperationUpdate()
        u.operationID = id
        u.kind = kind
        u.state = state
        u.revision = rev
        u.errorCode = code
        u.duplicate = duplicate
        client.receive(envelope { $0.operationUpdate = u })
    }

    func ringing(actions: [SCv1_CallAction] = [.answer, .reject, .end], rev: UInt64 = 1, status: SCv1_CallStatus = .ringingIn) {
        var c = SCv1_CallState()
        c.callRef = callRef
        c.revision = rev
        c.direction = .incoming
        c.status = status
        c.presentation = .unknown
        c.supportedActions = actions
        if status == .ended { c.endCause = .remote; c.supportedActions = [] }
        client.receive(envelope { $0.callState = c })
    }
}

struct CommandClientTests {
    @Test func smsIsBuiltWithIntentStoredFirstAndSentOnce() throws {
        let w = World()
        let id = try w.client.sendSms(simRef: simRef, to: numberA, body: "synthetic text").get()
        #expect(id.count == 16)
        #expect(w.store.saved.map(\.id) == [id], "stored before it is sent")
        #expect(w.link.sent.count == 1)
        let e = w.link.sent[0]
        #expect(e.operationID == id)
        #expect(e.ttlMs == 10_000)
        #expect(OperationIntent.of(e) == .smsSend(simRef: simRef, destination: numberA, body: "synthetic text", requestDeliveryReport: true))
        #expect(w.client.operations[id]?.intent == OperationIntent.of(e))
        #expect(w.client.operations[id]?.phase == .sending)
    }

    @Test func updatesFollowRevisionsAndKeepTheirMeanings() throws {
        let w = World()
        let id = try w.client.sendSms(simRef: simRef, to: numberA, body: "x").get()
        w.update(id, .submitted, rev: 192)
        #expect(w.client.operations[id]?.phase == .submitted)
        w.update(id, .sentReported, rev: 320)
        #expect(w.client.operations[id]?.phase == .sentReported)
        w.update(id, .submitted, rev: 192) // stale
        #expect(w.client.operations[id]?.phase == .sentReported)
        w.update(id, .deliveryReported, rev: 384)
        #expect(w.client.operations[id]?.phase == .deliveryReported)
        #expect(w.client.operations[id]?.phase.isFinal == true)
    }

    @Test func anUnknownStateIsOutcomeUnknownNeverSuccess() throws {
        let w = World()
        let id = try w.client.sendSms(simRef: simRef, to: numberA, body: "x").get()
        var u = SCv1_OperationUpdate()
        u.operationID = id
        u.kind = .smsSend
        u.state = .UNRECOGNIZED(42)
        u.revision = 9
        w.client.receive(w.envelope { $0.operationUpdate = u })
        #expect(w.client.operations[id]?.phase == .outcomeUnknown)
        #expect(w.client.operations[id]?.phase.issue == .outcomeUnknown)
    }

    @Test func refusalsBecomeStableIssues() throws {
        let cases: [(SCv1_ErrorCode, CommandIssue)] = [
            (.roleRequired, .roleNotHeld), (.emergencyNumberRefused, .emergencyNumberRefused),
            (.consentRequired, .consentRequired), (.commandExpired, .commandExpired),
            (.invalidTarget, .invalidTarget), (.simUnavailable, .simUnavailable), (.outcomeUnknown, .outcomeUnknown),
            (.peerUnpaired, .peerUnpaired), (.operationConflict, .operationConflict), (.targetNotFound, .callNotFound),
        ]
        for (code, issue) in cases {
            let w = World()
            let id = try w.client.dial(simRef: simRef, number: numberA).get()
            w.update(id, .refused, rev: 128, code: code, kind: .callDial)
            #expect(w.client.operations[id]?.phase == .refused(issue))
        }
        #expect(CommandIssue.from(SCv1_ErrorCode(rawValue: 999)!) == .failed)
    }

    @Test func noAutomaticResendAfterReconnectDeadlineOrError() throws {
        let w = World()
        let id = try w.client.sendSms(simRef: simRef, to: numberA, body: "x").get()
        #expect(w.link.sent.count == 1)
        w.client.sessionEnded()
        w.client.sessionReady(minor: 1, authenticated: true, send: { f in w.link.send(f) })
        w.now += 300_000
        w.client.tick()
        #expect(w.client.operations[id]?.phase == .noAnswer)
        var r = SCv1_ErrorReport()
        r.code = .storeUnavailable
        r.operationID = id
        w.client.receive(w.envelope { $0.error = r })
        w.client.tick()
        #expect(w.link.sent.filter { !$0.operationID.isEmpty }.count == 1, "the operation was sent once only")
        // A late answer still applies.
        w.update(id, .sentReported, rev: 320)
        #expect(w.client.operations[id]?.phase == .sentReported)
    }

    @Test func aCommandOnADownLinkIsNotSentAndNotRetried() throws {
        let w = World()
        w.link.up = false
        let id = try w.client.sendSms(simRef: simRef, to: numberA, body: "x").get()
        #expect(w.client.operations[id]?.phase == .notSent(.notConnected))
        w.link.up = true
        w.client.sessionReady(minor: 1, authenticated: true, send: { f in w.link.send(f) })
        w.client.tick()
        #expect(w.link.sent.isEmpty)
    }

    @Test func eachCommandHasItsOwnDeadline() throws {
        let w = World()
        w.ringing(actions: [.answer, .reject, .end, .dtmf])
        let sms = try w.client.sendSms(simRef: simRef, to: numberA, body: "x").get()
        let dtmf = try w.client.dtmf(callRef: callRef, digit: "5").get()
        w.update(sms, .submitted, rev: 192)
        w.update(dtmf, .submitted, rev: 192, kind: .callDtmf)
        w.now += 6_000
        w.client.tick()
        #expect(w.client.operations[dtmf]?.phase == .noAnswer)
        #expect(w.client.operations[sms]?.phase == .submitted, "an SMS may wait for its sent report much longer")
        w.now += 200_000
        w.client.tick()
        #expect(w.client.operations[sms]?.phase == .noAnswer)
    }

    @Test func localRefusalsSendNothing() {
        let w = World()
        #expect(w.client.dial(simRef: simRef, number: "*100#") == .failure(.serviceCodeRefused))
        #expect(w.client.dial(simRef: simRef, number: "12ab") == .failure(.invalidNumber))
        #expect(w.client.answer(callRef: callRef) == .failure(.callNotFound))
        w.ringing(actions: [.reject])
        #expect(w.client.answer(callRef: callRef) == .failure(.actionNotOffered))
        #expect(w.client.dtmf(callRef: callRef, digit: "A") == .failure(.invalidDigit))
        let noUssd = World(features: [.smsSend])
        #expect(noUssd.client.ussd(simRef: simRef, code: "*100#") == .failure(.featureNotServed))
        #expect(noUssd.client.dial(simRef: simRef, number: numberA) == .failure(.featureNotServed))
        #expect(w.link.sent.isEmpty && noUssd.link.sent.isEmpty)
    }

    @Test func nothingIsBuiltWithoutAnAuthenticatedMinorOneSession() {
        let w = World()
        w.client.sessionReady(minor: 0, authenticated: true, send: { f in w.link.send(f) })
        #expect(w.client.sendSms(simRef: simRef, to: numberA, body: "x") == .failure(.protocolTooOld))
        w.client.sessionReady(minor: 1, authenticated: false, send: { f in w.link.send(f) })
        #expect(w.client.sendSms(simRef: simRef, to: numberA, body: "x") == .failure(.notConnected))
        w.client.sessionEnded()
        #expect(w.client.sendSms(simRef: simRef, to: numberA, body: "x") == .failure(.notConnected))
        #expect(w.link.sent.isEmpty)
    }

    @Test func callCommandsCarryTheRefActionAndRevision() throws {
        let w = World()
        w.ringing(rev: 3)
        let id = try w.client.answer(callRef: callRef).get()
        let c = w.link.sent.last!.callCommand
        #expect(c.callRef == callRef && c.action == .answer && c.expectedRevision == 3)
        w.update(id, .completed, rev: 320, kind: .callAnswer)
        #expect(w.client.operations[id]?.phase == .completed)
    }

    @Test func callEventsFollowRevisionsAndEndedRefsStayEnded() {
        let w = World()
        w.ringing(rev: 2)
        w.ringing(actions: [.end], rev: 1, status: .active) // stale
        #expect(w.client.calls[callRef]?.status == .ringingIn)
        w.ringing(actions: [.end, .hold], rev: 3, status: .active)
        #expect(w.client.calls[callRef]?.status == .active)
        w.ringing(rev: 4, status: .ended)
        #expect(w.client.calls[callRef] == nil)
        w.ringing(rev: 5, status: .active) // after ENDED: dropped
        #expect(w.client.calls[callRef] == nil)
        var snap = SCv1_CallSnapshot()
        var c = SCv1_CallState()
        c.callRef = callRef
        c.revision = 9
        c.status = .active
        snap.calls = [c]
        w.client.receive(w.envelope { $0.callSnapshot = snap })
        #expect(w.client.calls[callRef] == nil, "a snapshot does not revive an ended call")
    }

    /// D22: after READY an empty `calls` is "not known yet" until the session's call_snapshot arrives (the CallKit plan
    /// keeps a ringing call through a short reconnect and must not take that empty list for "the call ended").
    @Test func callsAreKnownOnlyOnceTheSessionsSnapshotArrived() {
        let w = World()
        #expect(!w.client.callsKnown)
        w.ringing(rev: 1)
        #expect(!w.client.callsKnown, "a call_state is not the whole list")
        w.client.receive(w.envelope { $0.callSnapshot = SCv1_CallSnapshot() })
        #expect(w.client.callsKnown)
        w.client.sessionEnded()
        #expect(!w.client.callsKnown)
        w.client.sessionReady(minor: 1, authenticated: true, send: { [unowned w] f in w.link.send(f) })
        #expect(!w.client.callsKnown)
        w.client.receive(w.envelope { $0.callSnapshot = SCv1_CallSnapshot() })
        #expect(w.client.callsKnown)
    }

    @Test func eventGapsAskForSyncAndDuplicatesAreDropped() {
        let w = World()
        w.client.receive(w.envelope { e in
            var p = SCv1_SmsPage()
            p.nextCursor = Data([1])
            e.smsPage = p
        })
        func event(_ seq: UInt64) {
            var ev = SCv1_SmsEvent()
            ev.kind = .received
            ev.eventSeq = seq
            ev.message.id = seq
            ev.message.body = "synthetic"
            w.client.receive(w.envelope { $0.smsEvent = ev })
        }
        #expect(w.client.requestSync(.sms))
        let req = w.link.sent.last!
        var page = SCv1_SmsPage()
        page.nextCursor = Data([1, 2, 3])
        w.client.receive(w.envelope(correlation: req.messageID) { $0.smsPage = page })
        #expect(w.client.cursors[.sms] == Data([1, 2, 3]))
        #expect(!w.client.needsSync.contains(.sms))
        event(1)
        event(2)
        event(2)
        #expect(w.client.recentMessages.map(\.id) == [1, 2])
        #expect(!w.client.needsSync.contains(.sms))
        event(5)
        #expect(w.client.needsSync.contains(.sms))
    }

    @Test func syncSinceSetsTheLowerTimeBoundForSmsAndCallLogOnly() {
        let w = World(features: [.smsSync, .callLogSync, .contactsSync])
        #expect(w.client.requestSync(.sms, sinceMs: 1_700_000_000_000))
        #expect(w.link.sent.last!.syncRequest.minTimestampMs == 1_700_000_000_000)
        #expect(w.client.requestSync(.callLog, sinceMs: 5))
        #expect(w.link.sent.last!.syncRequest.minTimestampMs == 5)
        #expect(w.client.requestSync(.sms))
        #expect(w.link.sent.last!.syncRequest.minTimestampMs == 0) // default: no lower bound, as before
        #expect(w.client.requestSync(.contacts, sinceMs: 5))
        #expect(w.link.sent.last!.syncRequest.minTimestampMs == 0) // contacts have no time bound
    }

    @Test func anInvalidCursorRestartsFromTheBeginning() {
        let w = World()
        #expect(w.client.requestSync(.sms))
        let first = w.link.sent.last!
        var page = SCv1_SmsPage()
        page.nextCursor = Data([9])
        w.client.receive(w.envelope(correlation: first.messageID) { $0.smsPage = page })
        #expect(w.client.requestSync(.sms))
        let second = w.link.sent.last!
        #expect(second.syncRequest.cursor == Data([9]))
        var r = SCv1_ErrorReport()
        r.code = .cursorInvalid
        w.client.receive(w.envelope(correlation: second.messageID) { $0.error = r })
        #expect(w.client.cursors[.sms] == nil)
        #expect(w.client.needsSync.contains(.sms))
    }

    @Test func syncDatasetNamesTheRequestAnAnswerIsFor() {
        let w = World(features: [.smsSync, .callLogSync])
        #expect(w.client.requestSync(.sms))
        let sms = w.link.sent.last!
        #expect(w.client.requestSync(.callLog))
        let calls = w.link.sent.last!
        #expect(w.client.syncDataset(answering: sms.messageID) == .sms)
        #expect(w.client.syncDataset(answering: calls.messageID) == .callLog)
        #expect(w.client.syncDataset(answering: Data()) == nil) // events carry no correlation
        #expect(w.client.syncDataset(answering: Data(repeating: 1, count: 16)) == nil)
        var page = SCv1_SmsPage()
        page.nextCursor = Data([4])
        w.client.receive(w.envelope(correlation: sms.messageID) { $0.smsPage = page })
        #expect(w.client.syncDataset(answering: sms.messageID) == nil) // answered: forgotten
        w.client.sessionEnded()
        #expect(w.client.syncDataset(answering: calls.messageID) == nil) // a lost session's requests are gone
    }

    @Test func anExplicitFetchLeavesTheCursorSyncAlone() {
        let w = World(features: [.smsSync])
        #expect(w.client.requestSync(.sms))
        let cursorRequest = w.link.sent.last!
        var page = SCv1_SmsPage()
        page.nextCursor = Data([7])
        page.hasMore_p = true
        w.client.receive(w.envelope(correlation: cursorRequest.messageID) { $0.smsPage = page })
        #expect(w.client.cursors[.sms] == Data([7]) && w.client.needsSync.contains(.sms))
        // The fetch: ids only, no cursor, no time bound.
        let id = w.client.requestFetch(.sms, ranges: [11...UInt64(Int64.max)])
        let fetch = w.link.sent.last!
        #expect(id == fetch.messageID)
        #expect(fetch.syncRequest.dataset == .sms && fetch.syncRequest.cursor.isEmpty && fetch.syncRequest.pageSize == 50)
        #expect(fetch.syncRequest.fetchIds.map { [$0.first, $0.last] } == [[11, UInt64(Int64.max)]])
        // (`Link.send` passed it through the gateway's EnvelopeReceiver: the catalogue rules accept it.)
        #expect(w.client.fetchDataset(answering: fetch.messageID) == .sms)
        #expect(w.client.syncDataset(answering: fetch.messageID) == nil) // not a cursor sync answer
        #expect(w.client.fetchDataset(answering: cursorRequest.messageID) == nil)
        // Its page moves neither the cursor nor the need to sync, whatever its has_more.
        var answer = SCv1_SmsPage()
        answer.nextCursor = Data([1])
        w.client.receive(w.envelope(correlation: fetch.messageID) { $0.smsPage = answer })
        #expect(w.client.cursors[.sms] == Data([7]) && w.client.needsSync.contains(.sms))
        #expect(w.client.fetchDataset(answering: fetch.messageID) == nil) // answered: forgotten
        // A CURSOR_INVALID answering a fetch does not reset the cursor.
        let again = w.client.requestFetch(.sms, ranges: [1...5, 9...9])!
        var r = SCv1_ErrorReport()
        r.code = .cursorInvalid
        w.client.receive(w.envelope(correlation: again) { $0.error = r })
        #expect(w.client.cursors[.sms] == Data([7]))
        // Ranges outside the catalogue rule, or past the gateway's signed ids, are not sent.
        let sent = w.link.sent.count
        #expect(w.client.requestFetch(.sms, ranges: []) == nil)
        #expect(w.client.requestFetch(.sms, ranges: [0...4]) == nil)
        #expect(w.client.requestFetch(.sms, ranges: [5...9, 9...12]) == nil)
        #expect(w.client.requestFetch(.sms, ranges: [5...UInt64.max]) == nil)
        #expect(w.client.requestFetch(.callLog, ranges: [1...2]) == nil) // not served
        #expect(w.link.sent.count == sent)
        // Session numbers, and a lost session's fetch is forgotten.
        let session = w.client.sessionNumber
        let lost = w.client.requestFetch(.sms, ranges: [1...2])!
        w.client.sessionEnded()
        #expect(w.client.fetchDataset(answering: lost) == nil)
        #expect(w.client.requestFetch(.sms, ranges: [1...2]) == nil) // no session
        w.client.sessionReady(minor: 1, authenticated: true, send: { [unowned w] f in w.link.send(f) })
        #expect(w.client.sessionNumber == session + 1)
    }

    @Test func ussdTextIsHeldOnTheOperation() throws {
        let w = World()
        let id = try w.client.ussd(simRef: simRef, code: "*100#").get()
        var r = SCv1_UssdResponse()
        r.operationID = id
        r.text = "synthetic balance"
        w.client.receive(w.envelope { $0.ussdResponse = r })
        var end = SCv1_UssdSessionEnded()
        end.operationID = id
        end.reason = .completed
        w.client.receive(w.envelope { $0.ussdSessionEnded = end })
        #expect(w.client.operations[id]?.ussdText == "synthetic balance")
        #expect(w.client.operations[id]?.ussdEnded == .completed)
    }

    @Test func forgetPairingDropsWhatTheClientHeldAboutTheEarlierPhone() throws {
        // PRIVACY_DATA_MAP RC3: Unpair and a new pairing (`PhoneCenter.clear()`) wipe the client's records too.
        let w = World()
        let sms = try w.client.sendSms(simRef: simRef, to: numberA, body: "synthetic text").get()
        let ussd = try w.client.ussd(simRef: simRef, code: "*100#").get()
        var answer = SCv1_UssdResponse()
        answer.operationID = ussd
        answer.text = "synthetic balance"
        w.client.receive(w.envelope { $0.ussdResponse = answer })
        var ev = SCv1_SmsEvent()
        ev.kind = .received
        ev.eventSeq = 1
        ev.message.id = 1
        ev.message.address = numberA
        ev.message.body = "synthetic"
        w.client.receive(w.envelope { $0.smsEvent = ev })
        var missed = SCv1_MissedCall()
        missed.callRef = callRef
        missed.number = numberA
        w.client.receive(w.envelope { $0.missedCall = missed })
        // The earlier gateway's sync cursor (its epoch's prefix and its last row ids), and one request still in flight.
        #expect(w.client.requestSync(.sms))
        var page = SCv1_SmsPage()
        page.nextCursor = Data([0x53, 0x43, 1, 9, 9])
        page.hasMore_p = true
        w.client.receive(w.envelope(correlation: w.link.sent.last!.messageID) { $0.smsPage = page })
        #expect(w.client.requestSync(.sms))
        let inFlight = w.link.sent.last!
        #expect(w.client.operations.count == 2 && w.client.order.count == 2 && w.store.saved.count == 2)
        #expect(w.client.recentMessages.count == 1 && w.client.missedCalls.count == 1)
        #expect(w.client.cursors[.sms] != nil && w.client.deviceStatus != nil)
        let changes = w.changes
        w.client.forgetPairing()
        #expect(w.client.operations.isEmpty && w.client.order.isEmpty && w.store.saved.isEmpty)
        #expect(w.client.recentMessages.isEmpty && w.client.missedCalls.isEmpty)
        // Its cursors, sync requests and status (SIM labels, operator names, features) go too.
        #expect(w.client.cursors.isEmpty && w.client.deviceStatus == nil)
        #expect(w.changes > changes, "the model changed")
        #if DEBUG
        #expect(!w.client.debugResendSameOperation(sms), "its debug body is gone too")
        #endif
        // A late answer to the earlier request sets no cursor again.
        w.client.receive(w.envelope(correlation: inFlight.messageID) { $0.smsPage = page })
        #expect(w.client.cursors.isEmpty)
        // The client itself goes on: the next pairing's session and status; its first sync request carries no cursor of
        // the earlier gateway, and a new command is built, stored and sent.
        w.client.sessionReady(minor: 1, authenticated: true, send: { [unowned w] f in w.link.send(f) })
        var status = SCv1_DeviceStatus()
        status.revision = 1
        status.features = [.smsSend, .smsSync]
        w.client.receive(w.envelope { $0.deviceStatus = status })
        #expect(w.client.deviceStatus?.revision == 1)
        #expect(w.client.requestSync(.sms))
        #expect(w.link.sent.last!.syncRequest.cursor.isEmpty)
        let next = try w.client.sendSms(simRef: simRef, to: numberA, body: "synthetic text").get()
        #expect(w.client.order == [next] && w.store.saved.map(\.id) == [next])
    }

    @Test func operationsAreBoundedAndOneInFlightIsNeverDropped() throws {
        let w = World()
        // The first one still waits for its delivery report (in flight within its final deadline).
        let waiting = try w.client.sendSms(simRef: simRef, to: numberA, body: "synthetic text").get()
        w.update(waiting, .sentReported, rev: 1)
        // Then more settled ones (delivered) than the cap.
        var settled: [Data] = []
        for i in 0..<(CommandClient.maxOperations + 10) {
            let id = try w.client.sendSms(simRef: simRef, to: numberA, body: "synthetic \(i)").get()
            w.update(id, .deliveryReported, rev: 1)
            settled.append(id)
        }
        #expect(w.client.operations.count == CommandClient.maxOperations)
        #expect(w.client.operations[waiting] != nil, "in flight: never dropped")
        // The oldest settled ones went first; the store and the order follow the client.
        #expect(w.client.order == [waiting] + settled.suffix(CommandClient.maxOperations - 1))
        #expect(w.store.saved.map(\.id) == w.client.order)
        #if DEBUG
        #expect(!w.client.debugResendSameOperation(settled[0]), "a dropped operation's debug body is gone")
        #expect(w.client.debugResendSameOperation(settled[settled.count - 1]))
        #endif
        // Past its final deadline the waiting one may go, but only after every final one: its delivery report may still
        // come, and would still apply (`OperationPhase.noAnswer`).
        w.now += CommandDeadlines().smsFinalMs
        let next = try w.client.sendSms(simRef: simRef, to: numberA, body: "synthetic last").get()
        #expect(w.client.operations[waiting] != nil)
        #expect(w.client.order.count == CommandClient.maxOperations && w.client.order.first == waiting
                && w.client.order.last == next)
        // With nothing final left to drop, the oldest past its final deadline goes.
        let late = World()
        var sent: [Data] = []
        for i in 0..<CommandClient.maxOperations {
            let id = try late.client.sendSms(simRef: simRef, to: numberA, body: "synthetic \(i)").get()
            late.update(id, .sentReported, rev: 1)
            sent.append(id)
        }
        late.now += CommandDeadlines().smsFinalMs
        let more = try late.client.sendSms(simRef: simRef, to: numberA, body: "synthetic more").get()
        #expect(late.client.order == Array(sent.dropFirst()) + [more])
        #expect(late.store.saved.map(\.id) == late.client.order)
        // All in flight: none is dropped, whatever the cap (each settles by its final deadline).
        let busy = World()
        for i in 0..<(CommandClient.maxOperations + 5) {
            _ = try busy.client.sendSms(simRef: simRef, to: numberA, body: "synthetic \(i)").get()
        }
        #expect(busy.client.operations.count == CommandClient.maxOperations + 5)
        #expect(busy.store.saved.count == CommandClient.maxOperations + 5)
    }

    @Test func aLateDeliveryReportStillAppliesAfterManyLaterSends() throws {
        // An SMS whose delivery report comes long after its final deadline (the recipient's phone was off), while the
        // person sends more than `maxOperations` other commands, each settled: the final ones are dropped first, so the
        // late report still reaches the bubble ("Delivered").
        let w = World()
        let first = try w.client.sendSms(simRef: simRef, to: numberA, body: "synthetic text").get()
        w.update(first, .sentReported, rev: 1)
        w.now += CommandDeadlines().smsFinalMs + 60_000
        w.client.tick()
        for i in 0..<CommandClient.maxOperations {
            let id = try w.client.sendSms(simRef: simRef, to: numberA, body: "synthetic \(i)").get()
            w.update(id, .deliveryReported, rev: 1)
        }
        #expect(w.client.operations.count == CommandClient.maxOperations)
        w.update(first, .deliveryReported, rev: 2)
        #expect(w.client.operations[first]?.phase == .deliveryReported)
    }

    @Test func olderDeviceStatusIsDropped() {
        let w = World()
        var s = SCv1_DeviceStatus()
        s.revision = 4
        w.client.receive(w.envelope { $0.deviceStatus = s })
        #expect(w.client.deviceStatus?.revision == 5)
    }

    @Test func everyIssueHasEnglishAndPersianText() {
        for i in CommandIssue.allCases {
            #expect(!i.text(.en).isEmpty, "\(i) en")
            #expect(!i.text(.fa).isEmpty, "\(i) fa")
            #expect(i.text(.en) != i.text(.fa))
            #expect(i.rawValue.range(of: "^[a-z_]+$", options: .regularExpression) != nil)
        }
    }

    @Test func errorReportsDoNotOverwriteARecordedState() throws {
        let w = World()
        let id = try w.client.sendSms(simRef: simRef, to: numberA, body: "x").get()
        w.update(id, .submitted, rev: 192)
        var r = SCv1_ErrorReport()
        r.code = .operationConflict
        r.operationID = id
        w.client.receive(w.envelope { $0.error = r })
        #expect(w.client.operations[id]?.phase == .submitted)
        #expect(w.client.lastError == .operationConflict)
    }

    @Test func logLinesCarryNoNumberTextOrDigit() throws {
        let w = World()
        var lines: [String] = []
        w.client.onLog = { lines.append($0) }
        let id = try w.client.sendSms(simRef: simRef, to: numberA, body: "synthetic secret text").get()
        w.update(id, .submitted, rev: 192)
        w.ringing(actions: [.answer, .dtmf])
        _ = try w.client.dtmf(callRef: callRef, digit: "7").get()
        let u = try w.client.ussd(simRef: simRef, code: "*100#").get()
        var r = SCv1_UssdResponse()
        r.operationID = u
        r.text = "synthetic balance"
        w.client.receive(w.envelope { $0.ussdResponse = r })
        var ev = SCv1_SmsEvent()
        ev.kind = .received
        ev.eventSeq = 1
        ev.message.address = numberA
        ev.message.body = "synthetic incoming text"
        w.client.receive(w.envelope { $0.smsEvent = ev })
        #expect(!lines.isEmpty)
        let all = lines.joined(separator: "\n")
        for secret in [numberA, "0000000001", "synthetic", "*100#", "digit"] {
            #expect(!all.contains(secret), "log contains \(secret)")
        }
        // The DTMF digit as a whole field value (`…=7` then a space or the end). A bare "=7" also matched random hex
        // operation ids such as `op=77d2704b` and failed CI run 47410312802 about once in 16 runs.
        #expect(all.range(of: "=7( |\n|$)", options: .regularExpression) == nil, "log contains the DTMF digit")
    }

    #if DEBUG
    @Test func debugResendUsesTheSameIdAndIntent() throws {
        let w = World()
        let id = try w.client.sendSms(simRef: simRef, to: numberA, body: "x").get()
        #expect(w.client.debugResendSameOperation(id))
        #expect(w.link.sent.count == 2)
        #expect(w.link.sent[1].operationID == id)
        #expect(OperationIntent.of(w.link.sent[1]) == OperationIntent.of(w.link.sent[0]))
        w.update(id, .submitted, rev: 192)
        w.update(id, .submitted, rev: 192, duplicate: true)
        #expect(w.client.operations[id]?.duplicate == true)
    }

    @Test func debugStaleSmsIsStampedAtTheSessionStart() throws {
        let w = World()
        w.link.sessionMs = 60_000
        _ = try w.client.debugStaleSms(simRef: simRef, to: numberA, body: "x").get()
        #expect(w.link.sent.last?.sentSessionMs == 1)
        #expect(w.link.sent.last?.ttlMs == 1_000)
    }
    #endif
}
