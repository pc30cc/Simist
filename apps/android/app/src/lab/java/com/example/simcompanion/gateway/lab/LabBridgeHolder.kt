package com.example.simcompanion.gateway.lab

import java.util.concurrent.CopyOnWriteArrayList

/**
 * The helper bridge the lab screen has connected, for the call media glue (WS-G: `FlavorCallAudioPorts` in the lab
 * flavor). Process-wide, set by [LabActivity] on Connect; cleared when that bridge closes ([HelperBridge.close], also
 * when its helper goes away), and by [LabActivity] before a new Connect and in onDestroy. Lab flavor only.
 *
 * Observers ([observe]) hear every change of the held bridge, so that a bridge connected while a call is already ACTIVE
 * gets its MEDIA offer at once (audio r2 U2; CallMediaController.portsChanged).
 */
object LabBridgeHolder {
    @Volatile
    var bridge: LabCallAudioPort? = null
        private set

    private val listeners = CopyOnWriteArrayList<() -> Unit>()

    fun set(b: LabCallAudioPort) {
        if (bridge === b) return
        bridge = b
        changed()
    }

    /** Clears the holder only if it still holds [b] (a newer bridge stays). */
    fun clear(b: LabCallAudioPort?) {
        if (b != null && bridge === b) {
            bridge = null
            changed()
        }
    }

    /** Calls [listener] (on the caller's thread of [set]/[clear]) at every change until the handle is closed. */
    fun observe(listener: () -> Unit): AutoCloseable {
        listeners += listener
        return AutoCloseable { listeners -= listener }
    }

    private fun changed() {
        for (l in listeners) runCatching { l() }
    }
}
