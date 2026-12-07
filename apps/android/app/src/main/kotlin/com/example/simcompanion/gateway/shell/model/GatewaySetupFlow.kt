package com.example.simcompanion.gateway.shell.model

import androidx.annotation.StringRes
import com.example.simcompanion.gateway.R
import com.example.simcompanion.protocol.PairingState

/**
 * The gateway shell's setup flow (D17 preview, D21; docs/product/D17-UI-PLAN.md section 9): Welcome, then the numbered
 * steps Nearby devices, Bluetooth, Pair (and Paired), Phone and messages access, Battery, then Home. Pure: the activity
 * passes in [Facts] read from Android and the controller; nothing here asks, starts or stores anything.
 *
 * A paired phone opens on Home. A step whose condition already holds is skipped going forward (permissions granted,
 * Bluetooth on); Pair shows its Paired result instead. Nearby devices, Bluetooth and Pair must be done before going on;
 * Access and Battery are optional ("Skip" is "Next").
 */
object GatewaySetupFlow {
    enum class Step(
        /** Position on the "Setup n of [NUMBERED]" label and progress bar; 0 for Welcome and Home, which show neither. */
        val number: Int,
        @StringRes val title: Int,
    ) {
        WELCOME(0, R.string.shell_welcome_title),
        NEARBY(1, R.string.shell_nearby_title),
        BLUETOOTH(2, R.string.shell_bluetooth_title),
        PAIR(3, R.string.shell_pair_title),
        PAIRED(3, R.string.shell_paired_title),
        ACCESS(4, R.string.shell_access_title),
        BATTERY(5, R.string.shell_battery_title),
        HOME(0, R.string.shell_home_title),
    }

    /** The label's total. */
    const val NUMBERED = 5

    /**
     * How far the progress bar under the top bar is filled on the step at [number] (D37: Material's linear progress
     * indicator for the numbered steps): n of [NUMBERED], so step 1 shows a fifth and step 5 a full bar; null for the
     * pages that are not numbered steps (Welcome, Home: no bar).
     */
    fun progress(number: Int): Float? = if (number in 1..NUMBERED) number.toFloat() / NUMBERED else null

    data class Facts(
        /** BLUETOOTH_ADVERTISE and BLUETOOTH_CONNECT (PermissionChecklist.requiredGranted for the Nearby step). */
        val nearbyGranted: Boolean,
        val bluetoothOn: Boolean,
        /** The stored pairing's state; null when no pairing object exists. */
        val pairing: PairingState?,
    ) {
        val paired: Boolean get() = pairing == PairingState.PAIRED
    }

    /** Where the shell opens: Home for a paired phone, else Welcome. */
    fun start(f: Facts): Step = if (f.paired) Step.HOME else Step.WELCOME

    /** Whether the step's own condition holds, so that Next may leave it. */
    fun canContinue(step: Step, f: Facts): Boolean = when (step) {
        Step.NEARBY -> f.nearbyGranted
        Step.BLUETOOTH -> f.bluetoothOn
        Step.PAIR -> f.paired
        else -> true
    }

    /** Next (or Skip on an optional step). A required step that is not done stays where it is. */
    fun next(step: Step, f: Facts): Step = when {
        !canContinue(step, f) -> step
        else -> when (step) {
            Step.WELCOME -> firstFrom(Step.NEARBY, f)
            Step.NEARBY -> firstFrom(Step.BLUETOOTH, f)
            Step.BLUETOOTH -> firstFrom(Step.PAIR, f)
            Step.PAIR -> Step.PAIRED
            Step.PAIRED -> Step.ACCESS
            Step.ACCESS -> Step.BATTERY
            Step.BATTERY, Step.HOME -> Step.HOME
        }
    }

    /** Back: the step before, passing over those that [next] would skip now; null leaves the shell (from Welcome or Home). */
    fun back(step: Step, f: Facts): Step? = when (step) {
        Step.WELCOME, Step.HOME -> null
        Step.NEARBY -> Step.WELCOME
        Step.BLUETOOTH -> if (f.nearbyGranted) Step.WELCOME else Step.NEARBY
        Step.PAIR, Step.PAIRED -> when {
            !f.nearbyGranted -> Step.NEARBY
            !f.bluetoothOn -> Step.BLUETOOTH
            else -> Step.WELCOME
        }
        Step.ACCESS -> Step.PAIRED
        Step.BATTERY -> Step.ACCESS
    }

    /**
     * The step to show for [step] once the facts changed under it: a pairing that completes moves Pair to Paired, and
     * one that is lost (forgotten or unreadable) moves Paired back to Pair. Other steps stay; they show their own state.
     */
    fun settle(step: Step, f: Facts): Step = when {
        step == Step.PAIR && f.paired -> Step.PAIRED
        step == Step.PAIRED && !f.paired -> Step.PAIR
        else -> step
    }

    private fun firstFrom(step: Step, f: Facts): Step = when {
        step <= Step.NEARBY && !f.nearbyGranted -> Step.NEARBY
        step <= Step.BLUETOOTH && !f.bluetoothOn -> Step.BLUETOOTH
        f.paired -> Step.PAIRED
        else -> Step.PAIR
    }

    /** What the Pair step shows for the pairing's state. */
    enum class PairView {
        /** No window open: the "Pair an iPhone" button. */
        START,
        /** The QR is shown with seconds left and Cancel. */
        CODE,
        /** The iPhone used the code; the session is finishing its check (no QR). */
        VERIFYING,
        /** The last code expired unused: a button for a new one. */
        EXPIRED,
        /** The stored pairing could not be read: pair again. */
        PAIR_AGAIN,
        /** Done: the Paired step takes over. */
        PAIRED,
    }

    fun pairView(state: PairingState?, verifying: Boolean, hasCode: Boolean): PairView = when (state) {
        null, PairingState.UNPAIRED, PairingState.REVOKED -> PairView.START
        PairingState.PENDING_LOCAL_CONSENT -> when {
            verifying -> PairView.VERIFYING
            hasCode -> PairView.CODE
            else -> PairView.START
        }
        PairingState.EXPIRED_PAIRING_ATTEMPT -> PairView.EXPIRED
        PairingState.REPAIR_REQUIRED -> PairView.PAIR_AGAIN
        PairingState.PAIRED -> PairView.PAIRED
    }
}
