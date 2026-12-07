package com.example.simcompanion.gateway.shell.model

import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.gateway.link.LinkTestController.Auth
import com.example.simcompanion.gateway.link.LinkTestController.Mode
import com.example.simcompanion.gateway.link.LinkTestController.Phase
import com.example.simcompanion.protocol.LinkState
import com.example.simcompanion.protocol.PairingState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The Home hero's status (D17 preview, D21). "Linked" only for a running LK1 session that is READY on the stored
 * pairing's keys while the pairing is PAIRED, across every combination of phase, link state, mode, authentication,
 * pairing state, the pairing's verifying flag, Bluetooth on/off and the Bluetooth permissions. JVM only; synthetic
 * states, no device. That the action of a failed start really restarts the link is LinkFailedRestartTest (Robolectric).
 */
class GatewayStatusTest {
    private val running = setOf(Phase.STARTING, Phase.ADVERTISING, Phase.CONNECTED, Phase.SUBSCRIBED)
    private val linkStates: List<String?> = listOf(null) + LinkState.entries.map { it.name }
    private val pairings: List<PairingState?> = listOf(null) + PairingState.entries

    private fun inputs(
        permissions: Boolean = true,
        bluetoothOn: Boolean = true,
        pairing: PairingState? = PairingState.PAIRED,
        verifying: Boolean = false,
        mode: Mode = Mode.SESSION,
        auth: Auth = Auth.NOISE_PAIRED_KEYS,
        phase: Phase = Phase.SUBSCRIBED,
        linkState: String? = LinkState.READY.name,
        transportDown: Boolean = false,
    ) = GatewayStatus.Inputs(permissions, bluetoothOn, pairing, verifying,
        LinkTestController.State(mode = mode, auth = auth, phase = phase, linkState = linkState, transportDown = transportDown))

    /** Every input combination, with the status the shell computes for it. */
    private fun everyCombination(): Sequence<Pair<GatewayStatus.Inputs, GatewayStatus>> = sequence {
        for (permissions in listOf(true, false)) for (bt in listOf(true, false)) for (pairing in pairings)
            for (verifying in listOf(false, true))
            for (mode in Mode.entries) for (auth in Auth.entries) for (phase in Phase.entries) for (ls in linkStates)
            for (down in listOf(false, true)) {
                val i = inputs(permissions, bt, pairing, verifying, mode, auth, phase, ls, down)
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
                i.link.phase in running && i.link.linkState == LinkState.READY.name && !i.link.transportDown
            assertEquals("$i", expected, status == GatewayStatus.LINKED)
            if (expected) linked++
        }
        assertEquals(2 * 2 * 7 * 2 * 2 * 3 * 7 * 10 * 2, count)
        assertEquals("one per running phase (verifying or not: it only matters while a code is pending)", 2 * running.size, linked)
    }

    @Test fun whatMustBeFixedFirstComesFirst() {
        for ((i, status) in everyCombination()) {
            val expected = when {
                !i.bluetoothPermissions -> GatewayStatus.PERMISSIONS_NEEDED
                !i.bluetoothOn -> GatewayStatus.BLUETOOTH_OFF
                i.pairing == PairingState.PENDING_LOCAL_CONSENT && i.verifying -> GatewayStatus.PAIRING_VERIFYING
                i.pairing == PairingState.PENDING_LOCAL_CONSENT -> GatewayStatus.PAIRING
                i.pairing == PairingState.REPAIR_REQUIRED -> GatewayStatus.PAIR_AGAIN
                i.pairing != PairingState.PAIRED -> GatewayStatus.NOT_PAIRED
                i.link.phase == Phase.FAILED -> GatewayStatus.LINK_FAILED
                i.link.phase !in running -> GatewayStatus.LINK_OFF
                i.link.mode != Mode.SESSION || i.link.auth != Auth.NOISE_PAIRED_KEYS -> GatewayStatus.DEVELOPMENT_TEST
                i.link.transportDown -> GatewayStatus.LINK_FAILED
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
        assertEquals(GatewayStatus.LINK_FAILED, GatewayStatus.of(inputs(phase = Phase.FAILED)))
        assertEquals(GatewayStatus.LINK_OFF, GatewayStatus.of(inputs(phase = Phase.IDLE)))
    }

    @Test fun aFailedStartOffersARestartNotTurnOn() {
        // A failed start keeps the controller's link thread, so "Turn on link" (LinkTestService.start) would do nothing
        // there: FAILED has its own status and the restart action, whatever test failed (LinkFailedRestartTest).
        for (mode in Mode.entries) for (auth in Auth.entries) for (ls in linkStates) {
            val s = GatewayStatus.of(inputs(mode = mode, auth = auth, phase = Phase.FAILED, linkState = ls))
            assertEquals("$mode $auth $ls", GatewayStatus.LINK_FAILED, s)
            assertEquals(GatewayStatus.Action.RESTART_LINK, s.action)
        }
        for (phase in listOf(Phase.IDLE, Phase.STOPPED)) {
            assertEquals("$phase", GatewayStatus.Action.TURN_ON_LINK, GatewayStatus.of(inputs(phase = phase)).action)
        }
        assertEquals(R.string.shell_status_try_again, GatewayStatus.Action.RESTART_LINK.label)
        assertEquals(listOf(GatewayStatus.LINK_FAILED), GatewayStatus.entries.filter { it.action == GatewayStatus.Action.RESTART_LINK })
        assertEquals(listOf(GatewayStatus.LINK_OFF), GatewayStatus.entries.filter { it.action == GatewayStatus.Action.TURN_ON_LINK })
    }

    /**
     * Review AND-R3-1: a running paired session whose transport lost its GATT service for good (the adapter-on tries ran
     * out after Bluetooth came back; the phase stays ADVERTISING) is not "Waiting for your iPhone / The link is on": it
     * offers the restart its error names (Stop/Start). The live wiring is LinkFailedRestartTest.
     */
    @Test fun aRunningSessionWhoseTransportIsDownOffersARestartNotWaiting() {
        for (phase in running) for (ls in linkStates) {
            val s = GatewayStatus.of(inputs(phase = phase, linkState = ls, transportDown = true))
            assertEquals("$phase $ls", GatewayStatus.LINK_FAILED, s)
            assertEquals(GatewayStatus.Action.RESTART_LINK, s.action)
            assertNotEquals(R.string.shell_status_waiting_detail, s.detail)
        }
        // Stopped, the link is simply off (a new start begins without the flag); a development test stays one.
        assertEquals(GatewayStatus.LINK_OFF, GatewayStatus.of(inputs(phase = Phase.STOPPED, transportDown = true)))
        assertEquals(GatewayStatus.DEVELOPMENT_TEST,
            GatewayStatus.of(inputs(auth = Auth.NOISE_FIXTURE_KEYS, phase = Phase.ADVERTISING, transportDown = true)))
        // Without the flag, the same session waits.
        assertEquals(GatewayStatus.WAITING, GatewayStatus.of(inputs(phase = Phase.ADVERTISING, linkState = null)))
    }

    @Test fun whileTheIPhoneChecksTheCodeNoCodeIsOffered() {
        // GatewayPairing publishes qrText = null, verifying = true once the iPhone used the code (still PENDING).
        val verifying = GatewayStatus.of(inputs(pairing = PairingState.PENDING_LOCAL_CONSENT, verifying = true))
        assertEquals(GatewayStatus.PAIRING_VERIFYING, verifying)
        assertNull("no code to show", verifying.action)
        assertEquals("the Pair step's words", R.string.shell_pair_verifying, verifying.detail)
        assertEquals(GatewaySetupFlow.PairView.VERIFYING,
            GatewaySetupFlow.pairView(PairingState.PENDING_LOCAL_CONSENT, verifying = true, hasCode = false))
        val showing = GatewayStatus.of(inputs(pairing = PairingState.PENDING_LOCAL_CONSENT, verifying = false))
        assertEquals(GatewayStatus.PAIRING, showing)
        assertEquals(GatewayStatus.Action.SHOW_CODE, showing.action)
        // Bluetooth and the permissions still come first, and verifying means nothing outside a pending window.
        assertEquals(GatewayStatus.BLUETOOTH_OFF,
            GatewayStatus.of(inputs(bluetoothOn = false, pairing = PairingState.PENDING_LOCAL_CONSENT, verifying = true)))
        for (p in pairings.filter { it != PairingState.PENDING_LOCAL_CONSENT }) {
            assertEquals("$p", GatewayStatus.of(inputs(pairing = p)), GatewayStatus.of(inputs(pairing = p, verifying = true)))
            assertFalse("$p", GatewayStatus.of(inputs(pairing = p, verifying = true)) == GatewayStatus.PAIRING_VERIFYING)
        }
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
        // Nothing to do: linked, waiting for the iPhone, or the iPhone finishing the pairing.
        val noAction = setOf(GatewayStatus.LINKED, GatewayStatus.WAITING, GatewayStatus.PAIRING_VERIFYING)
        for (s in noAction) assertNull("$s", s.action)
        for (s in GatewayStatus.entries.filter { it !in noAction }) {
            assertTrue("$s offers a way out", s.action != null)
        }
        // Each status says something of its own; only the two pairing states share the title "Pairing".
        assertEquals(GatewayStatus.entries.size, GatewayStatus.entries.map { it.detail }.toSet().size)
        assertEquals(GatewayStatus.entries.size - 1, GatewayStatus.entries.map { it.title }.toSet().size)
        assertEquals(GatewayStatus.PAIRING.title, GatewayStatus.PAIRING_VERIFYING.title)
    }
}
