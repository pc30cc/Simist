package com.example.simcompanion.gateway.shell.model

import androidx.annotation.StringRes
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.telephony.common.TelephonyPermission
import com.example.simcompanion.gateway.telephony.device.BatteryBucket
import com.example.simcompanion.gateway.telephony.device.DeviceStatus
import com.example.simcompanion.gateway.telephony.device.ServiceBucket
import com.example.simcompanion.gateway.telephony.device.SignalBucket

/**
 * The SIM cards and battery cards of the gateway shell's Home (D17 preview, D21; docs/product/D17-UI-PLAN.md section 9),
 * from `telephonyGraph().deviceStatus.snapshot()`. Pure: no Android call. Only what DeviceStatus holds is shown; it
 * collects no device name, no line number and no exact battery percent, and neither does this card.
 *
 * Without READ_PHONE_STATE the snapshot lists no SIM, which is not the same as having none: the card then asks for
 * phone access instead of saying "No SIM card".
 */
object DeviceCardPresenter {
    sealed interface Sims {
        /** READ_PHONE_STATE is not granted, so the SIM list is unknown. */
        data object NeedsPhoneAccess : Sims
        /** Phone access is granted and no SIM is active. */
        data object NoSim : Sims
        data class Cards(val rows: List<SimRow>) : Sims
    }

    /** How a SIM is named: the label Android shows for it, or "SIM n" by slot when it has none. */
    sealed interface SimName {
        data class Label(val text: String) : SimName
        /** 1-based slot number for `shell_sim_slot`. */
        data class Slot(val number: Int) : SimName
    }

    data class SimRow(
        val name: SimName,
        val carrier: String?,
        /** Bars 0..4 as the status bar draws them, or null when unknown. */
        val bars: Int?,
        @StringRes val signal: Int,
        /** "5G", "LTE"… as the phone reports it (not translated: these are technology names), or null. */
        val network: String?,
        @StringRes val service: Int?,
        val roaming: Boolean,
        val defaultForCalls: Boolean,
        val defaultForTexts: Boolean,
    )

    data class Battery(@StringRes val level: Int, @StringRes val charging: Int?)

    fun sims(status: DeviceStatus): Sims {
        if (TelephonyPermission.READ_PHONE_STATE !in status.permissionsGranted) return Sims.NeedsPhoneAccess
        if (status.sims.isEmpty()) return Sims.NoSim
        return Sims.Cards(status.sims.sortedBy { it.slotIndex }.map { sim ->
            SimRow(
                name = sim.displayName?.trim()?.takeIf { it.isNotEmpty() }?.let { SimName.Label(it) }
                    ?: SimName.Slot(if (sim.slotIndex >= 0) sim.slotIndex + 1 else 1),
                carrier = sim.carrierName?.trim()?.takeIf { it.isNotEmpty() },
                bars = sim.signal?.ordinal,
                signal = signalWord(sim.signal),
                network = sim.network,
                service = sim.service?.let(::serviceWord),
                roaming = sim.roaming == true,
                defaultForCalls = sim.subscriptionId == status.defaultVoiceSubscriptionId,
                defaultForTexts = sim.subscriptionId == status.defaultSmsSubscriptionId,
            )
        })
    }

    /** The bucket as a word, never a percent; null battery is "unknown", null charging is not shown. */
    fun battery(status: DeviceStatus): Battery = Battery(
        level = when (status.battery) {
            BatteryBucket.CRITICAL -> R.string.shell_battery_critical
            BatteryBucket.LOW -> R.string.shell_battery_low
            BatteryBucket.MEDIUM -> R.string.shell_battery_medium
            BatteryBucket.HIGH -> R.string.shell_battery_high
            BatteryBucket.FULL -> R.string.shell_battery_full
            null -> R.string.shell_battery_unknown
        },
        charging = when (status.charging) {
            true -> R.string.shell_battery_charging
            false -> R.string.shell_battery_not_charging
            null -> null
        },
    )

    @StringRes
    fun signalWord(signal: SignalBucket?): Int = when (signal) {
        SignalBucket.NONE -> R.string.shell_signal_none
        SignalBucket.POOR -> R.string.shell_signal_poor
        SignalBucket.MODERATE -> R.string.shell_signal_moderate
        SignalBucket.GOOD -> R.string.shell_signal_good
        SignalBucket.GREAT -> R.string.shell_signal_great
        null -> R.string.shell_signal_unknown
    }

    @StringRes
    fun serviceWord(service: ServiceBucket): Int = when (service) {
        ServiceBucket.IN_SERVICE -> R.string.shell_service_in
        ServiceBucket.EMERGENCY_ONLY -> R.string.shell_service_emergency
        ServiceBucket.NO_SERVICE -> R.string.shell_service_none
        ServiceBucket.RADIO_OFF -> R.string.shell_service_radio_off
    }
}
