// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/app/src/main/java/app/twotell/data/DeviceRepo.kt
package com.example.simcompanion.gateway.telephony.calllog

import android.content.ContentResolver
import android.database.ContentObserver
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.CallLog
import com.example.simcompanion.gateway.telephony.common.LogField
import com.example.simcompanion.gateway.telephony.common.ProviderSelection
import com.example.simcompanion.gateway.telephony.common.TelEvent
import com.example.simcompanion.gateway.telephony.common.TelephonyLog

enum class CallLogType { INCOMING, OUTGOING, MISSED, VOICEMAIL, REJECTED, BLOCKED, ANSWERED_EXTERNALLY, OTHER;
    companion object {
        fun of(type: Int): CallLogType = when (type) {
            CallLog.Calls.INCOMING_TYPE -> INCOMING
            CallLog.Calls.OUTGOING_TYPE -> OUTGOING
            CallLog.Calls.MISSED_TYPE -> MISSED
            CallLog.Calls.VOICEMAIL_TYPE -> VOICEMAIL
            CallLog.Calls.REJECTED_TYPE -> REJECTED
            CallLog.Calls.BLOCKED_TYPE -> BLOCKED
            CallLog.Calls.ANSWERED_EXTERNALLY_TYPE -> ANSWERED_EXTERNALLY
            else -> OTHER
        }
    }
}

/**
 * One row of Android's call log. The call log is Android's complete record (READ_CALL_LOG), distinct from the calls
 * this app observed (spec §18 "Distinguish complete Android call-log access from application-observed events").
 */
data class CallLogEntry(
    val providerId: Long,
    val number: String,
    val cachedName: String?,
    val dateMillis: Long,
    val durationSeconds: Long,
    val type: CallLogType,
    val subscriptionId: Int?,
)

/**
 * Reads the call log (READ_CALL_LOG). Read-only: the original's delete (as default phone app) and its debug
 * test-row insertion are not taken (spec §18 read-only initial scope).
 */
class CallLogReader(
    private val resolver: ContentResolver,
    private val subForAccountId: (String?) -> Int?,
    private val log: TelephonyLog,
) {
    private var observer: ContentObserver? = null

    /**
     * Rows with id > [since], oldest first; a full read (since ≤ 0) is the newest [cap], oldest first. With
     * [minDateMs] > 0 only rows dated at or after it: the window is part of the provider query, before the limit, so
     * rows outside it never take a place in the result (also not among the newest [cap]). With [upToId] only rows with
     * id ≤ it (the recent-calls page read up to the [maxId] seen just before, so page and cursor are one moment).
     */
    fun since(since: Long, cap: Int = 1000, minDateMs: Long = 0, upToId: Long? = null): List<CallLogEntry> =
        if (since <= 0) read(null, newest = true, cap, minDateMs, upToId).reversed()
        else read(since, newest = false, cap, minDateMs, upToId)

    /**
     * Rows with id > [id], oldest first, at most [cap], also for [id] 0 (from the first row, unlike [since]); the
     * [minDateMs] window as in [since]. For paging and explicit fetches by id.
     */
    fun after(id: Long, cap: Int, minDateMs: Long = 0): List<CallLogEntry> =
        read(id.coerceAtLeast(0), newest = false, cap, minDateMs)

    private fun read(afterId: Long?, newest: Boolean, cap: Int, minDateMs: Long, upToId: Long? = null): List<CallLogEntry> {
        val out = ArrayList<CallLogEntry>()
        val cols = arrayOf(CallLog.Calls._ID, CallLog.Calls.NUMBER, CallLog.Calls.CACHED_NAME, CallLog.Calls.DATE,
            CallLog.Calls.DURATION, CallLog.Calls.TYPE, CallLog.Calls.PHONE_ACCOUNT_ID)
        val sel = ProviderSelection.afterIdInWindow(afterId, minDateMs, CallLog.Calls._ID, CallLog.Calls.DATE, atMostId = upToId)
        val args = Bundle().apply {
            if (sel.sql != null) {
                putString(ContentResolver.QUERY_ARG_SQL_SELECTION, sel.sql)
                putStringArray(ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS, sel.args.toTypedArray())
            }
            putString(ContentResolver.QUERY_ARG_SQL_SORT_ORDER, "${CallLog.Calls._ID} " + if (newest) "DESC" else "ASC")
            putInt(ContentResolver.QUERY_ARG_LIMIT, cap)
        }
        try {
            resolver.query(CallLog.Calls.CONTENT_URI, cols, args, null)?.use { c ->
                while (out.size < cap && c.moveToNext()) {
                    out += CallLogEntry(c.getLong(0), c.getString(1) ?: "", c.getString(2), c.getLong(3), c.getLong(4),
                        CallLogType.of(c.getInt(5)), subForAccountId(c.getString(6)))
                }
            }
        } catch (e: SecurityException) {
            log.event(TelEvent.PROVIDER_REFUSED, LogField.flag("callLog", true))
        }
        return out
    }

    /** The highest call-log id, whatever its date; 0 when the call log is empty, null when unreadable. */
    fun maxId(): Long? = try {
        val args = Bundle().apply {
            putString(ContentResolver.QUERY_ARG_SQL_SORT_ORDER, "${CallLog.Calls._ID} DESC")
            putInt(ContentResolver.QUERY_ARG_LIMIT, 1)
        }
        resolver.query(CallLog.Calls.CONTENT_URI, arrayOf(CallLog.Calls._ID), args, null)
            ?.use { c -> if (c.moveToFirst()) c.getLong(0) else 0L }
    } catch (e: SecurityException) {
        log.event(TelEvent.PROVIDER_REFUSED, LogField.flag("callLog", true))
        null
    }

    /** Every call-log id, ascending; null when unreadable. */
    fun allIds(): List<Long>? = try {
        resolver.query(CallLog.Calls.CONTENT_URI, arrayOf(CallLog.Calls._ID), null, null, "${CallLog.Calls._ID} ASC")
            ?.use { c -> buildList { while (c.moveToNext()) add(c.getLong(0)) } }
    } catch (e: SecurityException) {
        log.event(TelEvent.PROVIDER_REFUSED, LogField.flag("callLog", true))
        null
    }

    @Synchronized
    fun observe(onChange: () -> Unit, handler: Handler = Handler(Looper.getMainLooper())): Boolean {
        if (observer != null) return true
        val o = object : ContentObserver(handler) {
            override fun onChange(selfChange: Boolean) = onChange()
        }
        // Kept only once registered: a refused registration (no READ_CALL_LOG yet) is tried again by the next call.
        if (runCatching { resolver.registerContentObserver(CallLog.Calls.CONTENT_URI, true, o) }.isFailure) return false
        observer = o
        return true
    }

    @Synchronized
    fun stop() {
        observer?.let { runCatching { resolver.unregisterContentObserver(it) } }
        observer = null
    }
}
