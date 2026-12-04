// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/app/src/main/java/app/twotell/data/DeviceRepo.kt
package com.example.simcompanion.gateway.telephony.device

import android.annotation.SuppressLint
import android.content.Context
import android.telecom.PhoneAccountHandle
import android.telecom.TelecomManager
import android.telephony.SubscriptionInfo
import android.telephony.SubscriptionManager
import android.telephony.TelephonyManager

/**
 * SIMs and calling accounts from SubscriptionManager and Telecom (READ_PHONE_STATE). Every read is fresh; a
 * SecurityException (permission revoked) reads as "no SIM", never as a crash.
 *
 * Changes from the original: minSdk 33, so `TelephonyManager.getSubscriptionId(PhoneAccountHandle)` always exists and
 * the ICCID matching of Android 8–10 is gone. ICCID, IMSI, IMEI and the line number are never read (spec §14 "SIM
 * mapping"; READ_PHONE_NUMBERS is not requested).
 */
class AndroidSimDirectory(private val context: Context) : SimDirectory {
    private val sm get() = context.getSystemService(SubscriptionManager::class.java)
    private val tm get() = context.getSystemService(TelephonyManager::class.java)
    private val telecom get() = context.getSystemService(TelecomManager::class.java)

    @SuppressLint("MissingPermission")
    fun activeSubscriptions(): List<SubscriptionInfo> =
        runCatching { sm?.activeSubscriptionInfoList ?: emptyList() }.getOrDefault(emptyList())

    override fun activeSubscriptionIds(): List<Int> = activeSubscriptions().map { it.subscriptionId }

    override fun defaultVoiceSubscriptionId(): Int? =
        SubscriptionManager.getDefaultVoiceSubscriptionId().takeIf { it != SubscriptionManager.INVALID_SUBSCRIPTION_ID }

    override fun defaultSmsSubscriptionId(): Int? =
        SubscriptionManager.getDefaultSmsSubscriptionId().takeIf { it != SubscriptionManager.INVALID_SUBSCRIPTION_ID }

    /** The calling account of subscription [sub], or null. */
    @SuppressLint("MissingPermission")
    fun accountFor(sub: Int): PhoneAccountHandle? = runCatching {
        telecom?.callCapablePhoneAccounts?.firstOrNull { h -> subFor(h) == sub }
    }.getOrNull()

    /** The subscription behind a calling account; null for another app's account or when unknown. */
    @SuppressLint("MissingPermission")
    fun subFor(handle: PhoneAccountHandle?): Int? = handle?.let { h ->
        runCatching { tm?.getSubscriptionId(h) }.getOrNull()?.takeIf { it != SubscriptionManager.INVALID_SUBSCRIPTION_ID }
    }

    /**
     * `CallLog.Calls.PHONE_ACCOUNT_ID` to a subscription: on current builds the account id of a SIM account; matched
     * against the call-capable accounts, else read as a subscription id when it is a small number (some builds).
     */
    @SuppressLint("MissingPermission")
    fun subForCallLogAccountId(id: String?): Int? {
        if (id.isNullOrBlank()) return null
        val viaAccount = runCatching { telecom?.callCapablePhoneAccounts?.firstOrNull { it.id == id } }.getOrNull()
        subFor(viaAccount)?.let { return it }
        return id.toIntOrNull()?.takeIf { it in 1 until 100_000 && it in activeSubscriptionIds() }
    }
}
