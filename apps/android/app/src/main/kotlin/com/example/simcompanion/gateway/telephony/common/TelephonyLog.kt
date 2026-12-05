package com.example.simcompanion.gateway.telephony.common

import android.util.Log

/**
 * Allowlisted telephony events (spec §23 "Logs": structured event types, opaque ids, bounded numbers). There is no
 * free-text field on purpose: a phone number, message text, contact name, DTMF digit or USSD answer cannot be passed
 * to the log, because [LogField] only takes opaque ids, numbers, flags and enum names.
 */
enum class TelEvent {
    CALL_ADDED, CALL_CHANGED, CALL_REMOVED, CALL_PRUNED, CALL_COMMAND, CALL_SCREENED, CALL_BLOCKED_IN_SERVICE,
    MISSED_CALLS, SMS_SUBMIT, SMS_RESULT, SMS_OBSERVED, SMS_CURSOR, SMS_WRITE, JOURNAL_RECOVERED, JOURNAL_EXPIRED,
    JOURNAL_PRUNED, JOURNAL_IGNORED, JOURNAL_STORE_ERROR, PROVIDER_REFUSED, USSD, SIM_WATCH, BLOCK_LIST,
}

/** One field of a log event: only values that cannot carry personal content. */
class LogField private constructor(val name: String, val value: String) {
    companion object {
        /** An id this app generated (call id) or an opaque id from the peer (operation id). */
        fun id(name: String, opaque: String?): LogField = LogField(name, opaque?.take(64) ?: "-")
        fun num(name: String, value: Long?): LogField = LogField(name, value?.toString() ?: "-")
        fun flag(name: String, value: Boolean): LogField = LogField(name, value.toString())
        fun <E : Enum<E>> enum(name: String, value: E?): LogField = LogField(name, value?.name ?: "-")
    }

    override fun toString(): String = "$name=$value"
}

/** The telephony layer's log sink. */
interface TelephonyLog {
    fun event(event: TelEvent, vararg fields: LogField)
}

/** Logcat, tag `SC-TEL`. */
class AndroidTelephonyLog : TelephonyLog {
    override fun event(event: TelEvent, vararg fields: LogField) {
        Log.i(TAG, if (fields.isEmpty()) event.name else event.name + " " + fields.joinToString(" "))
    }

    companion object {
        const val TAG = "SC-TEL"
    }
}
