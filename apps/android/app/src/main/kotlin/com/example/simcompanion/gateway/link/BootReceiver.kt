package com.example.simcompanion.gateway.link

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.util.Log
import com.example.simcompanion.gateway.pairing.GatewayPairing

/**
 * The gateway after a reboot (ADR-0009 decision 9): on `BOOT_COMPLETED` start the LK1 session's foreground service
 * (type connectedDevice, allowed from BOOT_COMPLETED on Android 15) only when a pairing is stored and the Bluetooth
 * permissions are granted. Declared `exported="false"` in the development flavor's manifest, next to the service, and
 * not direct-boot aware: it runs after the first unlock, and the trust record stays in credential-encrypted storage.
 * Nothing else runs at boot; without a pairing nothing starts.
 */
class BootReceiver : BroadcastReceiver() {
    enum class Decision(val line: String) {
        START("start: after boot, pairing stored and Bluetooth permissions granted: starting the LK1 session service"),
        NO_PAIRING("start: after boot skipped: no pairing stored"),
        NO_PERMISSIONS("start: after boot skipped: Bluetooth permissions not granted"),
    }

    companion object {
        fun decide(pairingStored: Boolean, permissionsGranted: Boolean): Decision = when {
            !pairingStored -> Decision.NO_PAIRING
            !permissionsGranted -> Decision.NO_PERMISSIONS
            else -> Decision.START
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_BOOT_COMPLETED) return
        val granted = LinkTestController.REQUIRED_PERMISSIONS.all {
            context.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED
        }
        val d = decide(GatewayPairing.hasStoredTrust(context), granted)
        Log.i(LinkTestController.TAG, d.line)
        if (d != Decision.START) return
        LinkTestController.get(context).note(d.line)
        LinkTestService.start(context, LinkTestController.Mode.SESSION)
    }
}
