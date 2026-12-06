package com.example.simcompanion.gateway.link

import android.content.Context
import com.example.simcompanion.gateway.link.LinkTestController.Mode

/**
 * Pair from the gateway shell (D17 development preview, D21): the same sequence as `MainActivity.beginPairing`, on the
 * same process-wide [LinkTestController] and its pairing, so the development tab shows the same pairing window and the
 * log gets the same lines (the controller's and the pairing's own; this object writes none of its own). Without the
 * Bluetooth permissions it reports the same error and does nothing else; otherwise it opens a window on the stored key
 * and makes sure an LK1 session that authenticates with it runs (a running echo test or fixture-key session is
 * restarted).
 *
 * MainActivity.kt keeps its own copy: it is a protected development file (docs/product/DEV-UI-CONTRACT.md), and
 * folding `beginPairing` into this object is deferred and owner-gated (D17-UI-PLAN.md step U14). A fix to one copy
 * must be made in both. The sequence runs over [Steps], so PairingLauncherTest can check it step by step (a host test
 * cannot make the Keystore-sealed pairing); [ControllerSteps] maps each step onto the controller one to one.
 */
object PairingLauncher {
    fun begin(context: Context, controller: LinkTestController) = begin(ControllerSteps(context, controller))

    internal fun begin(controller: Steps) {
        if (!controller.hasPermissions()) {
            controller.reportError("Bluetooth permissions not granted")
            return
        }
        val p = controller.pairingForUse()
        when {
            !controller.isRunning -> controller.startService(Mode.SESSION)
            controller.sessionNeedsRestartForPairing() -> controller.restart(Mode.SESSION)
        }
        p.begin()
    }

    /** What `MainActivity.beginPairing` calls, by the same names. */
    internal interface Steps {
        fun hasPermissions(): Boolean
        fun reportError(reason: String)

        /** The pairing, made if needed (debug fixture keys are dropped); its window opens with [Window.begin]. */
        fun pairingForUse(): Window
        val isRunning: Boolean
        fun sessionNeedsRestartForPairing(): Boolean

        /** `LinkTestService.start(context, mode)`. */
        fun startService(mode: Mode)
        fun restart(mode: Mode)
    }

    internal fun interface Window {
        fun begin()
    }

    internal class ControllerSteps(private val context: Context, private val c: LinkTestController) : Steps {
        override fun hasPermissions() = c.hasPermissions()
        override fun reportError(reason: String) = c.reportError(reason)
        override fun pairingForUse(): Window = c.pairingForUse().let { pairing -> Window { pairing.begin() } }
        override val isRunning: Boolean get() = c.isRunning
        override fun sessionNeedsRestartForPairing() = c.sessionNeedsRestartForPairing()
        override fun startService(mode: Mode) = LinkTestService.start(context, mode)
        override fun restart(mode: Mode) = c.restart(mode)
    }
}
