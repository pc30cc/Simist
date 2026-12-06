package com.example.simcompanion.gateway.telephony.common

import android.Manifest
import android.app.role.RoleManager
import android.content.Context
import android.content.SharedPreferences
import android.content.pm.PackageManager
import androidx.core.content.edit

/** The Android roles the telephony layer cares about. */
enum class TelephonyRole(val androidName: String) {
    DIALER(RoleManager.ROLE_DIALER),
    SMS(RoleManager.ROLE_SMS),
    CALL_SCREENING(RoleManager.ROLE_CALL_SCREENING),
}

/**
 * The runtime permissions the telephony layer declares (AndroidManifest.xml; reasons in docs/workstreams/WS-T.md).
 * Each one is checked at execution time, not only when a command was queued (spec §23 controls).
 */
enum class TelephonyPermission(val androidName: String) {
    READ_SMS(Manifest.permission.READ_SMS),
    RECEIVE_SMS(Manifest.permission.RECEIVE_SMS),
    SEND_SMS(Manifest.permission.SEND_SMS),
    READ_CONTACTS(Manifest.permission.READ_CONTACTS),
    READ_CALL_LOG(Manifest.permission.READ_CALL_LOG),
    READ_PHONE_STATE(Manifest.permission.READ_PHONE_STATE),
    CALL_PHONE(Manifest.permission.CALL_PHONE),
    POST_NOTIFICATIONS(Manifest.permission.POST_NOTIFICATIONS),
}

/** Roles held and permissions granted, read fresh on every call (both can be revoked at any time). */
interface AccessStatus {
    fun holds(role: TelephonyRole): Boolean
    fun granted(permission: TelephonyPermission): Boolean
}

class AndroidAccessStatus(private val context: Context) : AccessStatus {
    override fun holds(role: TelephonyRole): Boolean = runCatching {
        val rm = context.getSystemService(RoleManager::class.java)
        rm != null && rm.isRoleAvailable(role.androidName) && rm.isRoleHeld(role.androidName)
    }.getOrDefault(false)

    override fun granted(permission: TelephonyPermission): Boolean =
        context.checkSelfPermission(permission.androidName) == PackageManager.PERMISSION_GRANTED
}

/** Small persistent settings (the SMS observer's cursor, the app's own block list, the command router's epoch data). */
interface KeyValueStore {
    fun getLong(key: String, default: Long): Long
    fun putLong(key: String, value: Long)

    /**
     * Several values in one write, on disk when this returns: a process that ends meanwhile keeps all of them or none, and
     * one that ends just after keeps them, whatever else is waiting to be written (SharedPreferences: one edit, committed).
     * The SMS observer's pairing boundary (RG18) must be stored before the new epoch that a later write stores.
     */
    fun putLongs(values: Map<String, Long>) = values.forEach { (k, v) -> putLong(k, v) }
    fun getStrings(key: String): Set<String>
    fun putStrings(key: String, value: Set<String>)

    /** The stored keys that start with [prefix] (key names only; the values are not read). */
    fun keys(prefix: String): Set<String>
    fun remove(key: String)
}

/** SharedPreferences; the app's data-extraction rules keep it out of backups and device transfers. */
class PrefsKeyValueStore(private val prefs: SharedPreferences) : KeyValueStore {
    override fun getLong(key: String, default: Long): Long = prefs.getLong(key, default)
    override fun putLong(key: String, value: Long) = prefs.edit { putLong(key, value) }
    // commit, not apply: an apply()'s write can be skipped for a newer edit of the same file, which is queued behind a
    // write of another file (the epoch's `commands`) and may never reach the disk if the process ends meanwhile.
    override fun putLongs(values: Map<String, Long>) = prefs.edit(commit = true) { values.forEach { (k, v) -> putLong(k, v) } }
    override fun getStrings(key: String): Set<String> = prefs.getStringSet(key, emptySet())?.toSet() ?: emptySet()
    override fun putStrings(key: String, value: Set<String>) = prefs.edit { putStringSet(key, value.toSet()) }
    override fun keys(prefix: String): Set<String> = prefs.all.keys.filterTo(HashSet()) { it.startsWith(prefix) }
    override fun remove(key: String) = prefs.edit { remove(key) }
}
