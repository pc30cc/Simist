// Host tests of the WS-I CallKit plan, fed by the real command client where it matters. Synthetic data only.

import Foundation
import SimCompanionCommands
import SimCompanionPhone
import SimCompanionProtocol
import Testing

private let numberA = "+10000000001"
private let refA = Data(repeating: 0x3C, count: 12)
private let refB = Data(repeating: 0x4D, count: 12)

private func call(_ ref: Data, _ status: SCv1_CallStatus, rev: UInt64, direction: SCv1_CallDirection = .incoming,
                  actions: [SCv1_CallAction] = [], number: String = numberA,
                  presentation: SCv1_NumberPresentation = .allowed, op: Data = Data()) -> SCv1_CallState {
    var c = SCv1_CallState()
    c.callRef = ref
    c.revision = rev
    c.direction = direction
    c.status = status
    c.number = presentation == .allowed ? number : ""
    c.presentation = presentation
    c.supportedActions = actions
    c.operationID = op
    return c
}

private final class UUIDs {
    var n: UInt8 = 0
    func next() -> UUID {
        n += 1
        return UUID(uuid: (n, 0, 0, 0, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, 0))
    }
}

private func noDial(_: Data) -> OperationPhase? { nil }

@Suite struct CallKitPlannerTests {
    @Test func aRingingIncomingCallIsReportedOnce() {
        let ids = UUIDs()
        var p = CallKitPlanner(newUUID: ids.next)
        let c = call(refA, .ringingIn, rev: 1, actions: [.answer, .reject])
        let steps = p.update(calls: [refA: c], dialPhase: noDial)
        guard case .reportIncoming(let u, let handle)? = steps.first, steps.count == 1 else { Issue.record("\(steps)"); return }
        #expect(handle == numberA)
        #expect(p.update(calls: [refA: c], dialPhase: noDial).isEmpty)
        #expect(p.callRef(for: u) == refA)
    }

    @Test func aWithheldNumberIsReportedWithoutAHandle() {
        var p = CallKitPlanner(newUUID: UUIDs().next)
        let steps = p.update(calls: [refA: call(refA, .ringingIn, rev: 1, presentation: .restricted)], dialPhase: noDial)
        guard case .reportIncoming(_, let handle)? = steps.first else { Issue.record("no report"); return }
        #expect(handle.isEmpty)
    }

    @Test func callsNotRingingHereAreNeverReported() {
        var p = CallKitPlanner(newUUID: UUIDs().next)
        // Up after a reconnect, started on the Android phone, or an emergency call.
        var e = call(refB, .ringingIn, rev: 1)
        e.emergency = true
        let now = [refA: call(refA, .active, rev: 3, actions: [.end]),
                   Data(repeating: 9, count: 12): call(Data(repeating: 9, count: 12), .dialing, rev: 1, direction: .outgoing),
                   refB: e]
        #expect(p.update(calls: now, dialPhase: noDial).isEmpty)
        // Even when it later shows another state, an unmanaged call stays out of CallKit.
        #expect(p.update(calls: [refA: call(refA, .held, rev: 4)], dialPhase: noDial).isEmpty)
    }

    @Test func outgoingCallBindsByOperationAndReportsProgress() {
        let ids = UUIDs()
        var p = CallKitPlanner(newUUID: ids.next)
        let u = UUID()
        let op = Data(repeating: 0xD1, count: 16)
        p.outgoingStarted(u, operation: op)
        #expect(p.update(calls: [:], dialPhase: { _ in .accepted }).isEmpty)
        let dialing = call(refA, .dialing, rev: 1, direction: .outgoing, actions: [.end], op: op)
        #expect(p.update(calls: [refA: dialing], dialPhase: { _ in .completed }) == [.reportOutgoingConnecting(u)])
        #expect(p.uuid(for: refA) == u)
        let active = call(refA, .active, rev: 2, direction: .outgoing, actions: [.end, .hold, .dtmf], op: op)
        #expect(p.update(calls: [refA: active], dialPhase: noDial) == [.reportOutgoingConnected(u)])
        // Ended by the far end.
        p.noteEnded(refA, cause: .remote)
        #expect(p.update(calls: [:], dialPhase: noDial) == [.reportEnded(u, .remoteEnded)])
        #expect(p.activeUUIDs.isEmpty)
    }

    @Test func aDialWithoutACallEndsInCallKit() {
        for phase: OperationPhase in [.refused(.emergencyNumberRefused), .failed(.noService), .outcomeUnknown, .noAnswer, .notSent(.notConnected)] {
            var p = CallKitPlanner()
            let u = UUID()
            p.outgoingStarted(u, operation: Data(repeating: 1, count: 16))
            #expect(p.update(calls: [:], dialPhase: { _ in phase }) == [.reportEnded(u, .failed)])
        }
    }

    @Test func endingBeforeTheCallHasARefSendsTheEndOnceBound() {
        var p = CallKitPlanner()
        let u = UUID()
        let op = Data(repeating: 0xD2, count: 16)
        p.outgoingStarted(u, operation: op)
        #expect(p.userAction(.end, uuid: u) == .fulfillAndDefer)
        let dialing = call(refA, .dialing, rev: 1, direction: .outgoing, actions: [.end], op: op)
        #expect(p.update(calls: [refA: dialing], dialPhase: noDial) == [.send(.end(refA))])
        // CallKit already ended it: nothing more is reported when the gateway confirms.
        #expect(p.update(calls: [:], dialPhase: noDial).isEmpty)
    }

    @Test func userActionsBecomeCommandsOnlyWhenOffered() {
        var p = CallKitPlanner()
        var steps = p.update(calls: [refA: call(refA, .ringingIn, rev: 1, actions: [.answer, .reject])], dialPhase: noDial)
        guard case .reportIncoming(let u, _)? = steps.first else { Issue.record("no report"); return }
        #expect(p.userAction(.answer, uuid: u) == .send([.answer(refA)]))
        #expect(p.userAction(.setHeld(true), uuid: u) == .fail)
        #expect(p.userAction(.dtmf("1"), uuid: u) == .fail)
        #expect(p.userAction(.answer, uuid: UUID()) == .fail)
        steps = p.update(calls: [refA: call(refA, .active, rev: 2, actions: [.end, .hold, .dtmf])], dialPhase: noDial)
        #expect(steps.isEmpty)
        #expect(p.userAction(.answer, uuid: u) == .fail)
        #expect(p.userAction(.setHeld(true), uuid: u) == .send([.hold(refA)]))
        #expect(p.userAction(.setHeld(false), uuid: u) == .fulfill) // already active
        #expect(p.userAction(.dtmf("12#"), uuid: u) == .send([.dtmf(refA, "1"), .dtmf(refA, "2"), .dtmf(refA, "#")]))
        #expect(p.userAction(.dtmf("1,2"), uuid: u) == .fail)
        #expect(p.userAction(.dtmf("A"), uuid: u) == .fail)
        #expect(p.userAction(.end, uuid: u) == .send([.end(refA)]))
        // Ended by the user in CallKit: the gateway's ENDED is not reported back.
        p.noteEnded(refA, cause: .local)
        #expect(p.update(calls: [:], dialPhase: noDial).isEmpty)
    }

    @Test func anIncomingCallAnsweredOnTheAndroidPhoneLeavesCallKit() {
        var p = CallKitPlanner()
        guard case .reportIncoming(let u, _)? = p.update(calls: [refA: call(refA, .ringingIn, rev: 1, actions: [.answer])],
                                                          dialPhase: noDial).first else { Issue.record("no report"); return }
        #expect(p.update(calls: [refA: call(refA, .active, rev: 2, actions: [.end])], dialPhase: noDial)
                == [.reportEnded(u, .answeredElsewhere)])
        #expect(p.update(calls: [refA: call(refA, .held, rev: 3)], dialPhase: noDial).isEmpty)
        #expect(p.uuid(for: refA) == nil)
    }

    @Test func endWhileRingingRejects() {
        var p = CallKitPlanner()
        guard case .reportIncoming(let u, _)? = p.update(calls: [refA: call(refA, .ringingIn, rev: 1, actions: [.answer, .reject])],
                                                          dialPhase: noDial).first else { Issue.record("no report"); return }
        #expect(p.userAction(.end, uuid: u) == .send([.reject(refA)]))
        p.actionFailed(.end, uuid: u) // the client refused it locally: CallKit keeps the call
        p.noteEnded(refA, cause: .missed)
        #expect(p.update(calls: [:], dialPhase: noDial) == [.reportEnded(u, .unanswered)])
    }

    @Test func holdFromTheGatewayIsMirrored() {
        var p = CallKitPlanner()
        guard case .reportIncoming(let u, _)? = p.update(calls: [refA: call(refA, .ringingIn, rev: 1, actions: [.answer])],
                                                          dialPhase: noDial).first else { Issue.record("no report"); return }
        #expect(p.userAction(.answer, uuid: u) == .send([.answer(refA)]))
        #expect(p.update(calls: [refA: call(refA, .active, rev: 2, actions: [.hold])], dialPhase: noDial).isEmpty)
        #expect(p.update(calls: [refA: call(refA, .held, rev: 3, actions: [.unhold])], dialPhase: noDial) == [.requestHeld(u, true)])
        // CallKit's own SetHeld transaction for that comes back: nothing is sent.
        #expect(p.userAction(.setHeld(true), uuid: u) == .fulfill)
        #expect(p.update(calls: [refA: call(refA, .active, rev: 4, actions: [.hold])], dialPhase: noDial) == [.requestHeld(u, false)])
    }

    @Test func endReasons() {
        let cases: [(SCv1_DisconnectCause, CallEndReason)] = [(.missed, .unanswered), (.answeredElsewhere, .answeredElsewhere),
                                                             (.rejected, .declinedElsewhere), (.local, .declinedElsewhere),
                                                             (.busy, .failed), (.error, .failed), (.remote, .remoteEnded),
                                                             (.canceled, .unanswered), (.other, .remoteEnded)]
        for (cause, reason) in cases {
            var p = CallKitPlanner()
            guard case .reportIncoming(let u, _)? = p.update(calls: [refA: call(refA, .ringingIn, rev: 1)], dialPhase: noDial).first
            else { Issue.record("no report"); continue }
            p.noteEnded(refA, cause: cause)
            #expect(p.update(calls: [:], dialPhase: noDial) == [.reportEnded(u, reason)], "\(cause)")
        }
    }

    @Test func aLostSessionEndsEveryCallAndTheyAreNotReportedAgain() {
        var p = CallKitPlanner()
        guard case .reportIncoming(let u, _)? = p.update(calls: [refA: call(refA, .ringingIn, rev: 1)], dialPhase: noDial).first
        else { Issue.record("no report"); return }
        let v = UUID()
        p.outgoingStarted(v, operation: Data(repeating: 2, count: 16))
        let steps = p.sessionLost()
        #expect(Set(steps.map { "\($0)" }) == Set([CallKitStep.reportEnded(u, .failed), .reportEnded(v, .failed)].map { "\($0)" }))
        // After the reconnect the same call is still ringing on the gateway: not reported a second time.
        #expect(p.update(calls: [refA: call(refA, .ringingIn, rev: 2)], dialPhase: noDial).isEmpty)
    }

    @Test func withTheRealClientAnsweredCallFlow() throws {
        var sent: [SCv1_Envelope] = []
        let client = CommandClient(nowMs: { 1_000 }, random: { n in Data((0..<n).map { _ in UInt8.random(in: 0...255) }) })
        client.sessionReady(minor: 1, authenticated: true) { fill in
            var e = SCv1_Envelope()
            fill(&e)
            sent.append(e)
            return true
        }
        var s = SCv1_DeviceStatus()
        s.features = [.callControl, .callEvents, .callDial]
        s.revision = 1
        var e = SCv1_Envelope()
        e.deviceStatus = s
        client.receive(e)
        var p = CallKitPlanner()
        var ring = SCv1_Envelope()
        ring.callState = call(refA, .ringingIn, rev: 1, actions: [.answer, .reject])
        client.receive(ring)
        guard case .reportIncoming(let u, _)? = p.update(calls: client.calls, dialPhase: { client.operations[$0]?.phase }).first
        else { Issue.record("no report"); return }
        guard case .send(let reqs) = p.userAction(.answer, uuid: u), reqs == [.answer(refA)] else { Issue.record("no answer"); return }
        _ = try client.answer(callRef: refA).get()
        #expect(sent.last?.callCommand.action == .answer)
        var ended = SCv1_Envelope()
        ended.callState = call(refA, .ended, rev: 2)
        ended.callState.endCause = .remote
        p.noteEnded(refA, cause: ended.callState.endCause)
        client.receive(ended)
        #expect(client.calls.isEmpty)
        #expect(p.update(calls: client.calls, dialPhase: { client.operations[$0]?.phase }) == [.reportEnded(u, .remoteEnded)])
        #expect(sent.count == 1)
    }
}
