// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/app/src/main/java/app/twotell/data/Lists.kt
// and android/app/src/main/java/app/twotell/telecom/Blocking.kt
package com.example.simcompanion.gateway.telephony.calls

import android.content.ContentValues
import android.content.Context
import android.provider.BlockedNumberContract
import android.provider.BlockedNumberContract.BlockedNumbers
import com.example.simcompanion.gateway.telephony.common.KeyValueStore
import com.example.simcompanion.gateway.telephony.common.LogField
import com.example.simcompanion.gateway.telephony.common.TelEvent
import com.example.simcompanion.gateway.telephony.common.TelephonyLog
import com.example.simcompanion.gateway.telephony.common.numberKey

/** Android's own block list, writable only by the default phone or SMS app. */
interface SystemBlockedNumbers {
    /** Whether the list can be read and written by this app now. */
    fun available(): Boolean
    fun all(): List<String>
    fun isBlocked(number: String): Boolean
    fun add(number: String)
    /** Removes every entry that is [number] in another notation. */
    fun remove(number: String)
}

/** Where a block was recorded. */
enum class BlockStore { SYSTEM, APP_ONLY }

/**
 * Blocked numbers (the original's `Lists`, without muted conversations and without org.json). The system list is
 * used when this app may write it (as default phone app): the system then refuses those calls and texts itself.
 * The app's own copy mirrors it, so blocking still works if the role is lost later, and is checked in every case.
 */
class BlockList(
    private val system: SystemBlockedNumbers,
    private val store: KeyValueStore,
    private val log: TelephonyLog,
) {
    fun blocked(): List<String> {
        val out = LinkedHashMap<String, String>()
        if (system.available()) runCatching { system.all() }.getOrDefault(emptyList())
            .filter { it.isNotBlank() }.forEach { out.putIfAbsent(keyOf(it), it) }
        own().forEach { out.putIfAbsent(keyOf(it), it) }
        return out.values.toList()
    }

    fun isBlocked(number: String?): Boolean {
        if (number.isNullOrBlank()) return false
        val key = keyOf(number)
        if (own().any { keyOf(it) == key }) return true
        return runCatching { system.available() && system.isBlocked(number) }.getOrDefault(false)
    }

    /** Blocks or unblocks [number]; returns where it was recorded, or null for an empty number. */
    fun setBlocked(number: String, on: Boolean): BlockStore? {
        val key = keyOf(number)
        if (number.isBlank()) return null
        var where = BlockStore.APP_ONLY
        if (system.available()) {
            val ok = runCatching { if (on) { if (!system.isBlocked(number)) system.add(number) } else system.remove(number) }
            if (ok.isSuccess) where = BlockStore.SYSTEM
            else log.event(TelEvent.PROVIDER_REFUSED, LogField.enum("store", BlockStore.SYSTEM))
        }
        val own = own().filter { keyOf(it) != key }.toMutableSet()
        if (on) own += number
        store.putStrings(KEY, own)
        log.event(TelEvent.BLOCK_LIST, LogField.flag("on", on), LogField.enum("store", where))
        return where
    }

    private fun own(): Set<String> = store.getStrings(KEY)

    /** Number key for matching; alphanumeric senders match only exactly. */
    private fun keyOf(n: String): String = numberKey(n).ifEmpty { "=" + n.trim().lowercase() }

    companion object {
        const val KEY = "telephony_blocked"
    }
}

/** What the call-screening service answers for an incoming call. */
data class ScreeningDecision(val reject: Boolean) {
    companion object {
        /** Only incoming calls are screened; a blocked one is rejected without ringing, but still logged in the call log. */
        fun of(incoming: Boolean, blocked: Boolean) = ScreeningDecision(reject = incoming && blocked)
    }
}

class AndroidSystemBlockedNumbers(private val context: Context) : SystemBlockedNumbers {
    private val cr get() = context.contentResolver

    override fun available(): Boolean = runCatching {
        BlockedNumberContract.canCurrentUserBlockNumbers(context) &&
            cr.query(BlockedNumbers.CONTENT_URI, arrayOf(BlockedNumbers.COLUMN_ID), null, null, null)?.use { true } == true
    }.getOrDefault(false)

    override fun all(): List<String> =
        cr.query(BlockedNumbers.CONTENT_URI, arrayOf(BlockedNumbers.COLUMN_ORIGINAL_NUMBER), null, null, null)?.use { c ->
            buildList { while (c.moveToNext()) c.getString(0)?.let(::add) }
        } ?: emptyList()

    override fun isBlocked(number: String): Boolean = BlockedNumberContract.isBlocked(context, number)

    override fun add(number: String) {
        cr.insert(BlockedNumbers.CONTENT_URI, ContentValues().apply { put(BlockedNumbers.COLUMN_ORIGINAL_NUMBER, number) })
    }

    override fun remove(number: String) {
        val key = numberKey(number)
        cr.query(BlockedNumbers.CONTENT_URI, arrayOf(BlockedNumbers.COLUMN_ID, BlockedNumbers.COLUMN_ORIGINAL_NUMBER),
            null, null, null)?.use { c ->
            while (c.moveToNext()) {
                val n = c.getString(1) ?: continue
                if (n == number || (key.isNotEmpty() && numberKey(n) == key)) {
                    cr.delete(BlockedNumbers.CONTENT_URI, "${BlockedNumbers.COLUMN_ID} = ?", arrayOf(c.getLong(0).toString()))
                }
            }
        }
    }
}
