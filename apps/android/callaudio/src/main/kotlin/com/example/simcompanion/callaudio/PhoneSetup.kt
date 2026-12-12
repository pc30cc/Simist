package com.example.simcompanion.callaudio

import android.content.ActivityNotFoundException
import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.provider.Settings
import com.example.simcompanion.selfadb.enable.EnableGuide

/**
 * What the app can read of the phone's own setup, for [EnableGuide] (CALL-AUDIO-2 §4 component 1). Both switches are
 * world-readable `Settings.Global` values; nothing here writes one (the first enablement is the user's, ADR-0011 R9).
 */
object PhoneSetup {
    /** `Settings.Global.ADB_WIFI_ENABLED` is hidden from the SDK; the name is stable since Android 11. */
    const val ADB_WIFI_ENABLED = "adb_wifi_enabled"

    fun facts(resolver: ContentResolver, paired: Boolean, pairingActive: Boolean): EnableGuide.SetupFacts =
        EnableGuide.SetupFacts(
            developerOptions = flag(resolver, Settings.Global.DEVELOPMENT_SETTINGS_ENABLED),
            wirelessDebugging = flag(resolver, ADB_WIFI_ENABLED),
            paired = paired,
            pairingActive = pairingActive,
        )

    /** 1 → ON, 0 → OFF; absent, unreadable or anything else → UNKNOWN (never guessed as ON). */
    fun flag(resolver: ContentResolver, name: String): EnableGuide.Flag =
        when (runCatching { Settings.Global.getString(resolver, name) }.getOrNull()?.trim()) {
            "1" -> EnableGuide.Flag.ON
            "0" -> EnableGuide.Flag.OFF
            else -> EnableGuide.Flag.UNKNOWN
        }

    /**
     * Opens the Settings page for [target] in a new task. A phone whose Settings app does not offer that page gets the
     * main Settings page instead; returns false only when not even that opens.
     *
     * [beside]: in split screen next to the app, where the phone can ([BESIDE]; Android 12L and later enter split screen
     * from full screen with it, "best effort", and a phone that cannot opens the page full screen as usual). The pairing
     * step needs it: Android's "Pair device with pairing code" shows the code only while it stays on screen, and on some
     * phones it closes as soon as the person leaves Settings for the notification shade (S7 F4). Pass the activity as
     * [context], so the page opens beside it.
     */
    fun open(context: Context, target: EnableGuide.SettingsTarget, beside: Boolean = false): Boolean {
        val flags = Intent.FLAG_ACTIVITY_NEW_TASK or (if (beside) BESIDE else 0)
        return start(context, Intent(target.action), flags) || start(context, Intent(Settings.ACTION_SETTINGS), flags)
    }

    /**
     * Split screen next to the app. `FLAG_ACTIVITY_MULTIPLE_TASK` too: Settings usually still runs from the earlier steps,
     * and with `FLAG_ACTIVITY_NEW_TASK` alone Android brings that task to the front, full screen, instead of starting the
     * page beside the app (seen on the gateway, S7 probe 1). The flag's reference: "setting FLAG_ACTIVITY_MULTIPLE_TASK is
     * required if you want a new instance of an existing activity to be created".
     */
    private const val BESIDE = Intent.FLAG_ACTIVITY_LAUNCH_ADJACENT or Intent.FLAG_ACTIVITY_MULTIPLE_TASK

    private fun start(context: Context, intent: Intent, flags: Int): Boolean = try {
        context.startActivity(intent.addFlags(flags))
        true
    } catch (e: ActivityNotFoundException) {
        false
    } catch (e: SecurityException) {
        false
    }
}
