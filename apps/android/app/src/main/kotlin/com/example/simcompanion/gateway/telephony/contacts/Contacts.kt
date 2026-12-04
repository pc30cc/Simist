// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/app/src/main/java/app/twotell/data/ContactsRepo.kt
// and android/app/src/main/java/app/twotell/data/PhoneLabels.kt
package com.example.simcompanion.gateway.telephony.contacts

import android.content.ContentResolver
import android.net.Uri
import android.provider.ContactsContract
import android.provider.ContactsContract.CommonDataKinds.Phone
import android.provider.ContactsContract.Data
import android.provider.ContactsContract.RawContacts
import com.example.simcompanion.gateway.telephony.common.LogField
import com.example.simcompanion.gateway.telephony.common.TelEvent
import com.example.simcompanion.gateway.telephony.common.TelephonyLog
import com.example.simcompanion.gateway.telephony.common.numberKey
import java.security.MessageDigest

/** A phone number's kind as the wire carries it; a custom kind keeps its label. */
enum class PhoneKind { MOBILE, HOME, WORK, MAIN, OTHER }

data class ContactPhone(val number: String, val kind: PhoneKind, val label: String?)

/** One contact (aggregate) with its phone numbers. Names and numbers are user content: never logged. */
data class ContactRecord(val contactId: Long, val displayName: String, val phones: List<ContactPhone>, val starred: Boolean)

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
 * Reads the Android address book (READ_CONTACTS). Read-only (spec §18 "Read-only synchronization is the initial
 * scope ... Never write into either native address book without separate user intent"): the original's add, edit,
 * star and test-contact deletion are not taken. Photos and e-mail addresses are not read (least data).
 */
class ContactsReader(private val resolver: ContentResolver, private val log: TelephonyLog) {
    /**
     * A version of the whole address book: changes whenever any raw contact changes (hash of every id and version).
     * Empty when the provider cannot be read.
     */
    fun version(): String {
        val md = MessageDigest.getInstance("SHA-256")
        try {
            resolver.query(RawContacts.CONTENT_URI, arrayOf(RawContacts._ID, RawContacts.VERSION),
                "${RawContacts.DELETED} = 0", null, RawContacts._ID)?.use { c ->
                while (c.moveToNext()) md.update("${c.getLong(0)}:${c.getLong(1)};".toByteArray())
            } ?: return ""
        } catch (e: SecurityException) {
            log.event(TelEvent.PROVIDER_REFUSED, LogField.flag("contacts", true))
            return ""
        }
        return md.digest().joinToString("") { "%02x".format(it) }.take(16)
    }

    /** Every contact with at least one phone number, by display name. */
    fun all(): List<ContactRecord> {
        class Builder(val id: Long, val name: String, val starred: Boolean) { val phones = ArrayList<ContactPhone>() }
        val byId = LinkedHashMap<Long, Builder>()
        try {
            resolver.query(Data.CONTENT_URI,
                arrayOf(Data.CONTACT_ID, Data.DISPLAY_NAME_PRIMARY, Data.DATA1, Data.DATA2, Data.DATA3, Data.STARRED),
                "${Data.MIMETYPE} = ?", arrayOf(Phone.CONTENT_ITEM_TYPE),
                "${Data.DISPLAY_NAME_PRIMARY} COLLATE LOCALIZED ASC")?.use { c ->
                while (c.moveToNext()) {
                    val id = c.getLong(0)
                    val b = byId.getOrPut(id) { Builder(id, c.getString(1) ?: "", c.getInt(5) != 0) }
                    val n = c.getString(2) ?: continue
                    // One entry per number however it is written.
                    val k = numberKey(n)
                    if (b.phones.none { it.number == n || (k.isNotEmpty() && numberKey(it.number) == k) }) {
                        val type = c.getInt(3)
                        b.phones += ContactPhone(n, PhoneLabels.kindOf(type), PhoneLabels.labelOf(type, c.getString(4)))
                    }
                }
            }
        } catch (e: SecurityException) {
            log.event(TelEvent.PROVIDER_REFUSED, LogField.flag("contacts", true))
        }
        return byId.values.map { ContactRecord(it.id, it.name, it.phones, it.starred) }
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
}
