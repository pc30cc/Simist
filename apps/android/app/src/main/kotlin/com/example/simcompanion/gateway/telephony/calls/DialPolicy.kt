// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/app/src/main/java/app/twotell/telecom/CallScreen.kt
package com.example.simcompanion.gateway.telephony.calls

/**
 * Checks on a number the companion asks the gateway to dial (spec §16 "Outgoing flow", "Emergency calls",
 * "USSD/MMI and carrier service codes"). Pure; the emergency lookup is injected.
 */
object DialPolicy {
    private val allowed = "0123456789+*#,;"

    /** Keeps digits, a leading plus, star, hash and pauses; null when nothing dialable is left. Spaces etc. dropped. */
    fun clean(number: String): String? = number.filter { it in allowed }.takeIf { it.any(Char::isDigit) }

    /**
     * A carrier/MMI service code dialed like a number (`*123#`, `*#21#`, `**21*…#`), or any star/hash before the first
     * pause. Such strings may change carrier settings; they never go through the ordinary remote dial (spec §16).
     */
    fun isServiceCode(cleaned: String): Boolean {
        val dialPart = cleaned.substringBefore(',').substringBefore(';')
        return isMmi(cleaned) || '*' in dialPart || '#' in dialPart
    }

    /** The original's MMI shape: starts with star or hash and ends with hash. */
    fun isMmi(num: String): Boolean = num.length >= 2 && (num[0] == '*' || num[0] == '#') && num.endsWith("#")

    /** A USSD request the USSD route accepts: star or hash first, hash last, digits/star/hash only. */
    fun isUssdCode(code: String): Boolean = isMmi(code) && code.all { it.isDigit() || it == '*' || it == '#' }
}

/** Platform emergency-number check (`TelephonyManager.isEmergencyNumber`); throws when it cannot answer. */
fun interface EmergencyNumbers {
    fun isEmergency(number: String): Boolean
}
