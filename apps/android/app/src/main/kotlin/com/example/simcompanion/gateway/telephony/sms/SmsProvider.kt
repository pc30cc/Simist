// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/app/src/main/java/app/twotell/data/SmsRepo.kt
package com.example.simcompanion.gateway.telephony.sms

import android.content.ContentResolver
import android.content.ContentValues
import android.database.ContentObserver
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.Telephony
import androidx.core.net.toUri
import com.example.simcompanion.gateway.telephony.common.AccessStatus
import com.example.simcompanion.gateway.telephony.common.KeyValueStore
import com.example.simcompanion.gateway.telephony.common.LogField
import com.example.simcompanion.gateway.telephony.common.ProviderSelection
import com.example.simcompanion.gateway.telephony.common.Refusal
import com.example.simcompanion.gateway.telephony.common.TelEvent
import com.example.simcompanion.gateway.telephony.common.TelephonyLog
import com.example.simcompanion.gateway.telephony.common.TelephonyPermission
import com.example.simcompanion.gateway.telephony.common.TelephonyRole

/** The SMS provider's box (`Telephony.Sms.TYPE`). */
enum class SmsBox { INBOX, SENT, DRAFT, OUTBOX, FAILED, QUEUED, OTHER;
    companion object {
        fun of(type: Int): SmsBox = when (type) {
            Telephony.Sms.MESSAGE_TYPE_INBOX -> INBOX
            Telephony.Sms.MESSAGE_TYPE_SENT -> SENT
            Telephony.Sms.MESSAGE_TYPE_DRAFT -> DRAFT
            Telephony.Sms.MESSAGE_TYPE_OUTBOX -> OUTBOX
            Telephony.Sms.MESSAGE_TYPE_FAILED -> FAILED
            Telephony.Sms.MESSAGE_TYPE_QUEUED -> QUEUED
            else -> OTHER
        }
    }
}

/**
 * One SMS row from the system provider (spec §17 "Message model": the Android source reference is [providerId]; a
 * phone number alone is never an id). [body] and [address] are user content: never logged.
 */
data class SmsMessage(
    val providerId: Long,
    val threadId: Long,
    val address: String,
    val body: String,
    val dateMillis: Long,
    val box: SmsBox,
    val read: Boolean,
    val subscriptionId: Int?,
)

/**
 * Reads the system SMS provider (READ_SMS). Read-only: the provider is written only through [SmsWriter], and only
 * while this app is the default SMS app. A missing permission reads as an empty result (or null where "empty" would
 * be misread), never as a crash.
 */
class SmsProviderReader(private val resolver: ContentResolver, private val log: TelephonyLog) {
    private val uri: Uri = Telephony.Sms.CONTENT_URI
    private val cols = arrayOf("_id", "thread_id", "address", "body", "date", "type", "read", "sub_id")

    fun maxId(): Long = query(null, null, "_id DESC", 1).firstOrNull()?.providerId ?: 0

    /**
     * The highest SMS id, 0 for an empty provider, or null when the provider cannot be read now (no READ_SMS, no
     * cursor, an error): unlike [maxId], an unreadable provider is never taken for an empty one.
     */
    fun newestId(): Long? = try {
        ids(null, null, "_id DESC", 1)?.let { it.firstOrNull() ?: 0L }
    } catch (e: RuntimeException) {
        log.event(TelEvent.PROVIDER_REFUSED, LogField.flag("sms", true))
        null
    }

    /** Messages with id > [since], oldest first. A full read (since ≤ 0) is the newest [cap], oldest first. */
    fun since(since: Long, cap: Int = 5000): List<SmsMessage> {
        if (since <= 0) return query(null, null, "_id DESC", cap).reversed()
        return query("_id > ?", arrayOf(since.toString()), "_id ASC", cap)
    }

    /**
     * Messages with id > [id], oldest first, at most [cap]; with [minDateMs] > 0 only those dated at or after it. The
     * window is part of the provider query, before the limit, so rows outside it never take a place in the result.
     */
    fun after(id: Long, cap: Int, minDateMs: Long = 0): List<SmsMessage> {
        val s = ProviderSelection.afterIdInWindow(id, minDateMs, "_id", "date")
        return query(s.sql, s.argsOrNull(), "_id ASC", cap)
    }

    /** Ids of unread incoming messages, newest first; null when the provider cannot be read. */
    fun unreadIds(cap: Int = 3000): List<Long>? = ids("read = 0 AND type = ${Telephony.Sms.MESSAGE_TYPE_INBOX}", null,
        "_id DESC", cap)

    /** Every SMS id on the phone, ascending (for the companion's id reconciliation); null when unreadable. */
    fun allIds(): List<Long>? = ids(null, null, "_id ASC", Int.MAX_VALUE)

    fun idsInThread(threadId: Long): List<Long> = ids("thread_id = ?", arrayOf(threadId.toString()), "_id ASC",
        Int.MAX_VALUE) ?: emptyList()

    fun existing(ids: List<Long>): List<Long> = ids.chunked(200).flatMap { chunk ->
        this.ids("_id IN (${chunk.joinToString(",")})", null, "_id ASC", Int.MAX_VALUE) ?: emptyList()
    }

    private fun query(sel: String?, args: Array<String>?, order: String, limit: Int): List<SmsMessage> {
        val out = ArrayList<SmsMessage>()
        try {
            // The SMS provider honours a LIMIT in the sort order (the original's device-tested form); the loop also caps.
            resolver.query(uri, cols, sel, args, "$order LIMIT $limit")?.use { c ->
                val iSub = c.getColumnIndex("sub_id")
                while (out.size < limit && c.moveToNext()) {
                    out += SmsMessage(
                        providerId = c.getLong(0), threadId = c.getLong(1), address = c.getString(2) ?: "",
                        body = c.getString(3) ?: "", dateMillis = c.getLong(4), box = SmsBox.of(c.getInt(5)),
                        read = c.getInt(6) != 0, subscriptionId = if (iSub >= 0 && !c.isNull(iSub)) c.getInt(iSub) else null,
                    )
                }
            }
        } catch (e: SecurityException) {
            log.event(TelEvent.PROVIDER_REFUSED, LogField.flag("sms", true))
        }
        return out
    }

    private fun ids(sel: String?, args: Array<String>?, order: String, limit: Int): List<Long>? = try {
        val o = if (limit == Int.MAX_VALUE) order else "$order LIMIT $limit"
        resolver.query(uri, arrayOf("_id"), sel, args, o)?.use { c ->
            buildList { while (size < limit && c.moveToNext()) add(c.getLong(0)) }
        }
    } catch (e: SecurityException) {
        log.event(TelEvent.PROVIDER_REFUSED, LogField.flag("sms", true))
        null
    }
}

/**
 * Reports new provider rows once each, in id order (the original's observer and poll). The cursor (highest id
 * already reported) is persisted, so a restart neither repeats nor skips; on the very first start the existing
 * history is not reported as new (history sync is a separate, paged request).
 *
 * Pairing boundary (PRIVACY_DATA_MAP RG18): at Unpair and when a new pairing is first authorized, [rebase] moves the
 * cursor to the provider's newest row and stores the boundary's time as the *floor*, so SMS received while no pairing
 * (or another pairing) existed never reach the new pairing as reported rows. Within one pairing the cursor is left
 * alone: rows missed while no session ran (out of range, link drop, restart) are reported at the next [poll].
 *
 * A cursor above 0 comes from a provider read that returned a row, so rows above it arrived later. A cursor of 0 or
 * unknown is not trusted that way: 0 is an empty provider, or a read the system answered with an empty result although
 * rows exist (READ_SMS granted but its app op ignored: no exception, an empty cursor); unknown is a read that failed.
 * While the cursor is not above 0, the first poll that reads a row decides every row up to the provider's newest one
 * then: it reports only those dated at or after the floor (the provider dates a received SMS when it arrives) and not
 * after its own time plus [FUTURE_DATE_TOLERANCE_MS] (an SMS that arrived before this poll is not dated later; history
 * dated ahead, by a wall clock that ran fast or a network timestamp, is), and the cursor becomes that newest row. So
 * history dated before the floor, or after that poll's time plus the tolerance, is not replayed, also not a row of it
 * inserted after one dated ahead, and an SMS that arrives after the boundary is still reported once the provider can
 * be read. Two exceptions (PRIVACY_DATA_MAP RG18 residuals (a) and (b)): history dated between the floor and that
 * poll's time plus the tolerance is reported; and when 200 ([CAP]) or more rows up to that newest one are dated at or
 * after the floor, the poll decides only the rows up to the 200th of them by id and the cursor becomes that row, so
 * the rows after it come by id at the next poll, whatever their date. With no floor stored (a first start) the floor
 * is the time of the first poll.
 */
class SmsObserver(
    private val reader: SmsProviderReader,
    private val resolver: ContentResolver,
    private val store: KeyValueStore,
    private val log: TelephonyLog,
    /** Wall clock in ms, compared with the provider's `date` (the receive time of a received SMS). */
    private val wallMs: () -> Long = System::currentTimeMillis,
) {
    private var observer: ContentObserver? = null

    @Volatile
    var onNew: ((SmsMessage) -> Unit)? = null

    private var cursor: Long
        get() = store.getLong(KEY_CURSOR, UNKNOWN)
        set(v) = store.putLong(KEY_CURSOR, v)

    /** The last boundary's wall time; stored now when there is none (the rows there now are history). */
    private fun floor(): Long = store.getLong(KEY_FLOOR, 0).takeIf { it > 0 }
        ?: wallMs().coerceAtLeast(1).also { store.putLong(KEY_FLOOR, it) }

    fun start(handler: Handler = Handler(Looper.getMainLooper())) {
        if (observer != null) return
        val o = object : ContentObserver(handler) {
            override fun onChange(selfChange: Boolean) {
                runCatching { poll() }
            }
        }
        observer = o
        runCatching { resolver.registerContentObserver("content://sms".toUri(), true, o) }
    }

    fun stop() {
        observer?.let { runCatching { resolver.unregisterContentObserver(it) } }
        observer = null
    }

    /**
     * Reports rows above the cursor (called by the observer and by the SMS_RECEIVED nudge). Without a consumer
     * ([onNew] null, e.g. a process woken by SMS_RECEIVED before the link is up) the cursor does not move, so nothing
     * is marked as reported that nobody received.
     */
    @Synchronized
    fun poll(): Int {
        val sink = onNew ?: return 0
        val c = cursor
        if (c <= 0) return pollByFloor(sink) // no trusted cursor: by the floor
        // Strictly above the cursor (the original's `coerceAtLeast(1)` skipped id 1).
        val news = reader.after(c, CAP)
        for (m in news) {
            sink(m)
            if (m.providerId > cursor) cursor = m.providerId
        }
        if (news.isNotEmpty()) log.event(TelEvent.SMS_OBSERVED, LogField.num("count", news.size.toLong()))
        return news.size
    }

    /**
     * [poll] with a cursor of 0 or unknown (see the class): nothing moves until a read returns a row. The newest id is
     * read first, so a row inserted after it is left to the next poll (by id) instead of being passed unread.
     */
    private fun pollByFloor(sink: (SmsMessage) -> Unit): Int {
        val floor = floor()
        val newest = reader.newestId() ?: return 0 // unreadable now
        if (newest <= 0) return 0 // empty, or a soft-denied read: still untrusted
        val until = wallMs() + FUTURE_DATE_TOLERANCE_MS
        val window = reader.after(0, CAP, minDateMs = floor).filter { it.providerId <= newest }
        val news = window.filter { it.dateMillis <= until }
        for (m in news) sink(m)
        // Every row up to the newest is decided now (reported, or history by its date); CAP rows or more dated at or after
        // the floor: the rows after the last one read come by id, whatever their date (RG18 residual (b)).
        cursor = if (window.size >= CAP && window.last().providerId < newest) window.last().providerId else newest
        if (news.isNotEmpty()) log.event(TelEvent.SMS_OBSERVED, LogField.num("count", news.size.toLong()))
        return news.size
    }

    /**
     * A pairing boundary (Unpair; the first authorized session of a new pairing): every row in the provider now counts
     * as reported, so it is never reported later (a new pairing reads that history with the cursor sync, which lists
     * without notifying). The cursor becomes the provider's newest row, or unknown when the provider cannot be read
     * now, and the floor becomes now, in one write. Synchronized with [poll]: a poll running now ends before the cursor
     * moves, and the next one starts from it.
     */
    @Synchronized
    fun rebase() {
        val newest = reader.newestId()
        store.putLongs(mapOf(KEY_CURSOR to (newest ?: UNKNOWN), KEY_FLOOR to wallMs().coerceAtLeast(1)))
        log.event(TelEvent.SMS_CURSOR, LogField.flag("rebased", true), LogField.flag("unknown", newest == null))
    }

    companion object {
        const val KEY_CURSOR = "telephony_sms_cursor"
        /** The wall time (ms) of the last pairing boundary, or of the first poll when no boundary ran yet. */
        const val KEY_FLOOR = "telephony_sms_floor"
        private const val UNKNOWN = -1L
        /** Rows reported per poll; the rest come with the next provider change. */
        private const val CAP = 200
        /**
         * While the cursor is not trusted, rows dated more than this after the poll's own time are history, not SMS that
         * arrived since the boundary (the provider dates a received SMS by this phone's clock when it arrives).
         */
        const val FUTURE_DATE_TOLERANCE_MS = 120_000L
    }
}

/** The result of a provider write. */
sealed interface SmsWriteResult {
    data class Done(val changed: List<Long>) : SmsWriteResult
    data class Refused(val refusal: Refusal) : SmsWriteResult
    /** The provider refused the write although the role is held. */
    data object ProviderRefused : SmsWriteResult
}

/**
 * Mark-read and delete. Android lets only the default SMS app write the provider; the original got around that with
 * a WRITE_SMS app-op granted over adb, which is FORBIDDEN here (comparison section 3). Without the role every write
 * is refused with ROLE_NOT_HELD and the provider is not touched (spec §17 "Do not alter the Android system SMS
 * database unless ... permitted by the chosen role").
 */
class SmsWriter(
    private val resolver: ContentResolver,
    private val reader: SmsProviderReader,
    private val access: AccessStatus,
    private val log: TelephonyLog,
) {
    private val uri: Uri = Telephony.Sms.CONTENT_URI

    private fun gate(): Refusal? = when {
        !access.holds(TelephonyRole.SMS) -> Refusal.ROLE_NOT_HELD
        !access.granted(TelephonyPermission.READ_SMS) -> Refusal.PERMISSION_MISSING
        else -> null
    }

    /** Marks the incoming messages of [threadId] up to id [upTo] as read and seen. */
    fun markRead(threadId: Long, upTo: Long): SmsWriteResult {
        gate()?.let { return SmsWriteResult.Refused(it) }
        return try {
            val sel = "thread_id = ? AND _id <= ? AND read = 0 AND type = ${Telephony.Sms.MESSAGE_TYPE_INBOX}"
            val args = arrayOf(threadId.toString(), upTo.toString())
            val ids = resolver.query(uri, arrayOf("_id"), sel, args, null)?.use { c ->
                buildList { while (c.moveToNext()) add(c.getLong(0)) }
            } ?: emptyList()
            val v = ContentValues().apply { put("read", 1); put("seen", 1) }
            resolver.update(uri, v, sel, args)
            log.event(TelEvent.SMS_WRITE, LogField.num("read", ids.size.toLong()))
            SmsWriteResult.Done(ids)
        } catch (e: RuntimeException) {
            log.event(TelEvent.PROVIDER_REFUSED, LogField.flag("smsWrite", true))
            SmsWriteResult.ProviderRefused
        }
    }

    /** Deletes messages by id, or a whole conversation (SMS and MMS) when [threadId] is set. Returns the ids now gone. */
    fun delete(ids: List<Long>, threadId: Long?): SmsWriteResult {
        gate()?.let { return SmsWriteResult.Refused(it) }
        val targets = if (threadId != null) reader.idsInThread(threadId) else ids
        if (targets.isEmpty()) return SmsWriteResult.Done(emptyList())
        return try {
            if (threadId != null) {
                val n = resolver.delete("content://mms-sms/conversations/$threadId".toUri(), null, null)
                if (n <= 0) resolver.delete(uri, "thread_id = ?", arrayOf(threadId.toString()))
            } else {
                for (chunk in targets.chunked(200)) resolver.delete(uri, "_id IN (${chunk.joinToString(",")})", null)
            }
            val left = reader.existing(targets).toSet()
            log.event(TelEvent.SMS_WRITE, LogField.num("deleted", (targets.size - left.size).toLong()))
            if (left.size == targets.size) SmsWriteResult.ProviderRefused else SmsWriteResult.Done(targets - left)
        } catch (e: RuntimeException) {
            log.event(TelEvent.PROVIDER_REFUSED, LogField.flag("smsWrite", true))
            SmsWriteResult.ProviderRefused
        }
    }
}
