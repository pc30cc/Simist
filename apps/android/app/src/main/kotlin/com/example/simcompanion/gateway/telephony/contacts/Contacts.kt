// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/app/src/main/java/app/twotell/data/ContactsRepo.kt
// and android/app/src/main/java/app/twotell/data/PhoneLabels.kt
package com.example.simcompanion.gateway.telephony.contacts

import android.content.ContentResolver
import android.database.ContentObserver
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.ContactsContract
import android.provider.ContactsContract.CommonDataKinds.Phone
import android.provider.ContactsContract.Data
import android.provider.ContactsContract.RawContacts
import com.example.simcompanion.gateway.telephony.common.LogField
import com.example.simcompanion.gateway.telephony.common.TelEvent
import com.example.simcompanion.gateway.telephony.common.TelephonyLog
import com.example.simcompanion.gateway.telephony.common.numberKey
import java.io.File
import java.security.MessageDigest
import java.security.SecureRandom

/** A phone number's kind as the wire carries it; a custom kind keeps its label. */
enum class PhoneKind { MOBILE, HOME, WORK, MAIN, OTHER }

data class ContactPhone(val number: String, val kind: PhoneKind, val label: String?)

/**
 * One contact (aggregate) with its phone numbers. Names and numbers are user content: never logged.
 * - [stableId]: the opaque id of [ContactIds] (32 hex characters, 16 bytes on the wire), the same across syncs and
 *   re-aggregation within one pairing as long as Android's lookup key stays the same; empty when the contact has no
 *   lookup key. Two aggregates can share a lookup key: the router sends it for the lowest [contactId] only.
 * - [revision]: changes whenever the contact changes ([ContactIds.revision]); 0 = not known.
 */
data class ContactRecord(
    val contactId: Long,
    val displayName: String,
    val phones: List<ContactPhone>,
    val starred: Boolean,
    val stableId: String = "",
    val revision: Long = 0,
)

/** Android's phone type codes to [PhoneKind] (the original's `PhoneLabels.typeName`). */
object PhoneLabels {
    fun kindOf(type: Int): PhoneKind = when (type) {
        Phone.TYPE_MOBILE -> PhoneKind.MOBILE
        Phone.TYPE_HOME -> PhoneKind.HOME
        Phone.TYPE_WORK, Phone.TYPE_WORK_MOBILE -> PhoneKind.WORK
        Phone.TYPE_MAIN -> PhoneKind.MAIN
        else -> PhoneKind.OTHER
    }

    /** The label of a custom kind; null for the standard kinds. */
    fun labelOf(type: Int, label: String?): String? = label?.takeIf { type == Phone.TYPE_CUSTOM && it.isNotBlank() }
}

/**
 * The gateway-local salt of [ContactIds]: 32 random bytes in `no_backup/telephony/contact-id-salt.bin` (no backup, no
 * device transfer). It protects nothing and authenticates nothing (not key material); it only makes the wire id
 * unlinkable to Android's lookup key and to the ids of an earlier pairing. Unpair deletes it ([forget]), so the next
 * pairing gets other ids. A salt that cannot be stored is kept in memory: the ids then change at the next process
 * start (the iPhone sees the contacts replaced, never mixed up).
 */
class ContactIdSalt(private val file: File, private val random: SecureRandom = SecureRandom()) {
    private var cached: ByteArray? = null

    @Synchronized
    fun get(): ByteArray {
        cached?.let { return it }
        val stored = runCatching { file.takeIf { it.exists() }?.readBytes() }.getOrNull()?.takeIf { it.size == BYTES }
        val salt = stored ?: ByteArray(BYTES).also(random::nextBytes).also { s ->
            runCatching {
                file.parentFile?.mkdirs()
                val tmp = File(file.path + ".tmp")
                tmp.writeBytes(s)
                if (!tmp.renameTo(file)) tmp.delete()
            }
        }
        cached = salt
        return salt
    }

    /** Unpair: the salt goes, so ids of the next pairing are not linkable to this one's. */
    @Synchronized
    fun forget() {
        cached = null
        runCatching { file.delete() }
        runCatching { File(file.path + ".tmp").delete() }
    }

    companion object {
        const val BYTES = 32
        const val FILE_NAME = "contact-id-salt.bin"
    }
}

/**
 * The opaque contact values on the wire, keyed with the gateway's salt and the pairing's authorization epoch
 * (MESSAGES.md §5.3 "Contacts: identity, revision and changes", §8):
 * - `Contact.stable_id` = the first 16 bytes of SHA-256(`"sc-contact-id-v2"`, 0x00, salt, UTF-8 epoch, 0x00, UTF-8
 *   lookup key). Android documents `LOOKUP_KEY` as the way to find a contact again after its row id changed by a sync
 *   or an aggregation; the raw key carries account and source ids, so it never leaves the gateway. That is the gain:
 *   `Contact.id` (the aggregate's row id) is sent as well and is the same across pairings.
 * - `Contact.revision` = 63 bits of SHA-256(`"sc-contact-rev-v1"`, 0x00, salt, UTF-8 epoch, 0x00, each raw contact's
 *   `_ID:VERSION;` by row id), never 0 for a contact with a raw contact.
 * The epoch is in the hash so a salt that a read racing Unpair wrote again after [ContactIdSalt.forget] still gives a
 * later pairing other values (the next Unpair, or a start with no pairing, deletes that salt).
 */
class ContactIds(private val salt: () -> ByteArray) {
    fun of(lookupKey: String?, epoch: String): String {
        if (lookupKey.isNullOrEmpty()) return ""
        val md = keyed(ID_DOMAIN, epoch)
        md.update(lookupKey.toByteArray(Charsets.UTF_8))
        return md.digest().copyOf(BYTES).joinToString("") { "%02x".format(it) }
    }

    /**
     * A contact's revision (`Contact.revision`) from its raw contacts' row ids and versions (Android: VERSION is
     * "updated whenever this row or its related data changes"), so it changes with an edit and with a join or split;
     * 63 bits, never 0 (0 = not known). Chosen over CONTACT_LAST_UPDATED_TIMESTAMP so that no edit time leaves the
     * gateway and a clock set back cannot repeat an earlier value. Opaque: compare, never order.
     */
    fun revision(raws: List<Pair<Long, Long>>, epoch: String): Long {
        if (raws.isEmpty()) return 0
        val md = keyed(REVISION_DOMAIN, epoch)
        for ((raw, version) in raws.sortedBy { it.first }) md.update("$raw:$version;".toByteArray())
        val d = md.digest()
        var v = 0L
        for (i in 0 until 8) v = (v shl 8) or (d[i].toLong() and 0xff)
        return (v and Long.MAX_VALUE).takeIf { it != 0L } ?: 1L
    }

    private fun keyed(domain: ByteArray, epoch: String): MessageDigest = MessageDigest.getInstance("SHA-256").apply {
        update(domain)
        update(0) // ends the domain tag
        update(salt())
        update(epoch.toByteArray(Charsets.UTF_8))
        update(0) // ends the epoch
    }

    companion object {
        const val BYTES = 16
        private val ID_DOMAIN = "sc-contact-id-v2".toByteArray(Charsets.US_ASCII)
        private val REVISION_DOMAIN = "sc-contact-rev-v1".toByteArray(Charsets.US_ASCII)
    }
}

/**
 * Reads the Android address book (READ_CONTACTS). Read-only (spec §18 "Read-only synchronization is the initial
 * scope ... Never write into either native address book without separate user intent"): the original's add, edit,
 * star and test-contact deletion are not taken. Photos and e-mail addresses are not read (least data).
 */
class ContactsReader(
    private val resolver: ContentResolver,
    private val log: TelephonyLog,
    private val ids: ContactIds,
    /** Registers the provider observer; throws when refused (no READ_CONTACTS). Replaced in tests only. */
    private val register: (ContentObserver) -> Unit = { resolver.registerContentObserver(ContactsContract.AUTHORITY_URI, true, it) },
) {
    private var observer: ContentObserver? = null

    /** Every raw contact that is not deleted: (aggregate id, raw id, version), by raw id; null when unreadable. */
    private fun rawContacts(): List<Triple<Long, Long, Long>>? = try {
        resolver.query(RawContacts.CONTENT_URI, arrayOf(RawContacts.CONTACT_ID, RawContacts._ID, RawContacts.VERSION),
            "${RawContacts.DELETED} = 0", null, RawContacts._ID)?.use { c ->
            buildList { while (c.moveToNext()) add(Triple(c.getLong(0), c.getLong(1), c.getLong(2))) }
        }
    } catch (e: SecurityException) {
        log.event(TelEvent.PROVIDER_REFUSED, LogField.flag("contacts", true))
        null
    }

    /**
     * A version of the whole address book: changes whenever any raw contact changes, is added or removed, or moves to
     * another aggregate (a join or split). Empty when the provider cannot be read.
     */
    fun version(): String {
        val raws = rawContacts() ?: return ""
        val md = MessageDigest.getInstance("SHA-256")
        for ((contact, raw, version) in raws) md.update("$contact:$raw:$version;".toByteArray())
        return md.digest().joinToString("") { "%02x".format(it) }.take(16)
    }

    /**
     * Every contact with at least one phone number, by display name, its ids and revisions keyed for the pairing's
     * [epoch]; null when the provider refuses the read (so a refused read is never taken for an empty address book).
     */
    fun all(epoch: String): List<ContactRecord>? {
        class Builder(val id: Long, val name: String, val starred: Boolean, val lookup: String?) {
            val phones = ArrayList<ContactPhone>()
        }
        val byId = LinkedHashMap<Long, Builder>()
        try {
            resolver.query(Data.CONTENT_URI,
                arrayOf(Data.CONTACT_ID, Data.DISPLAY_NAME_PRIMARY, Data.DATA1, Data.DATA2, Data.DATA3, Data.STARRED,
                    Data.LOOKUP_KEY),
                "${Data.MIMETYPE} = ?", arrayOf(Phone.CONTENT_ITEM_TYPE),
                "${Data.DISPLAY_NAME_PRIMARY} COLLATE LOCALIZED ASC")?.use { c ->
                while (c.moveToNext()) {
                    val id = c.getLong(0)
                    val b = byId.getOrPut(id) { Builder(id, c.getString(1) ?: "", c.getInt(5) != 0, c.getString(6)) }
                    val n = c.getString(2) ?: continue
                    // One entry per number however it is written.
                    val k = numberKey(n)
                    if (b.phones.none { it.number == n || (k.isNotEmpty() && numberKey(it.number) == k) }) {
                        val type = c.getInt(3)
                        b.phones += ContactPhone(n, PhoneLabels.kindOf(type), PhoneLabels.labelOf(type, c.getString(4)))
                    }
                }
            } ?: return null
        } catch (e: SecurityException) {
            log.event(TelEvent.PROVIDER_REFUSED, LogField.flag("contacts", true))
            return null
        }
        val revisions = rawContacts()?.groupBy({ it.first }, { it.second to it.third }) ?: return null
        return byId.values.map {
            ContactRecord(it.id, it.name, it.phones, it.starred, ids.of(it.lookup, epoch), ids.revision(revisions[it.id].orEmpty(), epoch))
        }
    }

    /** The display name for [number], or null (no match, no permission). */
    fun nameFor(number: String): String? = try {
        val uri = Uri.withAppendedPath(ContactsContract.PhoneLookup.CONTENT_FILTER_URI, Uri.encode(number))
        resolver.query(uri, arrayOf(ContactsContract.PhoneLookup.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        }
    } catch (e: RuntimeException) {
        null
    }

    /**
     * Calls [onChange] (on [handler]'s thread) whenever the contacts provider reports a change anywhere under its
     * authority. The provider reports much that is not a contact edit; the command router debounces these calls and
     * compares [version] before it tells the iPhone (`dataset_changed`, MESSAGES.md §5.3).
     */
    @Synchronized
    fun observe(onChange: () -> Unit, handler: Handler = Handler(Looper.getMainLooper())): Boolean {
        if (observer != null) return true
        val o = object : ContentObserver(handler) {
            override fun onChange(selfChange: Boolean) = onChange()
        }
        // Kept only once registered: a refused registration (no READ_CONTACTS yet) is tried again by the next call.
        if (runCatching { register(o) }.isFailure) return false
        observer = o
        return true
    }

    /** Whether the observer is registered. */
    val observing: Boolean @Synchronized get() = observer != null

    @Synchronized
    fun stop() {
        observer?.let { runCatching { resolver.unregisterContentObserver(it) } }
        observer = null
    }
}
