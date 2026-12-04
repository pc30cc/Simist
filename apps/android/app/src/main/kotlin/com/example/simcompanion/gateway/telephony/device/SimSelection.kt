// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/app/src/main/java/app/twotell/data/DeviceRepo.kt
package com.example.simcompanion.gateway.telephony.device

import com.example.simcompanion.gateway.telephony.common.Refusal

/** The active SIMs as Android reports them (subscription ids), read fresh before every chargeable action. */
interface SimDirectory {
    /** Active subscription ids; empty without SIM or without READ_PHONE_STATE. */
    fun activeSubscriptionIds(): List<Int>
    fun defaultVoiceSubscriptionId(): Int?
    fun defaultSmsSubscriptionId(): Int?
}

sealed interface SimChoice {
    data class Use(val subscriptionId: Int) : SimChoice
    data class Refuse(val refusal: Refusal) : SimChoice
}

/**
 * Which SIM a send or dial uses (the original's `resolveSub`, with one change required by spec §16 "No silent
 * switching to another paid line if the selected SIM disappears"): a requested SIM that is not active is refused,
 * never replaced by the default or the first SIM. Without a request: the default SIM if it is active, else the only
 * active SIM; with several and no default, the caller must choose (never "ask every time": nobody sees the gateway's
 * SIM chooser).
 */
object SimSelection {
    fun resolve(requested: Int?, active: List<Int>, default: Int?): SimChoice = when {
        active.isEmpty() -> SimChoice.Refuse(Refusal.SIM_UNAVAILABLE)
        requested != null -> if (requested in active) SimChoice.Use(requested) else SimChoice.Refuse(Refusal.SIM_UNAVAILABLE)
        default != null && default in active -> SimChoice.Use(default)
        active.size == 1 -> SimChoice.Use(active.single())
        else -> SimChoice.Refuse(Refusal.SIM_REQUIRED)
    }
}
