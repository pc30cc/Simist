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
     */
    fun open(context: Context, target: EnableGuide.SettingsTarget): Boolean =
        start(context, Intent(target.action)) || start(context, Intent(Settings.ACTION_SETTINGS))

    private fun start(context: Context, intent: Intent): Boolean = try {
        context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        true
    } catch (e: ActivityNotFoundException) {
        false
    } catch (e: SecurityException) {
        false
    }
}
