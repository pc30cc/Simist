package com.example.simcompanion.synthrun

/** How the gateway is powered (the sticky `ACTION_BATTERY_CHANGED`'s `EXTRA_PLUGGED`): `none` only on battery. */
enum class Plug(val word: String) {
    NONE("none"), USB("usb"), AC("ac"), WIRELESS("wireless"), DOCK("dock"), OTHER("other");

    companion object {
        /** `BatteryManager.EXTRA_PLUGGED`: 0 none, 1 AC, 2 USB, 4 wireless, 8 dock (API 33); anything else `other`. */
        fun ofPlugged(plugged: Int): Plug = when (plugged) {
            0 -> NONE
            1 -> AC
            2 -> USB
            4 -> WIRELESS
            8 -> DOCK
            else -> OTHER
        }
    }
}

/**
 * The gateway's power and debugger facts at one event (the `pw` record, BAT-1 design section 4.2): deep and light Doze,
 * screen (interactive), battery saver, plug type, charging, battery %, the app standby bucket, the battery-optimisation
 * exemption, background restriction and `Debug.isDebuggerConnected()`. The report's checks C9 ("on battery") and C10
 * ("no debugger") read [plug] and [dbg]. Read by the debug app's power port, never on the link thread.
 */
data class PowerFacts(
    val deep: Boolean,
    val light: Boolean,
    val screen: Boolean,
    val saver: Boolean,
    val plug: Plug,
    val charging: Boolean,
    val pct: Int,
    val bucket: Int,
    val optExempt: Boolean,
    val bgRestricted: Boolean,
    val dbg: Boolean,
) {
    fun record(seq: Long): Rec = Rec(
        "pw", "seq" to seq, "deep" to deep, "light" to light, "screen" to screen, "saver" to saver, "plug" to plug.word,
        "charging" to charging, "pct" to pct, "bucket" to bucket, "opt_exempt" to optExempt, "bg_restricted" to bgRestricted,
        "dbg" to dbg,
    )
}

/** Reads [PowerFacts] now (the debug app: PowerManager, ActivityManager, UsageStatsManager, the battery, Debug). */
fun interface PowerPort {
    fun facts(): PowerFacts
}
