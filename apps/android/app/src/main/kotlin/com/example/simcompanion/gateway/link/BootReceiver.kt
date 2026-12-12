package com.example.simcompanion.gateway.link

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.util.Log
import com.example.simcompanion.gateway.pairing.GatewayPairing
import com.example.simcompanion.protocol.PairingState

/**
 * The gateway after a reboot (ADR-0009 decision 9): on `BOOT_COMPLETED` start the LK1 session's foreground service
 * (type connectedDevice, allowed from BOOT_COMPLETED on Android 15) only when a pairing is stored and the Bluetooth
 * permissions are granted. Declared `exported="false"` in the development flavor's manifest, next to the service, and
 * not direct-boot aware: it runs after the first unlock, and the trust record stays in credential-encrypted storage.
 * Nothing else runs at boot; without a pairing nothing starts.
 *
 * The same after an update of this app (`MY_PACKAGE_REPLACED`, owner handover 2026-12-08): installing a new build ends
 * the process and with it the running session, which nothing started again until a reboot or a tap on Turn on link (the
 * iPhone showed "Can't reach your Android phone"). Android exempts this broadcast from the background start limits on
 * foreground services, as it does BOOT_COMPLETED. Its lines say "after app update", so a run report's "start: after
 * boot" lines (lk1-background-report.py B10) count only reboots.
 */
class BootReceiver : BroadcastReceiver() {
    enum class Decision(private val text: String) {
        START("%s, pairing stored and Bluetooth permissions granted: starting the LK1 session service"),
        NO_PAIRING("%s skipped: no pairing stored"),
        NO_PERMISSIONS("%s skipped: Bluetooth permissions not granted"),
        ;

        /** The line after a reboot (unchanged: lk1-background-report.py reads it). */
        val line: String get() = lineAfter(Trigger.BOOT)

        fun lineAfter(trigger: Trigger): String = "start: " + text.format(trigger.words)
    }

    /** What the receiver was woken for. */
    enum class Trigger(val action: String, val words: String) {
        BOOT(Intent.ACTION_BOOT_COMPLETED, "after boot"),
        APP_UPDATE(Intent.ACTION_MY_PACKAGE_REPLACED, "after app update"),
    }

    companion object {
        /**
         * Whether a companion is paired. The trust file exists from the gateway's first start on, paired or not (its own
         * key; S7 F3: an update of a never-paired app started the session service), so only a record that holds a
         * companion counts: the state of the process's pairing ([LinkTestController.pairing], made at its start from
         * that record). Read only when the permissions are granted, so a phone without them never opens the sealed
         * record here; its line then says the permissions are missing, as before.
         */
        internal fun pairingStored(context: Context, permissionsGranted: Boolean): Boolean {
            if (!GatewayPairing.hasStoredTrust(context)) return false
            if (!permissionsGranted) return true
            return LinkTestController.get(context).pairing?.ui?.value?.state == PairingState.PAIRED
        }

        fun decide(pairingStored: Boolean, permissionsGranted: Boolean): Decision = when {
            !pairingStored -> Decision.NO_PAIRING
            !permissionsGranted -> Decision.NO_PERMISSIONS
            else -> Decision.START
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        val trigger = Trigger.entries.firstOrNull { it.action == intent.action } ?: return
        val granted = LinkTestController.REQUIRED_PERMISSIONS.all {
            context.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED
        }
        val d = decide(pairingStored(context, granted), granted)
        val line = d.lineAfter(trigger)
        Log.i(LinkTestController.TAG, line)
        if (d != Decision.START) return
        LinkTestController.get(context).note(line)
        LinkTestService.start(context, LinkTestController.Mode.SESSION)
    }
}
