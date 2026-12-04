package com.example.simcompanion.gateway.lab

/**
 * The helper bridge the lab screen has connected, for the call media glue (WS-G: `FlavorCallAudioPorts` in the lab
 * flavor). Process-wide, set by [LabActivity] on Connect and cleared when that bridge closes. Lab flavor only.
 */
object LabBridgeHolder {
    @Volatile
    var bridge: LabCallAudioPort? = null
        private set

    fun set(b: LabCallAudioPort) {
        bridge = b
    }

    /** Clears the holder only if it still holds [b] (a newer bridge stays). */
    fun clear(b: LabCallAudioPort?) {
        if (b != null && bridge === b) bridge = null
    }
}
