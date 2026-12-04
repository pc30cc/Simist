// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/app/src/main/java/app/twotell/data/DeviceRepo.kt
package com.example.simcompanion.gateway.telephony.device

import android.annotation.SuppressLint
import android.content.Context
import android.os.BatteryManager
import android.telephony.CellSignalStrength
import android.telephony.ServiceState
import android.telephony.SignalStrength
import android.telephony.SubscriptionManager
import android.telephony.TelephonyCallback
import android.telephony.TelephonyDisplayInfo
import android.telephony.TelephonyManager
import com.example.simcompanion.gateway.telephony.common.AccessStatus
import com.example.simcompanion.gateway.telephony.common.LogField
import com.example.simcompanion.gateway.telephony.common.TelEvent
import com.example.simcompanion.gateway.telephony.common.TelephonyLog
import com.example.simcompanion.gateway.telephony.common.TelephonyPermission
import com.example.simcompanion.gateway.telephony.common.TelephonyRole
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executor
import java.util.concurrent.Executors

/** Signal as the status bar shows it (`SignalStrength.getLevel`, 0–4, `CellSignalStrength` constants). */
enum class SignalBucket { NONE, POOR, MODERATE, GOOD, GREAT;
    companion object {
        fun of(level: Int?): SignalBucket? = when (level) {
            null -> null
            CellSignalStrength.SIGNAL_STRENGTH_NONE_OR_UNKNOWN -> NONE
            CellSignalStrength.SIGNAL_STRENGTH_POOR -> POOR
            CellSignalStrength.SIGNAL_STRENGTH_MODERATE -> MODERATE
            CellSignalStrength.SIGNAL_STRENGTH_GOOD -> GOOD
            else -> if (level > CellSignalStrength.SIGNAL_STRENGTH_GOOD) GREAT else NONE
        }
    }
}

/** Battery level in coarse buckets (no exact percentage leaves the gateway). */
enum class BatteryBucket { CRITICAL, LOW, MEDIUM, HIGH, FULL;
    companion object {
        fun of(percent: Int): BatteryBucket = when {
            percent <= 5 -> CRITICAL
            percent <= 20 -> LOW
            percent <= 60 -> MEDIUM
            percent < 95 -> HIGH
            else -> FULL
        }
    }
}

enum class ServiceBucket { IN_SERVICE, EMERGENCY_ONLY, NO_SERVICE, RADIO_OFF }

/** One active SIM, by subscription id (a local reference; no ICCID, IMSI or line number). */
data class SimStatus(
    val subscriptionId: Int,
    val slotIndex: Int,
    val displayName: String?,
    val carrierName: String?,
    /** Lowercase ISO 3166 country of the SIM, else of the network. */
    val countryIso: String?,
    val embedded: Boolean,
    val signal: SignalBucket?,
    val network: String?,
    val service: ServiceBucket?,
    val roaming: Boolean?,
)

data class DeviceStatus(
    val sims: List<SimStatus>,
    val defaultVoiceSubscriptionId: Int?,
    val defaultSmsSubscriptionId: Int?,
    val battery: BatteryBucket?,
    val charging: Boolean?,
    val rolesHeld: Set<TelephonyRole>,
    val permissionsGranted: Set<TelephonyPermission>,
)

/** The network label phones show (the original's `netLabel`): data technology plus display overrides. */
object NetworkLabels {
    @Suppress("DEPRECATION") // the CDMA/EVDO constants are deprecated but still reported on some networks
    fun of(type: Int, override: Int): String? = when (override) {
        TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_NR_NSA, TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_NR_ADVANCED -> "5G"
        TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_LTE_CA, TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_LTE_ADVANCED_PRO -> "LTE+"
        else -> when (type) {
            TelephonyManager.NETWORK_TYPE_NR -> "5G"
            TelephonyManager.NETWORK_TYPE_LTE, TelephonyManager.NETWORK_TYPE_IWLAN -> "LTE"
            TelephonyManager.NETWORK_TYPE_HSPAP -> "H+"
            TelephonyManager.NETWORK_TYPE_HSPA, TelephonyManager.NETWORK_TYPE_HSDPA, TelephonyManager.NETWORK_TYPE_HSUPA -> "H"
            TelephonyManager.NETWORK_TYPE_UMTS, TelephonyManager.NETWORK_TYPE_TD_SCDMA, TelephonyManager.NETWORK_TYPE_EVDO_0,
            TelephonyManager.NETWORK_TYPE_EVDO_A, TelephonyManager.NETWORK_TYPE_EVDO_B, TelephonyManager.NETWORK_TYPE_EHRPD -> "3G"
            TelephonyManager.NETWORK_TYPE_EDGE -> "E"
            TelephonyManager.NETWORK_TYPE_GPRS, TelephonyManager.NETWORK_TYPE_GSM, TelephonyManager.NETWORK_TYPE_CDMA,
            TelephonyManager.NETWORK_TYPE_1xRTT -> "2G"
            else -> null
        }
    }

    fun service(state: Int): ServiceBucket = when (state) {
        ServiceState.STATE_IN_SERVICE -> ServiceBucket.IN_SERVICE
        ServiceState.STATE_EMERGENCY_ONLY -> ServiceBucket.EMERGENCY_ONLY
        ServiceState.STATE_POWER_OFF -> ServiceBucket.RADIO_OFF
        else -> ServiceBucket.NO_SERVICE
    }
}

/**
 * SIMs, signal, battery and roles: the status the companion shows. Signal, network and service per SIM are pushed by
 * TelephonyCallback (API 31+; the original's PhoneStateListener branches for Android 8–11 are gone), re-registered
 * when the set of SIMs changes. Not taken from the original: the device name, Wi-Fi, the audio helper state and the
 * Wireless-debugging flag (`adb_wifi_enabled`): FORBIDDEN or not needed.
 */
class AndroidDeviceStatus(
    private val context: Context,
    private val sims: AndroidSimDirectory,
    private val access: AccessStatus,
    private val log: TelephonyLog,
) {
    private class Radio(@Volatile var level: Int? = null, @Volatile var net: String? = null,
                        @Volatile var service: ServiceBucket? = null, @Volatile var roaming: Boolean? = null)

    private val radios = ConcurrentHashMap<Int, Radio>()
    private val callbacks = ConcurrentHashMap<Int, Pair<TelephonyManager, TelephonyCallback>>()
    private val exec: Executor = Executors.newSingleThreadExecutor { r -> Thread(r, "sc-tel-sim") }
    private var subsListener: SubscriptionManager.OnSubscriptionsChangedListener? = null

    @Volatile
    var onChange: (() -> Unit)? = null

    /** Starts watching signal and service per SIM; needs READ_PHONE_STATE (without it nothing is registered). */
    fun watch() {
        if (!access.granted(TelephonyPermission.READ_PHONE_STATE)) return
        rewatch()
        if (subsListener == null) {
            val l = object : SubscriptionManager.OnSubscriptionsChangedListener() {
                override fun onSubscriptionsChanged() = rewatch()
            }
            subsListener = l
            runCatching { context.getSystemService(SubscriptionManager::class.java)?.addOnSubscriptionsChangedListener(exec, l) }
        }
    }

    fun stop() {
        subsListener?.let { l -> runCatching { context.getSystemService(SubscriptionManager::class.java)?.removeOnSubscriptionsChangedListener(l) } }
        subsListener = null
        for ((_, reg) in callbacks) runCatching { reg.first.unregisterTelephonyCallback(reg.second) }
        callbacks.clear()
    }

    @SuppressLint("MissingPermission")
    private fun rewatch() {
        val subs = sims.activeSubscriptionIds()
        for ((sub, reg) in callbacks) if (sub !in subs) {
            runCatching { reg.first.unregisterTelephonyCallback(reg.second) }
            callbacks.remove(sub); radios.remove(sub)
        }
        val tm = context.getSystemService(TelephonyManager::class.java) ?: return
        for (sub in subs) if (!callbacks.containsKey(sub)) {
            val t = tm.createForSubscriptionId(sub)
            val r = radios.getOrPut(sub) { Radio() }
            val cb = callbackFor(r)
            try {
                t.registerTelephonyCallback(exec, cb)
                callbacks[sub] = t to cb
            } catch (e: RuntimeException) {
                log.event(TelEvent.SIM_WATCH, LogField.num("sub", sub.toLong()), LogField.flag("registered", false))
            }
        }
    }

    private fun callbackFor(r: Radio): TelephonyCallback = object : TelephonyCallback(),
        TelephonyCallback.SignalStrengthsListener, TelephonyCallback.DisplayInfoListener,
        TelephonyCallback.ServiceStateListener {
        override fun onSignalStrengthsChanged(ss: SignalStrength) {
            if (r.level != ss.level) { r.level = ss.level; onChange?.invoke() }
        }
        override fun onDisplayInfoChanged(d: TelephonyDisplayInfo) {
            val n = NetworkLabels.of(d.networkType, d.overrideNetworkType)
            if (r.net != n) { r.net = n; onChange?.invoke() }
        }
        override fun onServiceStateChanged(st: ServiceState) {
            val s = NetworkLabels.service(st.state)
            if (r.service != s || r.roaming != st.roaming) { r.service = s; r.roaming = st.roaming; onChange?.invoke() }
        }
    }

    fun snapshot(): DeviceStatus {
        val tm = context.getSystemService(TelephonyManager::class.java)
        val simList = sims.activeSubscriptions().map { info ->
            val r = radios[info.subscriptionId]
            val t = runCatching { tm?.createForSubscriptionId(info.subscriptionId) }.getOrNull()
            SimStatus(
                subscriptionId = info.subscriptionId,
                slotIndex = info.simSlotIndex,
                displayName = info.displayName?.toString(),
                carrierName = runCatching { t?.networkOperatorName }.getOrNull()?.takeIf { it.isNotBlank() }
                    ?: info.carrierName?.toString(),
                countryIso = (runCatching { t?.simCountryIso }.getOrNull()?.takeIf { it.isNotBlank() }
                    ?: runCatching { t?.networkCountryIso }.getOrNull()?.takeIf { it.isNotBlank() })?.lowercase(),
                embedded = info.isEmbedded,
                signal = SignalBucket.of(r?.level ?: runCatching { t?.signalStrength?.level }.getOrNull()),
                network = r?.net,
                service = r?.service,
                roaming = r?.roaming,
            )
        }
        val bm = context.getSystemService(BatteryManager::class.java)
        val pct = bm?.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)?.takeIf { it in 0..100 }
        return DeviceStatus(
            sims = simList,
            defaultVoiceSubscriptionId = sims.defaultVoiceSubscriptionId(),
            defaultSmsSubscriptionId = sims.defaultSmsSubscriptionId(),
            battery = pct?.let(BatteryBucket::of),
            charging = bm?.isCharging,
            rolesHeld = TelephonyRole.entries.filter(access::holds).toSet(),
            permissionsGranted = TelephonyPermission.entries.filter(access::granted).toSet(),
        )
    }
}
