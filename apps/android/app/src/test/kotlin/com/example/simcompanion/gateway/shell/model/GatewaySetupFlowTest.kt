package com.example.simcompanion.gateway.shell.model

import com.example.simcompanion.gateway.shell.model.GatewaySetupFlow.Facts
import com.example.simcompanion.gateway.shell.model.GatewaySetupFlow.PairView
import com.example.simcompanion.gateway.shell.model.GatewaySetupFlow.Step
import com.example.simcompanion.protocol.PairingState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** The shell's setup steps (D17 preview, D21): required steps hold until done, optional ones skip. JVM only. */
class GatewaySetupFlowTest {
    private val none = Facts(nearbyGranted = false, bluetoothOn = false, pairing = PairingState.UNPAIRED)
    private val ready = Facts(nearbyGranted = true, bluetoothOn = true, pairing = PairingState.UNPAIRED)
    private val paired = ready.copy(pairing = PairingState.PAIRED)

    @Test fun aPairedPhoneOpensOnHomeOthersOnWelcome() {
        assertEquals(Step.HOME, GatewaySetupFlow.start(paired))
        for (p in listOf(null) + PairingState.entries.filter { it != PairingState.PAIRED }) {
            assertEquals("$p", Step.WELCOME, GatewaySetupFlow.start(ready.copy(pairing = p)))
        }
    }

    @Test fun requiredStepsHoldUntilDone() {
        assertEquals(Step.NEARBY, GatewaySetupFlow.next(Step.WELCOME, none))
        assertEquals(Step.NEARBY, GatewaySetupFlow.next(Step.NEARBY, none))
        val nearby = none.copy(nearbyGranted = true)
        assertEquals(Step.BLUETOOTH, GatewaySetupFlow.next(Step.NEARBY, nearby))
        assertEquals(Step.BLUETOOTH, GatewaySetupFlow.next(Step.BLUETOOTH, nearby))
        assertEquals(Step.PAIR, GatewaySetupFlow.next(Step.BLUETOOTH, ready))
        assertEquals(Step.PAIR, GatewaySetupFlow.next(Step.PAIR, ready))
        assertEquals(Step.PAIRED, GatewaySetupFlow.next(Step.PAIR, paired))
    }

    @Test fun stepsAlreadyDoneAreSkippedGoingForward() {
        assertEquals(Step.PAIR, GatewaySetupFlow.next(Step.WELCOME, ready))
        assertEquals(Step.BLUETOOTH, GatewaySetupFlow.next(Step.WELCOME, none.copy(nearbyGranted = true)))
        assertEquals(Step.PAIRED, GatewaySetupFlow.next(Step.WELCOME, paired))
    }

    @Test fun accessAndBatteryAreOptional() {
        assertEquals(Step.ACCESS, GatewaySetupFlow.next(Step.PAIRED, paired))
        assertEquals(Step.BATTERY, GatewaySetupFlow.next(Step.ACCESS, paired))
        assertEquals(Step.HOME, GatewaySetupFlow.next(Step.BATTERY, paired))
        assertEquals(Step.HOME, GatewaySetupFlow.next(Step.HOME, paired))
    }

    @Test fun backPassesOverSkippedSteps() {
        assertNull(GatewaySetupFlow.back(Step.WELCOME, ready))
        assertNull(GatewaySetupFlow.back(Step.HOME, paired))
        assertEquals(Step.WELCOME, GatewaySetupFlow.back(Step.PAIR, ready))
        assertEquals(Step.BLUETOOTH, GatewaySetupFlow.back(Step.PAIR, ready.copy(bluetoothOn = false)))
        assertEquals(Step.NEARBY, GatewaySetupFlow.back(Step.BLUETOOTH, none))
        assertEquals(Step.WELCOME, GatewaySetupFlow.back(Step.BLUETOOTH, none.copy(nearbyGranted = true)))
        assertEquals(Step.ACCESS, GatewaySetupFlow.back(Step.BATTERY, paired))
    }

    @Test fun pairAndPairedFollowThePairing() {
        assertEquals(Step.PAIRED, GatewaySetupFlow.settle(Step.PAIR, paired))
        assertEquals(Step.PAIR, GatewaySetupFlow.settle(Step.PAIRED, ready.copy(pairing = PairingState.REVOKED)))
        assertEquals(Step.ACCESS, GatewaySetupFlow.settle(Step.ACCESS, ready))
    }

    @Test fun theChipCountsFiveSteps() {
        assertEquals(listOf(1, 2, 3, 3, 4, 5), Step.entries.filter { it.number > 0 }.map { it.number })
        assertEquals(GatewaySetupFlow.NUMBERED, Step.entries.maxOf { it.number })
    }

    @Test fun thePairViewFollowsThePairingState() {
        assertEquals(PairView.START, GatewaySetupFlow.pairView(null, false, false))
        assertEquals(PairView.START, GatewaySetupFlow.pairView(PairingState.UNPAIRED, false, false))
        assertEquals(PairView.START, GatewaySetupFlow.pairView(PairingState.REVOKED, false, false))
        assertEquals(PairView.CODE, GatewaySetupFlow.pairView(PairingState.PENDING_LOCAL_CONSENT, false, true))
        assertEquals(PairView.VERIFYING, GatewaySetupFlow.pairView(PairingState.PENDING_LOCAL_CONSENT, true, true))
        assertEquals(PairView.START, GatewaySetupFlow.pairView(PairingState.PENDING_LOCAL_CONSENT, false, false))
        assertEquals(PairView.EXPIRED, GatewaySetupFlow.pairView(PairingState.EXPIRED_PAIRING_ATTEMPT, false, false))
        assertEquals(PairView.PAIR_AGAIN, GatewaySetupFlow.pairView(PairingState.REPAIR_REQUIRED, false, false))
        assertEquals(PairView.PAIRED, GatewaySetupFlow.pairView(PairingState.PAIRED, false, false))
    }

    /**
     * The progress bar under the top bar (D37): step n of 5 fills n fifths, so it grows by one fifth a step and is full
     * on the last numbered step; Welcome and Home (number 0) have no bar, nor has any number outside the steps.
     */
    @Test fun theProgressBarFollowsTheNumberedSteps() {
        for (step in Step.entries) {
            val p = GatewaySetupFlow.progress(step.number)
            if (step.number == 0) {
                assertNull("$step", p)
            } else {
                assertEquals("$step", step.number / 5f, p!!, 0f)
            }
        }
        assertEquals(0.2f, GatewaySetupFlow.progress(Step.NEARBY.number)!!, 0f)
        assertEquals(0.6f, GatewaySetupFlow.progress(Step.PAIRED.number)!!, 1e-6f)
        assertEquals(1f, GatewaySetupFlow.progress(Step.BATTERY.number)!!, 0f)
        assertEquals(5, GatewaySetupFlow.NUMBERED)
        assertNull(GatewaySetupFlow.progress(-1))
        assertNull(GatewaySetupFlow.progress(GatewaySetupFlow.NUMBERED + 1))
    }
}
