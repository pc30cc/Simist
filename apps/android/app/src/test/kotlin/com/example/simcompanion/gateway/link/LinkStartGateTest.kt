package com.example.simcompanion.gateway.link

import com.example.simcompanion.gateway.link.LinkTestController.Mode
import com.example.simcompanion.gateway.link.LinkTestController.Refusal
import com.example.simcompanion.protocol.PairingState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The link test's start gate (LinkTestController.startRefusal, isPaired), decided without Bluetooth. EV-B04-BG-2 F8: the
 * LT1 echo test, which never authenticates, was started by a tap on a paired gateway; it now needs a debug build and
 * the explicit opt-in (`sc_link_unauthenticated`) there. The session rule of TEST_RESULTS #111 is unchanged.
 */
class LinkStartGateTest {
    private val bools = listOf(false, true)

    /** The device-run reports' pattern for an unauthenticated session (lk1-background-report.py and the others). */
    private val reportUnauthenticated = Regex("NOT authenticated|UNAUTHENTICATED|unauthenticated LK1", RegexOption.IGNORE_CASE)

    private fun echo(paired: Boolean, debug: Boolean, optIn: Boolean) =
        LinkTestController.startRefusal(Mode.ECHO, paired = paired, keyring = false, debug = debug, allowUnauthenticated = optIn)

    private fun session(keyring: Boolean, debug: Boolean, optIn: Boolean, paired: Boolean = keyring) =
        LinkTestController.startRefusal(Mode.SESSION, paired = paired, keyring = keyring, debug = debug, allowUnauthenticated = optIn)

    @Test
    fun onlyAPairedStateHoldsAPairing() {
        for (s in PairingState.entries) assertEquals(s.name, s == PairingState.PAIRED, LinkTestController.isPaired(s))
        assertFalse("a gateway that never set up pairing", LinkTestController.isPaired(null))
    }

    @Test
    fun aPairedGatewayRefusesTheEchoTestWithoutTheDebugOptIn() {
        assertEquals(Refusal.ECHO_WHILE_PAIRED, echo(paired = true, debug = true, optIn = false)) // the F8 tap
        assertEquals(Refusal.ECHO_WHILE_PAIRED, echo(paired = true, debug = false, optIn = false))
        // A release build ignores the extra (MainActivity never sets it there; the gate does not trust it either).
        assertEquals(Refusal.ECHO_WHILE_PAIRED, echo(paired = true, debug = false, optIn = true))
    }

    @Test
    fun aPairedDebugGatewayRunsTheEchoTestWithTheOptIn() {
        assertNull(echo(paired = true, debug = true, optIn = true))
    }

    @Test
    fun anUnpairedGatewayRunsTheEchoTestAsBefore() {
        for (state in listOf(null) + PairingState.entries.filter { it != PairingState.PAIRED }) {
            for (debug in bools) for (optIn in bools) {
                assertNull("$state debug=$debug optIn=$optIn", echo(LinkTestController.isPaired(state), debug, optIn))
            }
        }
    }

    @Test
    fun aSessionWithKeysAlwaysStartsAndAuthenticates() {
        for (debug in bools) for (optIn in bools) {
            assertNull("paired debug=$debug optIn=$optIn", session(keyring = true, debug = debug, optIn = optIn))
            // Debug fixture keys on an unpaired gateway.
            assertNull("fixture debug=$debug optIn=$optIn", session(keyring = true, debug = debug, optIn = optIn, paired = false))
        }
    }

    @Test
    fun aSessionWithoutKeysNeedsADebugBuildAndTheOptIn() {
        assertEquals(Refusal.SESSION_WITHOUT_KEYS, session(keyring = false, debug = true, optIn = false))
        assertEquals(Refusal.SESSION_WITHOUT_KEYS, session(keyring = false, debug = false, optIn = false))
        assertEquals(Refusal.SESSION_WITHOUT_KEYS, session(keyring = false, debug = false, optIn = true))
        assertNull(session(keyring = false, debug = true, optIn = true))
    }

    @Test
    fun theRefusalLinesAreTheOnesTheReportsRead() {
        // Unchanged since TEST_RESULTS #111: lk1-auth-gate-report.py and lk1-keystore-report.py match its start.
        assertEquals(
            "LK1 not started: no pairing: tap \"Pair an iPhone\" (no session without authentication)",
            Refusal.SESSION_WITHOUT_KEYS.line,
        )
        assertTrue(Refusal.SESSION_WITHOUT_KEYS.line.matches(Regex("^LK1 not started: (no pairing|pairing \\w+).*")))
        val echo = Refusal.ECHO_WHILE_PAIRED.line
        assertTrue(echo, echo.startsWith("LT1 echo not started: this phone is paired"))
        assertEquals("LT1 echo not started: ${Refusal.ECHO_WHILE_PAIRED.reason}", echo)
        // Not a "start: GATT server" line: the background report takes those as the gateway's starts (F11).
        assertFalse(echo, echo.startsWith("start:"))
    }

    @Test
    fun aRefusalIsNotCountedAsAnUnauthenticatedSession() {
        for (r in Refusal.entries) {
            assertFalse(r.line, reportUnauthenticated.containsMatchIn(r.line))
            assertFalse(r.reason, reportUnauthenticated.containsMatchIn(r.reason))
        }
    }
}
