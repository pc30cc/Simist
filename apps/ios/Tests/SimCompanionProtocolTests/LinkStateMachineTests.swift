import Foundation
import Testing
@testable import SimCompanionProtocol

// LK1 link state machine (packages/protocol/LINK.md).

@Suite struct LinkStateMachineTests {
    /// Drive a fresh machine up to READY (or stop one hop earlier at `stopBefore`).
    private func ready(stopBefore: LinkState? = nil) -> LinkStateMachine {
        let m = LinkStateMachine()
        m.accept(.startDiscovery)
        m.accept(.peerFound, eventEpoch: m.epoch)
        m.accept(.connected, eventEpoch: m.epoch)
        if stopBefore == .authenticating { return m }
        m.accept(.authenticated, eventEpoch: m.epoch)
        if stopBefore == .negotiating { return m }
        m.accept(.negotiated, eventEpoch: m.epoch)
        return m
    }

    @Test func happyPathToReady() {
        let m = LinkStateMachine()
        #expect(m.epoch == 0)

        let d = m.accept(.startDiscovery)
        #expect(d.accepted)
        #expect(m.state == .discovering)
        #expect(d.actions == [.startScan])
        #expect(d.indication == .searching)
        #expect(m.epoch == 0)

        let pf = m.accept(.peerFound, eventEpoch: 0)
        #expect(m.state == .connecting)
        #expect(pf.actions == [.stopScan, .openConnection])
        #expect(pf.indication == .connecting)
        #expect(m.epoch == 1)

        let c = m.accept(.connected, eventEpoch: 1)
        #expect(m.state == .authenticating)
        #expect(c.actions == [.beginHandshake])

        let a = m.accept(.authenticated, eventEpoch: 1)
        #expect(m.state == .negotiating)
        #expect(a.actions == [.beginNegotiation])

        let n = m.accept(.negotiated, eventEpoch: 1)
        #expect(m.state == .ready)
        #expect(n.actions == [.enterReady])
        #expect(n.indication == .connected)
        #expect(m.epoch == 1)
    }

    @Test func staleEpochEventIsIgnored() {
        let m = LinkStateMachine()
        m.accept(.startDiscovery)
        m.accept(.peerFound, eventEpoch: 0)
        m.accept(.connected, eventEpoch: 1)
        m.accept(.linkLost, eventEpoch: 1)
        m.accept(.reconnectSucceeded, eventEpoch: 1) // -> AUTHENTICATING, epoch 2

        let stale = m.accept(.authenticated, eventEpoch: 1)
        #expect(!stale.accepted)
        #expect(stale.rejection == .staleEpoch)
        #expect(m.state == .authenticating)
        #expect(m.epoch == 2)

        let ok = m.accept(.authenticated, eventEpoch: 2)
        #expect(ok.accepted)
        #expect(m.state == .negotiating)
    }

    @Test func reconnectFromReadyReauthenticatesWithNewEpoch() {
        let m = ready()
        let e = m.epoch
        let lost = m.accept(.linkLost, eventEpoch: e)
        #expect(m.state == .reconnecting)
        #expect(lost.actions == [.scheduleReconnect])
        #expect(lost.indication == .reconnecting)
        #expect(m.epoch == e)

        let back = m.accept(.reconnectSucceeded, eventEpoch: e)
        #expect(m.state == .authenticating)
        #expect(back.actions == [.beginHandshake])
        #expect(m.epoch == e + 1)
    }

    @Test func reconnectExhaustedGoesDisconnected() {
        let m = ready()
        m.accept(.linkLost, eventEpoch: m.epoch)
        let out = m.accept(.reconnectExhausted, eventEpoch: m.epoch)
        #expect(m.state == .disconnected)
        #expect(out.actions == [.cleanup])
        #expect(out.indication == .disconnected)
    }

    @Test func definitiveFailuresEndTheAttempt() {
        let auth = ready(stopBefore: .authenticating)
        let af = auth.accept(.failed(.authenticate), eventEpoch: auth.epoch)
        #expect(auth.state == .disconnected)
        #expect(af.actions == [.cleanup])

        let neg = ready(stopBefore: .negotiating)
        let nf = neg.accept(.failed(.negotiate), eventEpoch: neg.epoch)
        #expect(neg.state == .disconnected)
        #expect(nf.actions == [.cleanup])
    }

    @Test func connectFailureIsTransient() {
        let m = LinkStateMachine()
        m.accept(.startDiscovery)
        m.accept(.peerFound, eventEpoch: 0)
        let f = m.accept(.failed(.connect), eventEpoch: 1)
        #expect(m.state == .reconnecting)
        #expect(f.actions == [.scheduleReconnect])
    }

    @Test func mismatchedFailPhaseIsIllegal() {
        let m = LinkStateMachine()
        m.accept(.startDiscovery)
        m.accept(.peerFound, eventEpoch: 0)
        let bad = m.accept(.failed(.negotiate), eventEpoch: 1)
        #expect(!bad.accepted)
        #expect(bad.rejection == .illegalTransition)
        #expect(m.state == .connecting)
    }

    @Test func degradedGraceAndRecovery() {
        let m = ready()
        let drop = m.accept(.qualityDropped, eventEpoch: m.epoch)
        #expect(m.state == .degraded)
        #expect(drop.indication == .degraded)
        #expect(drop.actions.isEmpty)

        let rec = m.accept(.qualityRecovered, eventEpoch: m.epoch)
        #expect(m.state == .ready)
        #expect(rec.indication == .connected)

        m.accept(.qualityDropped, eventEpoch: m.epoch)
        let t = m.accept(.timeout, eventEpoch: m.epoch)
        #expect(m.state == .reconnecting)
        #expect(t.actions == [.scheduleReconnect])
    }

    @Test func discoveryTimeoutReturnsToDisconnected() {
        let m = LinkStateMachine()
        m.accept(.startDiscovery)
        let t = m.accept(.timeout, eventEpoch: 0)
        #expect(m.state == .disconnected)
        #expect(t.actions == [.stopScan, .cleanup])
    }

    @Test func revokeIsReachableEverywhereAndTerminalUntilStop() {
        for s in LinkState.allCases {
            let m = LinkStateMachine(initial: s)
            let out = m.accept(.revoked)
            if s == .revoked {
                #expect(!out.accepted)
                #expect(out.rejection == .illegalTransition)
            } else {
                #expect(out.accepted, "revoke from \(s)")
                #expect(m.state == .revoked)
                #expect(out.actions.contains(.eraseTrust), "revoke erases trust from \(s)")
                #expect(out.indication == .revoked)
            }
        }
        let r = LinkStateMachine(initial: .revoked)
        #expect(r.accept(.negotiated, eventEpoch: r.epoch).rejection == .terminal)
        let stop = r.accept(.stop)
        #expect(stop.accepted)
        #expect(r.state == .disconnected)
    }

    @Test func stopFromDisconnectedIsIllegalButStopElsewhereCleansUp() {
        #expect(LinkStateMachine().accept(.stop).rejection == .illegalTransition)
        let m = ready()
        let out = m.accept(.stop)
        #expect(m.state == .disconnected)
        #expect(out.actions == [.cleanup])
    }

    /// No (state, event) pair throws; a rejected outcome never changes state or epoch.
    @Test func totalAndRejectionsAreInert() {
        let events: [LinkEvent] = [
            .startDiscovery, .stop, .revoked, .peerFound, .connected, .authenticated, .negotiated,
            .qualityDropped, .qualityRecovered, .linkLost, .reconnectSucceeded, .reconnectExhausted,
            .timeout, .failed(.discovery), .failed(.connect), .failed(.authenticate), .failed(.negotiate),
        ]
        for s in LinkState.allCases {
            for e in events {
                let m = LinkStateMachine(initial: s)
                let epochBefore = m.epoch
                let out = m.accept(e, eventEpoch: m.epoch)
                #expect(out.accepted == (out.rejection == nil))
                if !out.accepted {
                    #expect(m.state == s, "rejected \(e) from \(s) must not change state")
                    #expect(m.epoch == epochBefore, "rejected \(e) from \(s) must not change epoch")
                    #expect(out.actions.isEmpty)
                    #expect(out.indication == nil)
                }
            }
        }
    }
}
