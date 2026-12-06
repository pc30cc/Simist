package com.example.simcompanion.gateway.link

import android.content.Context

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
 * must be made in both.
 */
object PairingLauncher {
    fun begin(context: Context, controller: LinkTestController) {
        if (!controller.hasPermissions()) {
            controller.reportError("Bluetooth permissions not granted")
            return
        }
        val p = controller.pairingForUse()
        when {
            !controller.isRunning -> LinkTestService.start(context, LinkTestController.Mode.SESSION)
            controller.sessionNeedsRestartForPairing() -> controller.restart(LinkTestController.Mode.SESSION)
        }
        p.begin()
    }
}
