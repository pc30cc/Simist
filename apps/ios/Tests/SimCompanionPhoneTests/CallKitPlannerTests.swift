// Host tests of the WS-I CallKit plan under D22 (ADR-0010 Recommendation A, "The honest limit", Amendment 1), fed by the
// real command client where it matters. Synthetic data only (fictional +1 555 0100 xx numbers, made-up refs).

import Foundation
import SimCompanionCommands
import SimCompanionPhone
import SimCompanionProtocol
import Testing

private let numberA = "+1555010042"
private let refA = Data(repeating: 0x3C, count: 12)
private let refB = Data(repeating: 0x4D, count: 12)

private let ringOnly = CallKitPolicy(systemCallScreen: true)
private let withMedia = CallKitPolicy(systemCallScreen: true, mediaRoute: true)
private let wait = CallKitPlanner.mediaStartWaitMs
private let grace = CallKitPlanner.ringReconnectGraceMs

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

private let ringing = call(refA, .ringingIn, rev: 1, actions: [.answer, .reject])

/// A planner with a call ringing in CallKit (switch 1 on): the planner and the call's UUID.
private func ringingInCallKit(_ policy: CallKitPolicy = ringOnly) -> (CallKitPlanner, UUID)? {
    var p = CallKitPlanner(policy: policy, newUUID: UUIDs().next)
    guard case .reportIncoming(let u, _, _)? = p.update(calls: [refA: ringing], dialPhase: noDial).first else { return nil }
    return (p, u)
}

/// A call answered on this iPhone and kept in CallKit for its audio (Amendment 1), the audio running.
private func keptForMedia() -> (CallKitPlanner, UUID)? {
    guard case (var p, let u)? = ringingInCallKit(withMedia) else { return nil }
    #expect(p.userAction(.answer, uuid: u) == .send([.answer(refA)]))
    #expect(p.answerPerformed(u, nowMs: 1_000).isEmpty)
    #expect(p.mediaChanged(running: true).isEmpty)
    return (p, u)
}

/// No step tells the gateway to end or reject a call (a CXEndCallAction would).
private func sendsNoEnd(_ steps: [CallKitStep]) -> Bool {
    !steps.contains { if case .send(.end) = $0 { return true }; if case .send(.reject) = $0 { return true }; return false }
}

/// The App's send when the command client takes every command, and when it refuses them (not connected).
private func accepted(_: CallCommandRequest) -> CommandIssue? { nil }
private func notConnected(_: CallCommandRequest) -> CommandIssue? { .notConnected }

/// Records the commands a test's App hands to the command client (each one taken).
private final class Sent {
    var requests: [CallCommandRequest] = []
    var ok: (CallCommandRequest) -> CommandIssue? { { [self] r in requests.append(r); return nil } }
}

@Suite struct CallKitPlannerTests {
    // MARK: Switch 1

    @Test func theDefaultPolicyIsOff() {
        #expect(CallKitPlanner().policy == .off)
        #expect(CallKitPolicy.off == CallKitPolicy(systemCallScreen: false, mediaRoute: false))
    }

    @Test func switchOffUsesNoCallKitAndRingsAsANoticeRemovedWhenItStopsRinging() {
        var p = CallKitPlanner(newUUID: UUIDs().next)
        #expect(p.update(calls: [refA: ringing], dialPhase: noDial) == [.postNotice(.incoming, callRef: refA, handle: numberA)])
        #expect(p.update(calls: [refA: ringing], dialPhase: noDial).isEmpty, "once")
        #expect(!p.hasCalls)
        #expect(p.uuid(for: refA) == nil)
        #expect(p.notices(for: refA) == [.incoming])
        // Answered (here or on the Android phone): the notice goes at once, nothing goes to CallKit.
        #expect(p.update(calls: [refA: call(refA, .active, rev: 2, actions: [.end])], dialPhase: noDial)
                == [.removeNotice(.incoming, callRef: refA)])
        #expect(p.update(calls: [:], dialPhase: noDial).isEmpty)
        // A withheld number: a notice without a handle; it goes when the call is gone.
        #expect(p.update(calls: [refB: call(refB, .ringingIn, rev: 1, presentation: .restricted)], dialPhase: noDial)
                == [.postNotice(.incoming, callRef: refB, handle: "")])
        #expect(p.update(calls: [:], dialPhase: noDial) == [.removeNotice(.incoming, callRef: refB)])
        #expect(p.notices(for: refB).isEmpty)
    }

    @Test func aRingingIncomingCallIsReportedOnceWithItsCapabilities() {
        var p = CallKitPlanner(policy: ringOnly, newUUID: UUIDs().next)
        let steps = p.update(calls: [refA: ringing], dialPhase: noDial)
        guard case .reportIncoming(let u, let handle, let caps)? = steps.first, steps.count == 1 else {
            Issue.record("\(steps)"); return
        }
        #expect(handle == numberA)
        #expect(caps == .none, "a ringing call offers neither Hold nor the keypad")
        #expect(p.update(calls: [refA: ringing], dialPhase: noDial).isEmpty)
        #expect(p.callRef(for: u) == refA)
        #expect(p.uuid(for: refA) == u)
        #expect(p.hasCalls)
        #expect(p.notices(for: refA).isEmpty, "no notice next to CallKit")
    }

    @Test func aWithheldNumberIsReportedWithoutAHandle() {
        var p = CallKitPlanner(policy: ringOnly)
        let steps = p.update(calls: [refA: call(refA, .ringingIn, rev: 1, presentation: .restricted)], dialPhase: noDial)
        guard case .reportIncoming(_, let handle, _)? = steps.first else { Issue.record("no report"); return }
        #expect(handle.isEmpty)
    }

    @Test func callsStartedOrAnsweredOnTheAndroidPhoneAreNeverMirrored() {
        for policy in [CallKitPolicy.off, ringOnly, withMedia] {
            var p = CallKitPlanner(policy: policy, newUUID: UUIDs().next)
            var e = call(refB, .ringingIn, rev: 1, actions: [.answer, .reject])
            e.emergency = true
            let live: [Data: SCv1_CallState] = [
                refA: call(refA, .active, rev: 3, actions: [.end, .hold]), // answered or live when the link came back
                refB: e, // an emergency call rings neither in CallKit nor as a notice
            ]
            #expect(p.update(calls: live, dialPhase: noDial).isEmpty, "\(policy)")
            let dialledThere = call(refA, .dialing, rev: 4, direction: .outgoing, actions: [.end])
            #expect(p.update(calls: [refA: dialledThere], dialPhase: noDial).isEmpty)
            #expect(p.update(calls: [refA: call(refA, .held, rev: 5, direction: .outgoing, actions: [.unhold])],
                             dialPhase: noDial).isEmpty)
            #expect(!p.hasCalls)
            #expect(p.update(calls: [:], dialPhase: noDial).isEmpty)
        }
    }

    @Test func theSwitchAppliesToCallsThatStartRingingAfterTheChange() {
        var p = CallKitPlanner(newUUID: UUIDs().next)
        #expect(p.update(calls: [refA: ringing], dialPhase: noDial) == [.postNotice(.incoming, callRef: refA, handle: numberA)])
        p.policy = ringOnly
        #expect(p.update(calls: [refA: ringing], dialPhase: noDial).isEmpty, "the noticed call does not move to CallKit")
        let second = call(refB, .ringingIn, rev: 1, actions: [.answer, .reject])
        guard case .reportIncoming? = p.update(calls: [refA: ringing, refB: second], dialPhase: noDial).first else {
            Issue.record("a new call after the change rings in CallKit"); return
        }
    }

    // MARK: Ring only: the CallKit call ends at the answer

    @Test func anAnswerOnTheIPhoneEndsTheCallKitCallByAReportAndPostsTheHonestLimit() {
        guard case (var p, let u)? = ringingInCallKit() else { Issue.record("no report"); return }
        #expect(p.userAction(.answer, uuid: u) == .send([.answer(refA)]))
        let steps = p.answerPerformed(u, nowMs: 1_000)
        #expect(steps == [.reportEnded(u, .answeredElsewhere), .postNotice(.answeredOnAndroid, callRef: refA, handle: "")])
        #expect(sendsNoEnd(steps))
        #expect(!p.hasCalls)
        #expect(p.uuid(for: refA) == nil, "the app's call screen acts on the gateway directly from now on")
        #expect(p.userAction(.end, uuid: u) == .fail, "CallKit no longer has it")
        // The call goes on on the Android phone: never reported again, the notice stays until it ends.
        #expect(p.update(calls: [refA: call(refA, .active, rev: 2, actions: [.end, .hold, .dtmf])], dialPhase: noDial).isEmpty)
        #expect(p.update(calls: [refA: call(refA, .held, rev: 3, actions: [.unhold])], dialPhase: noDial).isEmpty)
        #expect(p.answerPerformed(u, nowMs: 2_000).isEmpty)
        p.noteEnded(refA, cause: .remote)
        #expect(p.update(calls: [:], dialPhase: noDial) == [.removeNotice(.answeredOnAndroid, callRef: refA)])
    }

    @Test func anAnswerOnTheAndroidPhoneEndsTheRingWithAnsweredElsewhere() {
        for policy in [ringOnly, withMedia] { // never kept for media: that would mirror the Android phone's answer
            for status: SCv1_CallStatus in [.active, .connecting, .held] {
                guard case (var p, let u)? = ringingInCallKit(policy) else { Issue.record("no report"); continue }
                let steps = p.update(calls: [refA: call(refA, status, rev: 2, actions: [.end, .hold])], dialPhase: noDial)
                #expect(steps == [.reportEnded(u, .answeredElsewhere)], "\(status)")
                #expect(!p.hasCalls)
                #expect(p.userAction(.answer, uuid: u) == .fail)
                #expect(p.update(calls: [refA: call(refA, .active, rev: 3, actions: [.end])], dialPhase: noDial).isEmpty)
                #expect(p.update(calls: [:], dialPhase: noDial).isEmpty, "ended once")
            }
        }
    }

    @Test func aDeclineOnTheIPhoneRejects() {
        guard case (var p, let u)? = ringingInCallKit() else { Issue.record("no report"); return }
        #expect(p.userAction(.end, uuid: u) == .send([.reject(refA)]))
        p.actionFailed(.end, uuid: u) // the client refused it locally: CallKit keeps the call
        p.noteEnded(refA, cause: .missed)
        #expect(p.update(calls: [:], dialPhase: noDial) == [.reportEnded(u, .unanswered)])
    }

    @Test func aDeclineThatWasSentIsNotReportedBack() {
        guard case (var p, let u)? = ringingInCallKit() else { Issue.record("no report"); return }
        #expect(p.userAction(.end, uuid: u) == .send([.reject(refA)]))
        p.noteEnded(refA, cause: .rejected)
        #expect(p.update(calls: [:], dialPhase: noDial).isEmpty, "CallKit ended it with the action")
    }

    @Test func endReasonsOfARingingCallFollowTether() {
        // An incoming call that ends while ringing here was not answered (whoever ended it), unless answered elsewhere.
        for (cause, reason) in [(SCv1_DisconnectCause.missed, CallEndReason.unanswered), (.rejected, .unanswered),
                                (.local, .unanswered), (.answeredElsewhere, .answeredElsewhere)] {
            guard case (var p, let u)? = ringingInCallKit() else { Issue.record("no report"); continue }
            p.noteEnded(refA, cause: cause)
            #expect(p.update(calls: [:], dialPhase: noDial) == [.reportEnded(u, reason)], "\(cause)")
        }
    }

    // MARK: Capabilities

    @Test func capabilitiesFollowTheGatewaysSupportedActions() {
        #expect(CallKitCapabilities([]) == .none)
        #expect(CallKitCapabilities([.answer, .reject, .end]) == .none)
        #expect(CallKitCapabilities([.hold]) == CallKitCapabilities(holding: true, dtmf: false))
        #expect(CallKitCapabilities([.unhold]) == CallKitCapabilities(holding: true, dtmf: false))
        #expect(CallKitCapabilities([.dtmf]) == CallKitCapabilities(holding: false, dtmf: true))
        #expect(CallKitCapabilities([.end, .hold, .dtmf]) == CallKitCapabilities(holding: true, dtmf: true))
        var p = CallKitPlanner(policy: ringOnly)
        let steps = p.update(calls: [refA: call(refA, .ringingIn, rev: 1, actions: [.answer, .reject, .dtmf])], dialPhase: noDial)
        guard case .reportIncoming(_, _, let caps)? = steps.first else { Issue.record("no report"); return }
        #expect(caps == CallKitCapabilities(holding: false, dtmf: true))
    }

    @Test func aCallKeptInCallKitIsToldWhenTheOfferChanges() {
        guard case (var p, let u)? = keptForMedia() else { Issue.record("not kept"); return }
        #expect(p.update(calls: [refA: call(refA, .active, rev: 2, actions: [.end, .hold, .dtmf])], dialPhase: noDial)
                == [.reportUpdate(u, CallKitCapabilities(holding: true, dtmf: true))])
        #expect(p.update(calls: [refA: call(refA, .active, rev: 3, actions: [.end, .hold, .dtmf])], dialPhase: noDial).isEmpty)
        #expect(p.update(calls: [refA: call(refA, .active, rev: 4, actions: [.end])], dialPhase: noDial)
                == [.reportUpdate(u, .none)])
    }

    // MARK: Actions on a call CallKit keeps (Amendment 1)

    @Test func userActionsBecomeCommandsOnlyWhenOffered() {
        guard case (var p, let u)? = ringingInCallKit(withMedia) else { Issue.record("no report"); return }
        #expect(p.userAction(.setHeld(true), uuid: u) == .fail)
        #expect(p.userAction(.dtmf("1"), uuid: u) == .fail)
        #expect(p.userAction(.answer, uuid: UUID()) == .fail)
        #expect(p.userAction(.answer, uuid: u) == .send([.answer(refA)]))
        #expect(p.answerPerformed(u, nowMs: 1_000).isEmpty)
        _ = p.mediaChanged(running: true)
        let steps = p.update(calls: [refA: call(refA, .active, rev: 2, actions: [.end, .hold, .dtmf])], dialPhase: noDial)
        #expect(steps == [.reportUpdate(u, CallKitCapabilities(holding: true, dtmf: true))], "answered here: no mirror")
        #expect(p.userAction(.answer, uuid: u) == .fulfill) // already active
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

    @Test func holdFromTheGatewayIsMirroredOnACallKeptInCallKit() {
        guard case (var p, let u)? = keptForMedia() else { Issue.record("not kept"); return }
        #expect(p.update(calls: [refA: call(refA, .active, rev: 2, actions: [.hold])], dialPhase: noDial)
                == [.reportUpdate(u, CallKitCapabilities(holding: true, dtmf: false))])
        #expect(p.update(calls: [refA: call(refA, .held, rev: 3, actions: [.unhold])], dialPhase: noDial) == [.requestHeld(u, true)])
        // CallKit's own SetHeld transaction for that comes back: nothing is sent.
        #expect(p.userAction(.setHeld(true), uuid: u) == .fulfill)
        #expect(p.update(calls: [refA: call(refA, .active, rev: 4, actions: [.hold])], dialPhase: noDial) == [.requestHeld(u, false)])
        p.mirrorFailed(u)
        #expect(p.userAction(.setHeld(false), uuid: u) == .fulfill, "already active")
    }

    @Test func endReasonsOfAnAnsweredCallFollowTether() {
        // An answered call: busy / congestion / error fail it, anything else is ended by the far end.
        for (cause, reason) in [(SCv1_DisconnectCause.busy, CallEndReason.failed), (.error, .failed), (.congestion, .failed),
                                (.remote, .remoteEnded), (.local, .remoteEnded), (.other, .remoteEnded)] {
            guard case (var p, let u)? = keptForMedia() else { Issue.record("not kept"); continue }
            _ = p.update(calls: [refA: call(refA, .active, rev: 2)], dialPhase: noDial)
            p.noteEnded(refA, cause: cause)
            #expect(p.update(calls: [:], dialPhase: noDial) == [.reportEnded(u, reason)], "\(cause)")
        }
    }

    // MARK: Amendment 1: the media route

    @Test func aCallAnsweredHereStaysWhileItsAudioRunsAndFallsBackWhenItStops() {
        guard case (var p, let u)? = ringingInCallKit(withMedia) else { Issue.record("no report"); return }
        #expect(p.userAction(.answer, uuid: u) == .send([.answer(refA)]))
        #expect(p.answerPerformed(u, nowMs: 1_000).isEmpty, "kept while its audio starts")
        let active = call(refA, .active, rev: 2)
        #expect(p.update(calls: [refA: active], dialPhase: noDial, nowMs: 1_000 + wait - 1).isEmpty)
        #expect(p.mediaChanged(running: true).isEmpty)
        #expect(p.update(calls: [refA: active], dialPhase: noDial, nowMs: 1_000 + wait + 60_000).isEmpty, "running: kept")
        #expect(p.hasCalls)
        let steps = p.mediaChanged(running: false)
        #expect(steps == [.reportEnded(u, .answeredElsewhere), .postNotice(.answeredOnAndroid, callRef: refA, handle: "")])
        #expect(sendsNoEnd(steps))
        #expect(!p.hasCalls)
        #expect(p.mediaChanged(running: true).isEmpty, "not back into CallKit")
        #expect(p.update(calls: [refA: active], dialPhase: noDial).isEmpty)
    }

    @Test func audioThatNeverStartsFallsBackToTheRingOnlyBehaviour() {
        guard case (var p, let u)? = ringingInCallKit(withMedia) else { Issue.record("no report"); return }
        _ = p.userAction(.answer, uuid: u)
        #expect(p.answerPerformed(u, nowMs: 1_000).isEmpty)
        let active = call(refA, .active, rev: 2)
        #expect(p.update(calls: [refA: active], dialPhase: noDial, nowMs: 1_000 + wait - 1).isEmpty)
        #expect(p.update(calls: [refA: active], dialPhase: noDial, nowMs: 1_000 + wait)
                == [.reportEnded(u, .answeredElsewhere), .postNotice(.answeredOnAndroid, callRef: refA, handle: "")])
        #expect(!p.hasCalls)
    }

    @Test func audioThatFailsToStartFallsBackAtOnce() {
        guard case (var p, let u)? = ringingInCallKit(withMedia) else { Issue.record("no report"); return }
        _ = p.userAction(.answer, uuid: u)
        #expect(p.answerPerformed(u, nowMs: 1_000).isEmpty)
        #expect(p.mediaChanged(running: false)
                == [.reportEnded(u, .answeredElsewhere), .postNotice(.answeredOnAndroid, callRef: refA, handle: "")])
    }

    @Test func audioAlreadyRunningKeepsTheAnsweredCall() {
        guard case (var p, let u)? = ringingInCallKit(withMedia) else { Issue.record("no report"); return }
        #expect(p.mediaChanged(running: true).isEmpty)
        _ = p.userAction(.answer, uuid: u)
        #expect(p.answerPerformed(u, nowMs: 1_000).isEmpty)
        #expect(p.update(calls: [refA: call(refA, .active, rev: 2)], dialPhase: noDial, nowMs: 1_000 + wait * 10).isEmpty)
        #expect(p.hasCalls)
    }

    // MARK: Calls dialled in the app

    @Test func dialsGoThroughCallKitOnlyWithAMediaRoute() {
        #expect(!CallKitPolicy.off.dialsThroughCallKit)
        #expect(!ringOnly.dialsThroughCallKit)
        #expect(!CallKitPolicy(systemCallScreen: false, mediaRoute: true).dialsThroughCallKit, "switch 1 off: no CallKit")
        #expect(withMedia.dialsThroughCallKit)
    }

    @Test func aDialWithoutCallKitIsTrackedForTheCallScreenOnly() {
        var p = CallKitPlanner(policy: ringOnly)
        let u = UUID()
        let op = Data(repeating: 0xD3, count: 16)
        p.outgoingStarted(u, operation: op, nowMs: 0, callKit: false)
        #expect(!p.hasCalls, "nothing in CallKit")
        #expect(p.needsClock, "its watchdog runs")
        #expect(p.unboundDial == u)
        #expect(!p.isCallKit(u))
        #expect(p.update(calls: [:], dialPhase: { _ in .accepted }).isEmpty)
        let dialing = call(refA, .dialing, rev: 1, direction: .outgoing, actions: [.end], op: op)
        #expect(p.update(calls: [refA: dialing], dialPhase: noDial) == [.dialBound(u, callRef: refA)])
        #expect(p.uuid(for: refA) == nil)
        #expect(p.activeUUIDs.isEmpty)
        #expect(!p.hasUnboundDial)
        let active = call(refA, .active, rev: 2, direction: .outgoing, actions: [.end, .hold, .dtmf], op: op)
        #expect(p.update(calls: [refA: active], dialPhase: noDial).isEmpty)
        #expect(p.update(calls: [:], dialPhase: noDial).isEmpty)
    }

    @Test func aDialWithoutCallKitThatFailsIsReportedToTheApp() {
        for phase: OperationPhase in [.refused(.emergencyNumberRefused), .failed(.noService), .outcomeUnknown, .noAnswer,
                                      .notSent(.notConnected)] {
            var p = CallKitPlanner()
            let u = UUID()
            p.outgoingStarted(u, operation: Data(repeating: 1, count: 16), callKit: false)
            #expect(p.update(calls: [:], dialPhase: { _ in phase }) == [.dialFailed(u)])
            #expect(!p.needsClock)
        }
        var p = CallKitPlanner()
        let u = UUID()
        p.outgoingStarted(u, operation: Data(repeating: 3, count: 16), nowMs: 1_000, callKit: false)
        #expect(p.update(calls: [:], dialPhase: { _ in .completed }, nowMs: 30_999).isEmpty)
        #expect(p.update(calls: [:], dialPhase: { _ in .completed }, nowMs: 31_000) == [.dialFailed(u)])
    }

    @Test func outgoingCallThroughCallKitBindsReportsProgressAndWaitsForItsAudio() {
        var p = CallKitPlanner(policy: withMedia)
        let u = UUID()
        let op = Data(repeating: 0xD1, count: 16)
        p.outgoingStarted(u, operation: op, callKit: true)
        #expect(p.update(calls: [:], dialPhase: { _ in .accepted }).isEmpty)
        let dialing = call(refA, .dialing, rev: 1, direction: .outgoing, actions: [.end], op: op)
        #expect(p.update(calls: [refA: dialing], dialPhase: { _ in .completed })
                == [.dialBound(u, callRef: refA), .reportOutgoingConnecting(u)])
        #expect(p.uuid(for: refA) == u)
        let active = call(refA, .active, rev: 2, direction: .outgoing, actions: [.end, .hold, .dtmf], op: op)
        #expect(p.update(calls: [refA: active], dialPhase: noDial, nowMs: 5_000)
                == [.reportUpdate(u, CallKitCapabilities(holding: true, dtmf: true)), .reportOutgoingConnected(u)])
        // No audio on the iPhone within the wait: the CallKit call ends, the app's call screen continues.
        #expect(p.update(calls: [refA: active], dialPhase: noDial, nowMs: 5_000 + wait - 1).isEmpty)
        let steps = p.update(calls: [refA: active], dialPhase: noDial, nowMs: 5_000 + wait)
        #expect(steps == [.reportEnded(u, .answeredElsewhere), .postNotice(.connectedOnAndroid, callRef: refA, handle: "")])
        #expect(sendsNoEnd(steps))
        p.noteEnded(refA, cause: .remote)
        #expect(p.update(calls: [:], dialPhase: noDial) == [.removeNotice(.connectedOnAndroid, callRef: refA)])
    }

    @Test func anOutgoingCallThroughCallKitEndsWhenTheFarEndHangsUp() {
        var p = CallKitPlanner(policy: withMedia)
        let u = UUID()
        let op = Data(repeating: 0xD4, count: 16)
        p.outgoingStarted(u, operation: op, callKit: true)
        _ = p.mediaChanged(running: true)
        _ = p.update(calls: [refA: call(refA, .dialing, rev: 1, direction: .outgoing, actions: [.end], op: op)], dialPhase: noDial)
        _ = p.update(calls: [refA: call(refA, .active, rev: 2, direction: .outgoing, actions: [.end], op: op)],
                     dialPhase: noDial, nowMs: 1_000)
        #expect(p.update(calls: [refA: call(refA, .active, rev: 3, direction: .outgoing, actions: [.end], op: op)],
                         dialPhase: noDial, nowMs: 1_000 + wait * 3).isEmpty, "its audio runs")
        p.noteEnded(refA, cause: .remote)
        #expect(p.update(calls: [:], dialPhase: noDial) == [.reportEnded(u, .remoteEnded)])
        #expect(p.activeUUIDs.isEmpty)
    }

    @Test func aDialThroughCallKitWithoutACallEndsInCallKit() {
        for phase: OperationPhase in [.refused(.emergencyNumberRefused), .failed(.noService), .outcomeUnknown, .noAnswer,
                                      .notSent(.notConnected)] {
            var p = CallKitPlanner(policy: withMedia)
            let u = UUID()
            p.outgoingStarted(u, operation: Data(repeating: 1, count: 16), callKit: true)
            #expect(p.update(calls: [:], dialPhase: { _ in phase }) == [.reportEnded(u, .failed)])
        }
        var p = CallKitPlanner(policy: withMedia)
        let u = UUID()
        p.outgoingStarted(u, operation: Data(repeating: 3, count: 16), nowMs: 1_000, callKit: true)
        #expect(p.update(calls: [:], dialPhase: { _ in .completed }, nowMs: 30_999).isEmpty)
        #expect(p.update(calls: [:], dialPhase: { _ in .completed }, nowMs: 31_000) == [.reportEnded(u, .failed)])
    }

    @Test func endingBeforeTheCallHasARefSendsTheEndOnceBound() {
        for viaCallKit in [true, false] {
            var p = CallKitPlanner(policy: withMedia)
            let u = UUID()
            let op = Data(repeating: 0xD2, count: 16)
            p.outgoingStarted(u, operation: op, callKit: viaCallKit)
            #expect(p.userAction(.end, uuid: u) == .fulfillAndDefer)
            #expect(p.unboundDial == nil, "no longer dialling for the call screen")
            let dialing = call(refA, .dialing, rev: 1, direction: .outgoing, actions: [.end], op: op)
            #expect(p.update(calls: [refA: dialing], dialPhase: noDial) == [.send(.end(refA))], "no dialBound: it was ended")
            // Ended already: nothing more is reported when the gateway confirms.
            #expect(p.update(calls: [:], dialPhase: noDial).isEmpty)
        }
    }

    // MARK: A short reconnect

    @Test func aRingingCallKeepsItsUUIDThroughAShortReconnect() {
        guard case (var p, let u)? = ringingInCallKit() else { Issue.record("no report"); return }
        #expect(p.sessionLost(nowMs: 1_000).isEmpty, "kept")
        #expect(p.hasCalls)
        #expect(p.needsClock)
        #expect(p.sessionLost(nowMs: 1_000 + grace - 1).isEmpty)
        // READY again, the session's call_snapshot not here yet: an empty list is not "the call ended".
        #expect(p.update(calls: [:], dialPhase: noDial, nowMs: 1_500, callsKnown: false).isEmpty)
        // The snapshot: still ringing, the same CallKit call (one call, one Recents entry).
        #expect(p.update(calls: [refA: ringing], dialPhase: noDial, nowMs: 1_600, callsKnown: true).isEmpty)
        #expect(p.uuid(for: refA) == u)
        #expect(p.userAction(.answer, uuid: u) == .send([.answer(refA)]))
        #expect(p.answerPerformed(u, nowMs: 2_000)
                == [.reportEnded(u, .answeredElsewhere), .postNotice(.answeredOnAndroid, callRef: refA, handle: "")])
    }

    @Test func aCallThatEndedDuringTheDropEndsOnceTheSnapshotSaysSo() {
        guard case (var p, let u)? = ringingInCallKit() else { Issue.record("no report"); return }
        #expect(p.sessionLost(nowMs: 1_000).isEmpty)
        #expect(p.update(calls: [:], dialPhase: noDial, nowMs: 1_500, callsKnown: true) == [.reportEnded(u, .unanswered)])
        #expect(!p.hasCalls)
    }

    @Test func aCallAnsweredOnTheAndroidPhoneDuringTheDropEndsWithAnsweredElsewhere() {
        guard case (var p, let u)? = ringingInCallKit() else { Issue.record("no report"); return }
        #expect(p.sessionLost(nowMs: 1_000).isEmpty)
        #expect(p.update(calls: [refA: call(refA, .active, rev: 2, actions: [.end])], dialPhase: noDial, nowMs: 1_500)
                == [.reportEnded(u, .answeredElsewhere)])
    }

    @Test func aSnapshotThatNeverComesEndsTheKeptCallAtTheGracesEnd() {
        guard case (var p, let u)? = ringingInCallKit() else { Issue.record("no report"); return }
        #expect(p.sessionLost(nowMs: 1_000).isEmpty)
        #expect(p.update(calls: [:], dialPhase: noDial, nowMs: 1_000 + grace - 1, callsKnown: false).isEmpty)
        #expect(p.update(calls: [:], dialPhase: noDial, nowMs: 1_000 + grace, callsKnown: false) == [.reportEnded(u, .unanswered)])
    }

    @Test func aRingingCallEndsWhenTheLinkStaysDownPastTheGrace() {
        guard case (var p, let u)? = ringingInCallKit() else { Issue.record("no report"); return }
        #expect(p.sessionLost(nowMs: 1_000).isEmpty)
        #expect(p.sessionLost(nowMs: 1_000 + grace) == [.reportEnded(u, .failed)])
        #expect(!p.needsClock)
        #expect(p.sessionLost(nowMs: 1_000 + grace + 1_000).isEmpty)
        // Back later and still ringing: it rings again (a new CallKit call).
        guard case .reportIncoming(let w, _, _)? = p.update(calls: [refA: ringing], dialPhase: noDial).first else {
            Issue.record("not reported again"); return
        }
        #expect(w != u)
    }

    @Test func everyOtherCallKitCallEndsAtTheLossAndIsNotShownAgain() {
        guard case (var p, let u)? = keptForMedia() else { Issue.record("not kept"); return }
        _ = p.update(calls: [refA: call(refA, .active, rev: 2, actions: [.end])], dialPhase: noDial)
        let v = UUID()
        p.outgoingStarted(v, operation: Data(repeating: 2, count: 16), callKit: true)
        let w = UUID()
        p.outgoingStarted(w, operation: Data(repeating: 4, count: 16), callKit: false)
        let steps = p.sessionLost(nowMs: 1_000)
        #expect(Set(steps.map { "\($0)" })
                == Set([CallKitStep.reportEnded(u, .failed), .reportEnded(v, .failed), .dialFailed(w)].map { "\($0)" }))
        #expect(!p.hasCalls)
        // After the reconnect the call is still up on the Android phone: shown in the app only.
        #expect(p.update(calls: [refA: call(refA, .active, rev: 9, actions: [.end])], dialPhase: noDial).isEmpty)
        // A call the gateway ended is never reported again.
        p.noteEnded(refA, cause: .remote)
        _ = p.update(calls: [:], dialPhase: noDial)
        #expect(p.update(calls: [refA: call(refA, .ringingIn, rev: 10)], dialPhase: noDial).isEmpty)
    }

    @Test func aDeclineWhileTheLinkIsDownStopsTheRingHereOnly() {
        guard case (var p, let u)? = ringingInCallKit() else { Issue.record("no report"); return }
        #expect(p.sessionLost(nowMs: 1_000).isEmpty)
        #expect(p.userAction(.answer, uuid: u) == .fail, "the Android phone cannot be reached")
        #expect(p.userAction(.end, uuid: u) == .fulfill)
        #expect(!p.hasCalls)
        // The call still rings on the Android phone after the reconnect: not rung here again.
        #expect(p.update(calls: [refA: ringing], dialPhase: noDial).isEmpty)
    }

    @Test func theIncomingNoticeSurvivesAShortDropAndGoesAtTheGracesEnd() {
        var p = CallKitPlanner()
        #expect(p.update(calls: [refA: ringing], dialPhase: noDial) == [.postNotice(.incoming, callRef: refA, handle: numberA)])
        #expect(!p.needsClock)
        #expect(p.sessionLost(nowMs: 1_000).isEmpty)
        #expect(p.needsClock)
        #expect(p.sessionLost(nowMs: 1_000 + grace - 1).isEmpty)
        #expect(p.sessionLost(nowMs: 1_000 + grace) == [.removeNotice(.incoming, callRef: refA)])
        #expect(!p.needsClock)
        // Back and still ringing: a fresh notice.
        #expect(p.update(calls: [refA: ringing], dialPhase: noDial) == [.postNotice(.incoming, callRef: refA, handle: numberA)])
    }

    @Test func theIncomingNoticeWaitsForTheSnapshotAfterAReconnect() {
        var p = CallKitPlanner()
        _ = p.update(calls: [refA: ringing], dialPhase: noDial)
        #expect(p.sessionLost(nowMs: 1_000).isEmpty)
        #expect(p.update(calls: [:], dialPhase: noDial, nowMs: 1_200, callsKnown: false).isEmpty)
        #expect(p.update(calls: [refA: ringing], dialPhase: noDial, nowMs: 1_300, callsKnown: true).isEmpty, "the same notice")
        #expect(p.update(calls: [:], dialPhase: noDial, nowMs: 1_400) == [.removeNotice(.incoming, callRef: refA)])
    }

    // MARK: CallKit refusals and resets

    // NF-1 (c): a refused report falls back, for that call, to the switch-off path's notice, removed when the call ends.
    @Test func aRefusedReportBecomesTheIncomingNoticeForThatCall() {
        for refusal in [CallKitRefusal.other, .doNotDisturb, .missingVoIPBackgroundMode] {
            guard case (var p, let u)? = ringingInCallKit() else { Issue.record("no report"); return }
            #expect(p.reportRefused(u, refusal) == [.postNotice(.incoming, callRef: refA, handle: numberA)], "\(refusal)")
            #expect(!p.hasCalls)
            #expect(p.notices(for: refA) == [.incoming])
            #expect(p.update(calls: [refA: ringing], dialPhase: noDial).isEmpty, "never reported again")
            p.noteEnded(refA, cause: .missed)
            #expect(p.update(calls: [:], dialPhase: noDial) == [.removeNotice(.incoming, callRef: refA)])
            #expect(p.notices(for: refA).isEmpty)
        }
        // Answered on the Android phone after the fallback: the notice goes at once.
        guard case (var q, let v)? = ringingInCallKit() else { Issue.record("no report"); return }
        _ = q.reportRefused(v, .other)
        #expect(q.update(calls: [refA: call(refA, .active, rev: 2, actions: [.end])], dialPhase: noDial)
                == [.removeNotice(.incoming, callRef: refA)])
    }

    @Test func aReportRefusedByThePersonsBlockListRingsNowhere() {
        guard case (var p, let u)? = ringingInCallKit() else { Issue.record("no report"); return }
        #expect(!CallKitRefusal.blockList.notifies)
        #expect(p.reportRefused(u, .blockList).isEmpty)
        #expect(!p.hasCalls)
        #expect(p.update(calls: [refA: ringing], dialPhase: noDial).isEmpty)
        #expect(p.update(calls: [:], dialPhase: noDial).isEmpty)
    }

    @Test func aRefusedReportOfACallThatStoppedRingingPostsNothing() {
        guard case (var p, let u)? = ringingInCallKit() else { Issue.record("no report"); return }
        #expect(p.update(calls: [refA: call(refA, .active, rev: 2)], dialPhase: noDial) == [.reportEnded(u, .answeredElsewhere)])
        #expect(p.reportRefused(u, .other).isEmpty)
        let other = UUID()
        #expect(p.reportRefused(other, .other).isEmpty, "an unknown UUID")
    }

    // NF-1 (e): `missingVoIPBackgroundMode` makes CallKit unavailable: later calls ring as notices, nothing dials through it.
    @Test func aMissingVoIPModeMakesCallKitUnavailableForTheCallsThatFollow() {
        guard case (var p, let u)? = ringingInCallKit(withMedia) else { Issue.record("no report"); return }
        #expect(p.ringsInCallKit)
        #expect(p.dialsThroughCallKit)
        _ = p.reportRefused(u, .missingVoIPBackgroundMode)
        #expect(p.callKitUnavailable)
        #expect(!p.ringsInCallKit)
        #expect(!p.dialsThroughCallKit)
        #expect(p.policy == withMedia, "the person's switch is not changed")
        let second = call(refB, .ringingIn, rev: 1, actions: [.answer, .reject])
        #expect(p.update(calls: [refA: ringing, refB: second], dialPhase: noDial)
                == [.postNotice(.incoming, callRef: refB, handle: numberA)])
        // Other refusals leave CallKit available.
        for refusal in [CallKitRefusal.other, .doNotDisturb, .blockList] {
            guard case (var q, let v)? = ringingInCallKit() else { Issue.record("no report"); return }
            _ = q.reportRefused(v, refusal)
            #expect(!q.callKitUnavailable, "\(refusal)")
            #expect(q.ringsInCallKit)
        }
        var r = CallKitPlanner(policy: withMedia)
        r.markCallKitUnavailable() // a transaction refused with the same code
        #expect(!r.dialsThroughCallKit)
        #expect(r.update(calls: [refA: ringing], dialPhase: noDial) == [.postNotice(.incoming, callRef: refA, handle: numberA)])
    }

    // NF-1 (b): a tap on the app's call screen. One command per tap; the request is computed at the tap.

    @Test func aTapGoesThroughCallKitOnlyWhileCallKitHoldsTheCall() {
        let sent = Sent()
        var off = CallKitPlanner()
        _ = off.update(calls: [refA: ringing], dialPhase: noDial)
        #expect(off.screenTap(.answer, callRef: refA, status: .ringingIn, send: sent.ok) == .done(nil), "switch 1 off")
        #expect(sent.requests == [.answer(refA)])
        guard case (var p, let u)? = ringingInCallKit() else { Issue.record("no report"); return }
        #expect(p.screenTap(.end, callRef: refB, status: .active, send: sent.ok) == .done(nil), "a call CallKit does not hold")
        #expect(sent.requests.last == .end(refB))
        #expect(p.screenTap(.answer, callRef: refA, status: .ringingIn, send: sent.ok) == .throughCallKit(u))
        #expect(sent.requests.count == 2, "nothing sent directly while CallKit holds the call")
        #expect(p.isScreenTap(.answer, uuid: u))
        #expect(!p.isScreenTap(.end, uuid: u))
        let answered = p.perform(.answer, uuid: u, connected: true, send: sent.ok)
        #expect(answered == ActionOutcome(fulfill: true, showCall: refA))
        #expect(sent.requests.last == .answer(refA))
        #expect(!p.isScreenTap(.answer, uuid: u), "performed")
        _ = p.answerPerformed(u, nowMs: 1_000) // ring only: CallKit lets the call go
        #expect(p.screenTap(.setHeld(true), callRef: refA, status: .active, send: sent.ok) == .done(nil),
                "after the answer the app acts directly")
        #expect(p.screenTap(.dtmf("5"), callRef: refA, status: .active, send: sent.ok) == .done(nil))
        #expect(sent.requests.suffix(2) == [.hold(refA), .dtmf(refA, "5")])
        #expect(p.screenTap(.dtmf("56"), callRef: refA, status: .active, send: sent.ok) == .done(.invalidDigit))
        #expect(sent.requests.count == 5, "an invalid key sends nothing")
        // The client's refusal of a direct command is shown.
        #expect(p.screenTap(.end, callRef: refA, status: .active, send: notConnected) == .done(.notConnected))
    }

    @Test func aTapCallKitRefusedIsSentDirectlyOnce() {
        let sent = Sent()
        guard case (var p, let u)? = ringingInCallKit() else { Issue.record("no report"); return }
        #expect(p.screenTap(.end, callRef: refA, status: .ringingIn, send: sent.ok) == .throughCallKit(u))
        #expect(p.screenTapRefused(.end, uuid: u, send: sent.ok) == .done(nil))
        #expect(sent.requests == [.reject(refA)], "a decline of a ringing call rejects it")
        #expect(p.screenTapRefused(.end, uuid: u, send: sent.ok) == .nothing, "once")
        // A tap CallKit performed is never also sent directly.
        #expect(p.screenTap(.answer, callRef: refA, status: .ringingIn, send: sent.ok) == .throughCallKit(u))
        #expect(p.perform(.answer, uuid: u, connected: true, send: sent.ok).fulfill)
        #expect(p.screenTapRefused(.answer, uuid: u, send: sent.ok) == .nothing)
        #expect(p.screenTapRefused(.setHeld(true), uuid: UUID(), send: sent.ok) == .nothing, "unknown tap")
        #expect(sent.requests == [.reject(refA), .answer(refA)])
    }

    @Test func aRefusedTapIsStillSentWhenCallKitLetTheCallGoMeanwhile() {
        let sent = Sent()
        guard case (var p, let u)? = ringingInCallKit() else { Issue.record("no report"); return }
        #expect(p.screenTap(.end, callRef: refA, status: .ringingIn, send: sent.ok) == .throughCallKit(u))
        _ = p.reportRefused(u, .other) // CallKit never had it: the transaction fails with an unknown UUID
        #expect(p.screenTapRefused(.end, uuid: u, send: sent.ok) == .done(nil))
        #expect(sent.requests == [.reject(refA)])
    }

    // Review of D22, finding 6: the command of a refused tap is the one the person saw, computed at the tap.
    @Test func aRefusedDeclineStillRejectsWhenTheAndroidPhoneAnsweredMeanwhile() {
        let sent = Sent()
        guard case (var p, let u)? = ringingInCallKit() else { Issue.record("no report"); return }
        #expect(p.screenTap(.end, callRef: refA, status: .ringingIn, send: sent.ok) == .throughCallKit(u))
        // Answered on the Android phone before CallKit refused the tap's transaction.
        #expect(p.update(calls: [refA: call(refA, .active, rev: 2, actions: [.end])], dialPhase: noDial)
                == [.reportEnded(u, .answeredElsewhere)])
        #expect(p.screenTapRefused(.end, uuid: u, send: sent.ok) == .done(nil))
        #expect(sent.requests == [.reject(refA)], "never an end, which would hang up the answered call")
    }

    // Review of D22, finding 5: CallKit performs a tap after the plan let its call go: the tap is still sent, once.
    @Test func aTapCallKitPerformsAfterThePlanLetTheCallGoIsSentDirectly() {
        let sent = Sent()
        guard case (var p, let u)? = keptForMedia() else { Issue.record("not kept"); return }
        let active = call(refA, .active, rev: 2, actions: [.end, .hold, .dtmf])
        _ = p.update(calls: [refA: active], dialPhase: noDial)
        #expect(p.screenTap(.dtmf("5"), callRef: refA, status: .active, send: sent.ok) == .throughCallKit(u))
        // The audio stops: the call falls back to ring only, its CallKit call ends by a report.
        #expect(p.mediaChanged(running: false).first == .reportEnded(u, .answeredElsewhere))
        // CallKit had the action queued and performs it now.
        let out = p.perform(.dtmf("5"), uuid: u, connected: true, send: sent.ok)
        #expect(out == ActionOutcome(fulfill: false, issue: nil))
        #expect(sent.requests == [.dtmf(refA, "5")], "sent directly")
        #expect(p.screenTapRefused(.dtmf("5"), uuid: u, send: sent.ok) == .nothing, "once")
        // An action from CallKit's own screen for a call the plan let go owes nothing.
        #expect(p.perform(.setHeld(true), uuid: u, connected: true, send: sent.ok) == ActionOutcome(fulfill: false))
        #expect(sent.requests.count == 1)
    }

    // A tap CallKit performs but that cannot be done is shown on the call screen (the tap is read before the action
    // takes it).
    @Test func aTapThatCannotBeDoneIsShown() {
        let sent = Sent()
        guard case (var p, let u)? = ringingInCallKit() else { Issue.record("no report"); return }
        #expect(p.screenTap(.setHeld(true), callRef: refA, status: .ringingIn, send: sent.ok) == .throughCallKit(u))
        #expect(p.perform(.setHeld(true), uuid: u, connected: true, send: sent.ok)
                == ActionOutcome(fulfill: false, issue: .actionNotOffered))
        #expect(p.screenTap(.setHeld(true), callRef: refA, status: .ringingIn, send: sent.ok) == .throughCallKit(u))
        #expect(p.perform(.setHeld(true), uuid: u, connected: false, send: sent.ok)
                == ActionOutcome(fulfill: false, issue: .notConnected))
        // The same action from CallKit's own screen: CallKit shows its failure, the app shows nothing.
        #expect(p.perform(.setHeld(true), uuid: u, connected: true, send: sent.ok) == ActionOutcome(fulfill: false))
        #expect(sent.requests.isEmpty)
    }

    // Review of D22, finding 4: a fulfilled end lets the CallKit call go, also when the Android phone answers meanwhile.
    @Test func aFulfilledDeclineLetsTheCallGoEvenIfTheAndroidPhoneAnswersIt() {
        let sent = Sent()
        guard case (var p, let u)? = ringingInCallKit() else { Issue.record("no report"); return }
        #expect(p.perform(.end, uuid: u, connected: true, send: sent.ok) == ActionOutcome(fulfill: true))
        #expect(sent.requests == [.reject(refA)])
        #expect(!p.hasCalls)
        #expect(!p.needsClock)
        // The reject came too late: the Android phone answered. Not CallKit's any more, not reported again.
        #expect(p.update(calls: [refA: call(refA, .active, rev: 2, actions: [.end, .hold])], dialPhase: noDial).isEmpty)
        #expect(p.screenTap(.setHeld(true), callRef: refA, status: .active, send: sent.ok) == .done(nil), "taps go directly")
        // A failed send keeps the call in CallKit as it was.
        guard case (var q, let v)? = ringingInCallKit() else { Issue.record("no report"); return }
        #expect(q.perform(.end, uuid: v, connected: true, send: notConnected)
                == ActionOutcome(fulfill: false, issue: .notConnected))
        #expect(q.hasCalls)
    }

    // Review of D22, finding 7: a failed answer lets the CallKit call go (iOS may drop it) and rings as the notice.
    @Test func aFailedAnswerLetsTheCallGoAndRingsAsTheNotice() {
        // The client refused the answer: CallKit is told the call ended, the notice rings now.
        guard case (var p, let u)? = ringingInCallKit() else { Issue.record("no report"); return }
        let out = p.perform(.answer, uuid: u, connected: true, send: notConnected)
        #expect(out == ActionOutcome(fulfill: false, issue: .notConnected,
                                     steps: [.reportEnded(u, .failed), .postNotice(.incoming, callRef: refA, handle: numberA)]))
        #expect(!p.hasCalls)
        #expect(p.update(calls: [refA: ringing], dialPhase: noDial).isEmpty, "not reported to CallKit again")
        #expect(p.update(calls: [refA: call(refA, .active, rev: 2, actions: [.end])], dialPhase: noDial)
                == [.removeNotice(.incoming, callRef: refA)])
        // The gateway does not offer an answer: the same.
        guard case (var q, let v)? = ringingInCallKit() else { Issue.record("no report"); return }
        _ = q.update(calls: [refA: call(refA, .ringingIn, rev: 2, actions: [.reject])], dialPhase: noDial)
        #expect(q.perform(.answer, uuid: v, connected: true, send: accepted).steps
                == [.reportEnded(v, .failed), .postNotice(.incoming, callRef: refA, handle: numberA)])
        // While the link is down: the notice is owed until the call is known to ring again.
        guard case (var r, let w)? = ringingInCallKit() else { Issue.record("no report"); return }
        #expect(r.sessionLost(nowMs: 1_000).isEmpty)
        #expect(r.perform(.answer, uuid: w, connected: false, send: accepted)
                == ActionOutcome(fulfill: false, steps: [.reportEnded(w, .failed)]))
        #expect(r.update(calls: [:], dialPhase: noDial, nowMs: 1_500, callsKnown: false).isEmpty)
        #expect(r.update(calls: [refA: ringing], dialPhase: noDial, nowMs: 1_600, callsKnown: true)
                == [.postNotice(.incoming, callRef: refA, handle: numberA)])
        // Gone by the time it is known: nothing is owed any more.
        guard case (var t, let x)? = ringingInCallKit() else { Issue.record("no report"); return }
        _ = t.sessionLost(nowMs: 1_000)
        _ = t.perform(.answer, uuid: x, connected: false, send: accepted)
        #expect(t.update(calls: [:], dialPhase: noDial, nowMs: 1_500, callsKnown: true).isEmpty)
        #expect(t.update(calls: [refA: ringing], dialPhase: noDial).isEmpty, "a later ring of that call stays off CallKit")
    }

    // NIT of the review: "Cancel" while a CallKit dial has no call yet is a tap like the others.
    @Test func cancellingACallKitDialIsATapLikeTheOthers() {
        let sent = Sent()
        var p = CallKitPlanner(policy: withMedia)
        let u = UUID()
        let op = Data(repeating: 0xD6, count: 16)
        p.outgoingStarted(u, operation: op, callKit: true)
        #expect(p.cancelDial() == .throughCallKit(u))
        // CallKit refused to end it: CallKit is told it ended, the end follows once the call is bound.
        #expect(p.screenTapRefused(.end, uuid: u, send: sent.ok) == .steps([.reportEnded(u, .failed)]))
        #expect(p.unboundDial == nil)
        let dialing = call(refA, .dialing, rev: 1, direction: .outgoing, actions: [.end], op: op)
        #expect(p.update(calls: [refA: dialing], dialPhase: noDial) == [.send(.end(refA))])
        #expect(sent.requests.isEmpty)
        // CallKit performs it: the end is deferred as before.
        var q = CallKitPlanner(policy: withMedia)
        q.outgoingStarted(u, operation: op, callKit: true)
        #expect(q.cancelDial() == .throughCallKit(u))
        #expect(q.perform(.end, uuid: u, connected: true, send: sent.ok) == ActionOutcome(fulfill: true))
        #expect(q.screenTapRefused(.end, uuid: u, send: sent.ok) == .nothing)
        #expect(q.update(calls: [refA: dialing], dialPhase: noDial) == [.send(.end(refA))])
        // Without CallKit: nothing goes through CallKit; the end follows once bound.
        var r = CallKitPlanner()
        r.outgoingStarted(u, operation: op, callKit: false)
        #expect(r.cancelDial() == .nothing)
        #expect(r.update(calls: [refA: dialing], dialPhase: noDial) == [.send(.end(refA))])
        var none = CallKitPlanner()
        #expect(none.cancelDial() == .nothing, "no dial")
    }

    @Test func directRequestsAreOneCommandPerTap() {
        #expect(CallKitPlanner.directRequest(.answer, callRef: refA, status: .ringingIn) == .answer(refA))
        #expect(CallKitPlanner.directRequest(.end, callRef: refA, status: .ringingIn) == .reject(refA))
        for status: SCv1_CallStatus? in [.active, .held, .dialing, .ringingOut, .connecting, nil] {
            #expect(CallKitPlanner.directRequest(.end, callRef: refA, status: status) == .end(refA))
        }
        #expect(CallKitPlanner.directRequest(.setHeld(true), callRef: refA, status: .active) == .hold(refA))
        #expect(CallKitPlanner.directRequest(.setHeld(false), callRef: refA, status: .held) == .unhold(refA))
        #expect(CallKitPlanner.directRequest(.dtmf("#"), callRef: refA, status: .active) == .dtmf(refA, "#"))
        #expect(CallKitPlanner.directRequest(.dtmf("12"), callRef: refA, status: .active) == nil)
        #expect(CallKitPlanner.directRequest(.dtmf(""), callRef: refA, status: .active) == nil)
        #expect(CallKitPlanner.directRequest(.dtmf("A"), callRef: refA, status: .active) == nil)
    }

    @Test func withTheRealClientEachTapSendsExactlyOneCommand() throws {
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
        var status = SCv1_Envelope()
        status.deviceStatus = s
        client.receive(status)
        var snapshot = SCv1_Envelope()
        snapshot.callSnapshot = SCv1_CallSnapshot()
        client.receive(snapshot)
        var ring = SCv1_Envelope()
        ring.callState = call(refA, .ringingIn, rev: 1, actions: [.answer, .reject])
        client.receive(ring)
        let phase: (Data) -> OperationPhase? = { client.operations[$0]?.phase }
        // The App's send: the command client's own calls (`PhoneCenter.send`).
        let send: (CallCommandRequest) -> CommandIssue? = { r in
            let result: Result<Data, CommandIssue>
            switch r {
            case .answer(let ref): result = client.answer(callRef: ref)
            case .reject(let ref): result = client.reject(callRef: ref)
            case .end(let ref): result = client.end(callRef: ref)
            case .hold(let ref): result = client.hold(callRef: ref)
            case .unhold(let ref): result = client.unhold(callRef: ref)
            case .dtmf(let ref, let d): result = client.dtmf(callRef: ref, digit: d)
            }
            if case .failure(let issue) = result { return issue }
            return nil
        }
        var p = CallKitPlanner(policy: ringOnly)
        guard case .reportIncoming(let u, _, _)? = p.update(calls: client.calls, dialPhase: phase).first else {
            Issue.record("no report"); return
        }
        // Tap "Answer": CallKit refuses the transaction, the answer goes directly, once.
        let ringingStatus = client.calls[refA]?.status
        #expect(p.screenTap(.answer, callRef: refA, status: ringingStatus, send: send) == .throughCallKit(u))
        #expect(sent.isEmpty)
        #expect(p.screenTapRefused(.answer, uuid: u, send: send) == .done(nil))
        #expect(p.screenTapRefused(.answer, uuid: u, send: send) == .nothing)
        #expect(sent.count == 1)
        #expect(sent.last?.callCommand.action == .answer)
        // The gateway answered: the CallKit call ends by a report, nothing more is sent.
        var active = SCv1_Envelope()
        active.callState = call(refA, .active, rev: 2, actions: [.end, .hold, .dtmf])
        client.receive(active)
        #expect(p.update(calls: client.calls, dialPhase: phase) == [.reportEnded(u, .answeredElsewhere)])
        // Taps on the app's screen now go directly, one command each.
        for tap in [CallUserAction.setHeld(true), .dtmf("7"), .end] {
            let now = client.calls[refA]?.status
            #expect(p.screenTap(tap, callRef: refA, status: now, send: send) == .done(nil))
        }
        #expect(sent.count == 4)
        #expect(sent.map(\.callCommand.action) == [.answer, .hold, .dtmf, .end])
        // A second call rings in CallKit; a tap that CallKit performs sends its one command through `perform`.
        var ring2 = SCv1_Envelope()
        ring2.callState = call(refB, .ringingIn, rev: 1, actions: [.answer, .reject])
        client.receive(ring2)
        guard case .reportIncoming(let v, _, _)? = p.update(calls: client.calls, dialPhase: phase).first else {
            Issue.record("no second report"); return
        }
        let secondStatus = client.calls[refB]?.status
        #expect(p.screenTap(.end, callRef: refB, status: secondStatus, send: send) == .throughCallKit(v))
        #expect(p.perform(.end, uuid: v, connected: client.connected, send: send) == ActionOutcome(fulfill: true))
        #expect(p.screenTapRefused(.end, uuid: v, send: send) == .nothing)
        #expect(sent.count == 5)
        #expect(sent.last?.callCommand.action == .reject)
    }

    // Review of D22 (mutant M1): the notice of a refused report only while the call rings.
    @Test func aRefusedReportPostsTheNoticeOnlyWhileTheCallRings() {
        guard case (var p, let u)? = ringingInCallKit() else { Issue.record("no report"); return }
        // A status the gateway should not send for a call ringing in: no longer ringing, not answered.
        #expect(p.update(calls: [refA: call(refA, .unspecified, rev: 2)], dialPhase: noDial).isEmpty)
        #expect(p.hasCalls)
        #expect(p.reportRefused(u, .other).isEmpty)
        #expect(p.notices(for: refA).isEmpty)
    }

    // Review of D22 (mutant M4): while the link is down the plan knows no call; a refused report rings as the notice
    // once the call is known to ring again.
    @Test func aRefusedReportWhileTheLinkIsDownRingsAsTheNoticeOnceTheCallIsKnown() {
        guard case (var p, let u)? = ringingInCallKit() else { Issue.record("no report"); return }
        #expect(p.sessionLost(nowMs: 1_000).isEmpty)
        #expect(p.reportRefused(u, .other).isEmpty, "the calls of the lost session are not known")
        #expect(p.update(calls: [:], dialPhase: noDial, nowMs: 1_200, callsKnown: false).isEmpty)
        #expect(p.update(calls: [refA: ringing], dialPhase: noDial, nowMs: 1_300, callsKnown: true)
                == [.postNotice(.incoming, callRef: refA, handle: numberA)])
        #expect(p.update(calls: [:], dialPhase: noDial) == [.removeNotice(.incoming, callRef: refA)])
    }

    // NIT of the review: a refused report posts no notice for a call answered meanwhile from the app's screen.
    @Test func aRefusedReportPostsNoNoticeForACallAnsweredMeanwhile() {
        guard case (var p, let u)? = ringingInCallKit() else { Issue.record("no report"); return }
        #expect(p.screenTap(.answer, callRef: refA, status: .ringingIn, send: accepted) == .throughCallKit(u))
        #expect(p.screenTapRefused(.answer, uuid: u, send: accepted) == .done(nil))
        #expect(p.reportRefused(u, .other).isEmpty)
        #expect(p.notices(for: refA).isEmpty)
        // A failed direct answer does not count.
        guard case (var q, let v)? = ringingInCallKit() else { Issue.record("no report"); return }
        #expect(q.screenTap(.answer, callRef: refA, status: .ringingIn, send: accepted) == .throughCallKit(v))
        #expect(q.screenTapRefused(.answer, uuid: v, send: notConnected) == .done(.notConnected))
        #expect(q.reportRefused(v, .other) == [.postNotice(.incoming, callRef: refA, handle: numberA)])
    }

    // Review of D22, finding 2: iOS suspends a background app, so the grace cannot run there.
    @Test func aLossInTheBackgroundEndsTheRingAndTheNoticeAtOnce() {
        guard case (var p, let u)? = ringingInCallKit() else { Issue.record("no report"); return }
        p.policy = .off
        _ = p.update(calls: [refA: ringing, refB: call(refB, .ringingIn, rev: 1)], dialPhase: noDial)
        #expect(p.notices(for: refB) == [.incoming])
        #expect(p.sessionLost(nowMs: 1_000, canWait: false)
                == [.reportEnded(u, .failed), .removeNotice(.incoming, callRef: refB)])
        #expect(!p.hasCalls)
        #expect(!p.needsClock, "no tick needed")
        #expect(p.sessionLost(nowMs: 1_001, canWait: false).isEmpty)
        // Lost in front, then the app goes to the background before the grace's end: everything ends then.
        guard case (var q, let v)? = ringingInCallKit() else { Issue.record("no report"); return }
        #expect(q.sessionLost(nowMs: 1_000).isEmpty)
        #expect(q.sessionLost(nowMs: 2_000).isEmpty)
        #expect(q.sessionLost(nowMs: 2_500, canWait: false) == [.reportEnded(v, .failed)])
        #expect(!q.needsClock)
    }

    // Review of D22 (mutant M6): a dial through CallKit cancelled before it connected failed; after, the far end ended it.
    @Test func aDialCancelledBeforeItConnectedEndsAsFailed() {
        for connected in [false, true] {
            var p = CallKitPlanner(policy: withMedia)
            let u = UUID()
            let op = Data(repeating: 0xD8, count: 16)
            p.outgoingStarted(u, operation: op, callKit: true)
            _ = p.mediaChanged(running: true)
            _ = p.update(calls: [refA: call(refA, .dialing, rev: 1, direction: .outgoing, actions: [.end], op: op)],
                         dialPhase: noDial)
            if connected {
                _ = p.update(calls: [refA: call(refA, .active, rev: 2, direction: .outgoing, actions: [.end], op: op)],
                             dialPhase: noDial, nowMs: 1_000)
            }
            p.noteEnded(refA, cause: .canceled)
            #expect(p.update(calls: [:], dialPhase: noDial) == [.reportEnded(u, connected ? .remoteEnded : .failed)],
                    "connected=\(connected)")
        }
    }

    // NF-1 (a): which refusal an NSError is; the App gives CallKit's own domains and codes.
    @Test func refusalsAreReadFromTheirOwnDomainOnly() {
        let codes = CallKitErrorCodes(incomingCallDomain: "test.incoming", blockList: 4, doNotDisturb: 3,
                                      generalDomain: "test.general", missingVoIPBackgroundMode: 3)
        #expect(codes.refusal(domain: "test.incoming", code: 4) == .blockList)
        #expect(codes.refusal(domain: "test.incoming", code: 3) == .doNotDisturb)
        #expect(codes.refusal(domain: "test.general", code: 3) == .missingVoIPBackgroundMode)
        #expect(codes.refusal(domain: "test.general", code: 4) == .other, "the block list's code in another domain")
        #expect(codes.refusal(domain: "test.incoming", code: 1) == .other)
        #expect(codes.refusal(domain: "test.transaction", code: 3) == .other)
    }

    @Test func aCallKitResetRingsARingingCallAgainAndKeepsDialsWithoutCallKit() {
        guard case (var p, let u)? = ringingInCallKit() else { Issue.record("no report"); return }
        let w = UUID()
        p.outgoingStarted(w, operation: Data(repeating: 5, count: 16), callKit: false)
        p.callKitReset()
        #expect(!p.hasCalls)
        #expect(p.unboundDial == w)
        guard case .reportIncoming(let v, _, _)? = p.update(calls: [refA: ringing], dialPhase: noDial).first else {
            Issue.record("not reported again"); return
        }
        #expect(v != u)
    }

    // MARK: Notices

    @Test func noticeIdentifiersCarryTheKindAndARefPrefixOnly() {
        #expect(CallNoticeKind.incoming.identifier(refA) == "call-incoming-3c3c3c3c3c3c")
        #expect(CallNoticeKind.answeredOnAndroid.identifier(refB) == "call-answered-4d4d4d4d4d4d")
        #expect(CallNoticeKind.connectedOnAndroid.identifier(refA) == "call-connected-3c3c3c3c3c3c")
        for k in CallNoticeKind.allCases { #expect(!k.identifier(refA).contains("555")) }
    }

    @Test func onlyTheRingIsPostedWhileTheAppIsInFront() {
        #expect(CallNoticeKind.incoming.postsWhileAppInFront)
        #expect(!CallNoticeKind.answeredOnAndroid.postsWhileAppInFront)
        #expect(!CallNoticeKind.connectedOnAndroid.postsWhileAppInFront)
    }

    // Review of D22, finding 8: call notices outlive the process; the ones the plan does not hold are stale.
    @Test func staleCallNoticesAreTheOnesThePlanDoesNotHold() {
        var p = CallKitPlanner()
        _ = p.update(calls: [refA: ringing], dialPhase: noDial)
        let live = CallNoticeKind.incoming.identifier(refA)
        #expect(p.postedNoticeIdentifiers == [live])
        let inCenter = [live, CallNoticeKind.answeredOnAndroid.identifier(refB), CallNoticeKind.incoming.identifier(refB),
                        "sms-0123", "sms-more-0123", "missed-3c3c3c3c3c3c", "calls-unrelated"]
        let held = p.postedNoticeIdentifiers
        let stale = CallNoticeKind.staleIdentifiers(inCenter, isLive: { held.contains($0) })
        #expect(stale == [CallNoticeKind.answeredOnAndroid.identifier(refB), CallNoticeKind.incoming.identifier(refB)])
        // A new process holds none: every call notice is stale, nothing else.
        let none = CallKitPlanner().postedNoticeIdentifiers
        let all = CallNoticeKind.staleIdentifiers(inCenter, isLive: { none.contains($0) })
        #expect(all.count == 3)
        _ = p.update(calls: [:], dialPhase: noDial)
        #expect(p.postedNoticeIdentifiers.isEmpty)
    }

    // MARK: With the real command client

    @Test func withTheRealClientAnAnswerHereSendsOnlyTheAnswer() throws {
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
        var snapshot = SCv1_Envelope()
        snapshot.callSnapshot = SCv1_CallSnapshot()
        client.receive(snapshot)
        #expect(client.callsKnown)
        let phase: (Data) -> OperationPhase? = { client.operations[$0]?.phase }
        var p = CallKitPlanner(policy: ringOnly)
        var ring = SCv1_Envelope()
        ring.callState = call(refA, .ringingIn, rev: 1, actions: [.answer, .reject])
        client.receive(ring)
        guard case .reportIncoming(let u, _, _)? = p.update(calls: client.calls, dialPhase: phase, callsKnown: client.callsKnown).first
        else { Issue.record("no report"); return }
        guard case .send(let reqs) = p.userAction(.answer, uuid: u), reqs == [.answer(refA)] else { Issue.record("no answer"); return }
        _ = try client.answer(callRef: refA).get()
        #expect(sent.last?.callCommand.action == .answer)
        #expect(p.answerPerformed(u, nowMs: 1_000)
                == [.reportEnded(u, .answeredElsewhere), .postNotice(.answeredOnAndroid, callRef: refA, handle: "")])
        var active = SCv1_Envelope()
        active.callState = call(refA, .active, rev: 2, actions: [.end, .hold])
        client.receive(active)
        let steps = p.update(calls: client.calls, dialPhase: phase)
        #expect(steps.isEmpty)
        var ended = SCv1_Envelope()
        ended.callState = call(refA, .ended, rev: 3)
        ended.callState.endCause = .remote
        p.noteEnded(refA, cause: ended.callState.endCause)
        client.receive(ended)
        #expect(client.calls.isEmpty)
        #expect(p.update(calls: client.calls, dialPhase: phase) == [.removeNotice(.answeredOnAndroid, callRef: refA)])
        #expect(sent.count == 1, "only the answer: ending the CallKit call sent no end command")
    }
}
