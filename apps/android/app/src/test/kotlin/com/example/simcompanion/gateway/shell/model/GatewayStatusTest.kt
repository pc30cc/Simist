package com.example.simcompanion.gateway.shell.model

import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.gateway.link.LinkTestController.Auth
import com.example.simcompanion.gateway.link.LinkTestController.Mode
import com.example.simcompanion.gateway.link.LinkTestController.Phase
import com.example.simcompanion.protocol.LinkState
import com.example.simcompanion.protocol.PairingState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The Home hero's status (D17 preview, D21). "Linked" only for a running LK1 session that is READY on the stored
 * pairing's keys while the pairing is PAIRED, across every combination of phase, link state, mode, authentication,
 * pairing state, Bluetooth on/off and the Bluetooth permissions. JVM only; synthetic states, no device.
 */
class GatewayStatusTest {
    private val running = setOf(Phase.STARTING, Phase.ADVERTISING, Phase.CONNECTED, Phase.SUBSCRIBED)
    private val linkStates: List<String?> = listOf(null) + LinkState.entries.map { it.name }
    private val pairings: List<PairingState?> = listOf(null) + PairingState.entries

    private fun inputs(
        permissions: Boolean = true,
        bluetoothOn: Boolean = true,
        pairing: PairingState? = PairingState.PAIRED,
        mode: Mode = Mode.SESSION,
        auth: Auth = Auth.NOISE_PAIRED_KEYS,
        phase: Phase = Phase.SUBSCRIBED,
        linkState: String? = LinkState.READY.name,
    ) = GatewayStatus.Inputs(permissions, bluetoothOn, pairing,
        LinkTestController.State(mode = mode, auth = auth, phase = phase, linkState = linkState))

    /** Every input combination, with the status the shell computes for it. */
    private fun everyCombination(): Sequence<Pair<GatewayStatus.Inputs, GatewayStatus>> = sequence {
        for (permissions in listOf(true, false)) for (bt in listOf(true, false)) for (pairing in pairings)
            for (mode in Mode.entries) for (auth in Auth.entries) for (phase in Phase.entries) for (ls in linkStates) {
                val i = inputs(permissions, bt, pairing, mode, auth, phase, ls)
                yield(i to GatewayStatus.of(i))
            }
    }

    @Test fun linkedOnlyForAReadySessionOnThePairedKeysWhilePaired() {
        var count = 0
        var linked = 0
        for ((i, status) in everyCombination()) {
            count++
            val expected = i.bluetoothPermissions && i.bluetoothOn && i.pairing == PairingState.PAIRED &&
                i.link.mode == Mode.SESSION && i.link.auth == Auth.NOISE_PAIRED_KEYS &&
                i.link.phase in running && i.link.linkState == LinkState.READY.name
            assertEquals("$i", expected, status == GatewayStatus.LINKED)
            if (expected) linked++
        }
        assertEquals(2 * 2 * 7 * 2 * 3 * 7 * 10, count)
        assertEquals("one per running phase", running.size, linked)
    }

    @Test fun whatMustBeFixedFirstComesFirst() {
        for ((i, status) in everyCombination()) {
            val expected = when {
                !i.bluetoothPermissions -> GatewayStatus.PERMISSIONS_NEEDED
                !i.bluetoothOn -> GatewayStatus.BLUETOOTH_OFF
                i.pairing == PairingState.PENDING_LOCAL_CONSENT -> GatewayStatus.PAIRING
                i.pairing == PairingState.REPAIR_REQUIRED -> GatewayStatus.PAIR_AGAIN
                i.pairing != PairingState.PAIRED -> GatewayStatus.NOT_PAIRED
                i.link.phase !in running -> GatewayStatus.LINK_OFF
                i.link.mode != Mode.SESSION || i.link.auth != Auth.NOISE_PAIRED_KEYS -> GatewayStatus.DEVELOPMENT_TEST
                i.link.linkState == LinkState.READY.name -> GatewayStatus.LINKED
                else -> GatewayStatus.WAITING
            }
            assertEquals("$i", expected, status)
        }
    }

    @Test fun debugFixtureKeysAreNeverLinked() {
        for (phase in running) {
            assertEquals(GatewayStatus.DEVELOPMENT_TEST, GatewayStatus.of(inputs(auth = Auth.NOISE_FIXTURE_KEYS, phase = phase)))
        }
    }

    @Test fun anUnauthenticatedSessionIsNeverLinked() {
        assertEquals(GatewayStatus.DEVELOPMENT_TEST, GatewayStatus.of(inputs(auth = Auth.NONE)))
    }

    @Test fun theEchoTestIsADevelopmentTest() {
        assertEquals(GatewayStatus.DEVELOPMENT_TEST, GatewayStatus.of(inputs(mode = Mode.ECHO, auth = Auth.NONE, linkState = null)))
    }

    @Test fun aReadyLeftFromAStoppedOrFailedSessionIsNotLinked() {
        assertEquals(GatewayStatus.LINK_OFF, GatewayStatus.of(inputs(phase = Phase.STOPPED)))
        assertEquals(GatewayStatus.LINK_OFF, GatewayStatus.of(inputs(phase = Phase.FAILED)))
        assertEquals(GatewayStatus.LINK_OFF, GatewayStatus.of(inputs(phase = Phase.IDLE)))
    }

    @Test fun aRunningPairedSessionNotReadyIsWaiting() {
        for (ls in linkStates.filter { it != LinkState.READY.name }) {
            assertEquals("$ls", GatewayStatus.WAITING, GatewayStatus.of(inputs(linkState = ls)))
        }
        assertEquals(GatewayStatus.LINKED, GatewayStatus.of(inputs()))
    }

    @Test fun readyIsNotLinkedWithoutThePairing() {
        for (p in pairings.filter { it != PairingState.PAIRED }) {
            assertNotEquals("$p", GatewayStatus.LINKED, GatewayStatus.of(inputs(pairing = p)))
        }
        assertEquals(GatewayStatus.NOT_PAIRED, GatewayStatus.of(inputs(pairing = PairingState.REVOKED)))
        assertEquals(GatewayStatus.NOT_PAIRED, GatewayStatus.of(inputs(pairing = null)))
        assertEquals(GatewayStatus.PAIR_AGAIN, GatewayStatus.of(inputs(pairing = PairingState.REPAIR_REQUIRED)))
        assertEquals(GatewayStatus.PAIRING, GatewayStatus.of(inputs(pairing = PairingState.PENDING_LOCAL_CONSENT)))
    }

    @Test fun bluetoothAndPermissionsComeBeforeEverythingElse() {
        assertEquals(GatewayStatus.PERMISSIONS_NEEDED, GatewayStatus.of(inputs(permissions = false, bluetoothOn = false)))
        assertEquals(GatewayStatus.BLUETOOTH_OFF, GatewayStatus.of(inputs(bluetoothOn = false)))
    }

    @Test fun eachStatusHasAtMostOneActionAndTheGoodOnesNone() {
        assertNull(GatewayStatus.LINKED.action)
        assertNull(GatewayStatus.WAITING.action)
        for (s in GatewayStatus.entries.filter { it != GatewayStatus.LINKED && it != GatewayStatus.WAITING }) {
            assertTrue("$s offers a way out", s.action != null)
        }
        assertEquals(GatewayStatus.entries.size, GatewayStatus.entries.map { it.title }.toSet().size)
        assertEquals(GatewayStatus.entries.size, GatewayStatus.entries.map { it.detail }.toSet().size)
    }
}
