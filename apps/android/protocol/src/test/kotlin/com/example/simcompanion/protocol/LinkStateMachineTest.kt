package com.example.simcompanion.protocol

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

/** LK1 link state machine (packages/protocol/LINK.md). */
class LinkStateMachineTest {
    private fun machine(initial: LinkState = LinkState.DISCONNECTED) = LinkStateMachine(initial)

    @Test
    fun happyPathToReady() {
        val m = machine()
        assertEquals(0L, m.epoch)

        val d = m.accept(LinkEvent.StartDiscovery)
        assertTrue(d.accepted)
        assertEquals(LinkState.DISCOVERING, m.state)
        assertEquals(listOf(LinkAction.START_SCAN), d.actions)
        assertEquals(LinkIndication.SEARCHING, d.indication)
        assertEquals(0L, m.epoch)

        val pf = m.accept(LinkEvent.PeerFound, eventEpoch = 0L)
        assertEquals(LinkState.CONNECTING, m.state)
        assertEquals(listOf(LinkAction.STOP_SCAN, LinkAction.OPEN_CONNECTION), pf.actions)
        assertEquals(LinkIndication.CONNECTING, pf.indication)
        assertEquals(1L, m.epoch, "a fresh connection attempt bumps the epoch")

        val c = m.accept(LinkEvent.Connected, eventEpoch = 1L)
        assertEquals(LinkState.AUTHENTICATING, m.state)
        assertEquals(listOf(LinkAction.BEGIN_HANDSHAKE), c.actions)

        val a = m.accept(LinkEvent.Authenticated, eventEpoch = 1L)
        assertEquals(LinkState.NEGOTIATING, m.state)
        assertEquals(listOf(LinkAction.BEGIN_NEGOTIATION), a.actions)

        val n = m.accept(LinkEvent.Negotiated, eventEpoch = 1L)
        assertEquals(LinkState.READY, m.state)
        assertEquals(listOf(LinkAction.ENTER_READY), n.actions)
        assertEquals(LinkIndication.CONNECTED, n.indication)
        assertEquals(1L, m.epoch)
    }

    @Test
    fun staleEpochEventIsIgnored() {
        val m = machine()
        m.accept(LinkEvent.StartDiscovery)
        m.accept(LinkEvent.PeerFound, eventEpoch = 0L) // -> CONNECTING, epoch 1
        m.accept(LinkEvent.Connected, eventEpoch = 1L) // -> AUTHENTICATING
        m.accept(LinkEvent.LinkLost, eventEpoch = 1L) // -> RECONNECTING
        m.accept(LinkEvent.ReconnectSucceeded, eventEpoch = 1L) // -> AUTHENTICATING, epoch 2

        // A late 'Authenticated' from the previous (epoch 1) session must not advance the new one.
        val stale = m.accept(LinkEvent.Authenticated, eventEpoch = 1L)
        assertFalse(stale.accepted)
        assertEquals(LinkRejection.STALE_EPOCH, stale.rejection)
        assertEquals(LinkState.AUTHENTICATING, m.state)
        assertEquals(2L, m.epoch)

        // The current-epoch event is accepted.
        val ok = m.accept(LinkEvent.Authenticated, eventEpoch = 2L)
        assertTrue(ok.accepted)
        assertEquals(LinkState.NEGOTIATING, m.state)
    }

    @Test
    fun reconnectFromReadyReauthenticatesWithNewEpoch() {
        val m = ready()
        val epochAtReady = m.epoch

        val lost = m.accept(LinkEvent.LinkLost, eventEpoch = epochAtReady)
        assertEquals(LinkState.RECONNECTING, m.state)
        assertEquals(listOf(LinkAction.SCHEDULE_RECONNECT), lost.actions)
        assertEquals(LinkIndication.RECONNECTING, lost.indication)
        assertEquals(epochAtReady, m.epoch, "scheduling a reconnect does not bump the epoch yet")

        val back = m.accept(LinkEvent.ReconnectSucceeded, eventEpoch = epochAtReady)
        assertEquals(LinkState.AUTHENTICATING, m.state)
        assertEquals(listOf(LinkAction.BEGIN_HANDSHAKE), back.actions)
        assertEquals(epochAtReady + 1, m.epoch, "a successful reconnect starts a fresh session")
    }

    @Test
    fun reconnectExhaustedGoesDisconnected() {
        val m = ready()
        m.accept(LinkEvent.LinkLost, eventEpoch = m.epoch)
        val out = m.accept(LinkEvent.ReconnectExhausted, eventEpoch = m.epoch)
        assertEquals(LinkState.DISCONNECTED, m.state)
        assertEquals(listOf(LinkAction.CLEANUP), out.actions)
        assertEquals(LinkIndication.DISCONNECTED, out.indication)
    }

    @Test
    fun definitiveFailuresEndTheAttempt() {
        val auth = machine()
        auth.accept(LinkEvent.StartDiscovery)
        auth.accept(LinkEvent.PeerFound, eventEpoch = 0L)
        auth.accept(LinkEvent.Connected, eventEpoch = 1L)
        val af = auth.accept(LinkEvent.Failed(LinkPhase.AUTHENTICATE), eventEpoch = 1L)
        assertEquals(LinkState.DISCONNECTED, auth.state)
        assertEquals(listOf(LinkAction.CLEANUP), af.actions)

        val neg = ready(stopBefore = LinkState.NEGOTIATING)
        val nf = neg.accept(LinkEvent.Failed(LinkPhase.NEGOTIATE), eventEpoch = neg.epoch)
        assertEquals(LinkState.DISCONNECTED, neg.state)
        assertEquals(listOf(LinkAction.CLEANUP), nf.actions)
    }

    @Test
    fun connectFailureIsTransient() {
        val m = machine()
        m.accept(LinkEvent.StartDiscovery)
        m.accept(LinkEvent.PeerFound, eventEpoch = 0L)
        val f = m.accept(LinkEvent.Failed(LinkPhase.CONNECT), eventEpoch = 1L)
        assertEquals(LinkState.RECONNECTING, m.state)
        assertEquals(listOf(LinkAction.SCHEDULE_RECONNECT), f.actions)
    }

    @Test
    fun mismatchedFailPhaseIsIllegal() {
        val m = machine()
        m.accept(LinkEvent.StartDiscovery)
        m.accept(LinkEvent.PeerFound, eventEpoch = 0L) // CONNECTING
        val bad = m.accept(LinkEvent.Failed(LinkPhase.NEGOTIATE), eventEpoch = 1L)
        assertFalse(bad.accepted)
        assertEquals(LinkRejection.ILLEGAL_TRANSITION, bad.rejection)
        assertEquals(LinkState.CONNECTING, m.state)
    }

    @Test
    fun degradedGraceAndRecovery() {
        val m = ready()
        val drop = m.accept(LinkEvent.QualityDropped, eventEpoch = m.epoch)
        assertEquals(LinkState.DEGRADED, m.state)
        assertEquals(LinkIndication.DEGRADED, drop.indication)
        assertTrue(drop.actions.isEmpty())

        val rec = m.accept(LinkEvent.QualityRecovered, eventEpoch = m.epoch)
        assertEquals(LinkState.READY, m.state)
        assertEquals(LinkIndication.CONNECTED, rec.indication)

        // From DEGRADED, the grace timer forces a reconnect.
        m.accept(LinkEvent.QualityDropped, eventEpoch = m.epoch)
        val t = m.accept(LinkEvent.Timeout, eventEpoch = m.epoch)
        assertEquals(LinkState.RECONNECTING, m.state)
        assertEquals(listOf(LinkAction.SCHEDULE_RECONNECT), t.actions)
    }

    @Test
    fun discoveryTimeoutReturnsToDisconnected() {
        val m = machine()
        m.accept(LinkEvent.StartDiscovery)
        val t = m.accept(LinkEvent.Timeout, eventEpoch = 0L)
        assertEquals(LinkState.DISCONNECTED, m.state)
        assertEquals(listOf(LinkAction.STOP_SCAN, LinkAction.CLEANUP), t.actions)
    }

    @Test
    fun revokeIsReachableEverywhereAndTerminalUntilStop() {
        for (s in LinkState.entries) {
            val m = machine(s)
            val out = m.accept(LinkEvent.Revoked)
            if (s == LinkState.REVOKED) {
                assertFalse(out.accepted)
                assertEquals(LinkRejection.ILLEGAL_TRANSITION, out.rejection)
            } else {
                assertTrue(out.accepted, "revoke from $s")
                assertEquals(LinkState.REVOKED, m.state)
                assertTrue(out.actions.contains(LinkAction.ERASE_TRUST), "revoke erases trust from $s")
                assertEquals(LinkIndication.REVOKED, out.indication)
            }
        }
        // REVOKED is terminal except Stop, which resets for re-pairing.
        val r = machine(LinkState.REVOKED)
        assertEquals(LinkRejection.TERMINAL, r.accept(LinkEvent.Negotiated, eventEpoch = r.epoch).rejection)
        val stop = r.accept(LinkEvent.Stop)
        assertTrue(stop.accepted)
        assertEquals(LinkState.DISCONNECTED, r.state)
    }

    @Test
    fun stopFromDisconnectedIsIllegalButStopElsewhereCleansUp() {
        assertEquals(LinkRejection.ILLEGAL_TRANSITION, machine().accept(LinkEvent.Stop).rejection)
        val m = ready()
        val out = m.accept(LinkEvent.Stop)
        assertEquals(LinkState.DISCONNECTED, m.state)
        assertEquals(listOf(LinkAction.CLEANUP), out.actions)
    }

    /** No (state, event) pair throws; a rejected outcome never changes state or epoch. */
    @Test
    fun totalAndRejectionsAreInert() {
        val events = listOf(
            LinkEvent.StartDiscovery, LinkEvent.Stop, LinkEvent.Revoked, LinkEvent.PeerFound,
            LinkEvent.Connected, LinkEvent.Authenticated, LinkEvent.Negotiated, LinkEvent.QualityDropped,
            LinkEvent.QualityRecovered, LinkEvent.LinkLost, LinkEvent.ReconnectSucceeded,
            LinkEvent.ReconnectExhausted, LinkEvent.Timeout,
            LinkEvent.Failed(LinkPhase.DISCOVERY), LinkEvent.Failed(LinkPhase.CONNECT),
            LinkEvent.Failed(LinkPhase.AUTHENTICATE), LinkEvent.Failed(LinkPhase.NEGOTIATE),
        )
        for (s in LinkState.entries) {
            for (e in events) {
                val m = machine(s)
                val epochBefore = m.epoch
                val out = m.accept(e, eventEpoch = m.epoch)
                assertTrue(m.state in LinkState.entries)
                assertEquals(out.accepted, out.rejection == null)
                if (!out.accepted) {
                    assertEquals(s, m.state, "rejected $e from $s must not change state")
                    assertEquals(epochBefore, m.epoch, "rejected $e from $s must not change epoch")
                    assertTrue(out.actions.isEmpty())
                    assertNull(out.indication)
                }
            }
        }
    }

    // --- helpers ---

    /** Drive a fresh machine up to READY (or stop one hop earlier at [stopBefore]). */
    private fun ready(stopBefore: LinkState? = null): LinkStateMachine {
        val m = machine()
        m.accept(LinkEvent.StartDiscovery)
        m.accept(LinkEvent.PeerFound, eventEpoch = m.epoch)
        m.accept(LinkEvent.Connected, eventEpoch = m.epoch)
        if (stopBefore == LinkState.AUTHENTICATING) return m
        m.accept(LinkEvent.Authenticated, eventEpoch = m.epoch)
        if (stopBefore == LinkState.NEGOTIATING) return m
        m.accept(LinkEvent.Negotiated, eventEpoch = m.epoch)
        return m
    }
}
