package com.example.simcompanion.gateway.shell.model

import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.shell.model.DeviceCardPresenter.SimName
import com.example.simcompanion.gateway.shell.model.DeviceCardPresenter.Sims
import com.example.simcompanion.gateway.telephony.common.TelephonyPermission
import com.example.simcompanion.gateway.telephony.common.TelephonyRole
import com.example.simcompanion.gateway.telephony.device.BatteryBucket
import com.example.simcompanion.gateway.telephony.device.DeviceStatus
import com.example.simcompanion.gateway.telephony.device.ServiceBucket
import com.example.simcompanion.gateway.telephony.device.SignalBucket
import com.example.simcompanion.gateway.telephony.device.SimStatus
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The shell's SIM and battery cards (D17 preview, D21) from a synthetic DeviceStatus: no SIM, one, two, the battery
 * buckets, and no READ_PHONE_STATE. JVM only; made-up carriers and labels, no line numbers.
 */
class DeviceCardPresenterTest {
    private val subA = 11
    private val subB = 12

    private fun sim(sub: Int, slot: Int, label: String? = "Work", carrier: String? = "Synthetic Carrier",
                    signal: SignalBucket? = SignalBucket.GOOD, service: ServiceBucket? = ServiceBucket.IN_SERVICE,
                    roaming: Boolean? = false) =
        SimStatus(sub, slot, label, carrier, "zz", false, signal, "LTE", service, roaming)

    private fun status(
        sims: List<SimStatus> = emptyList(),
        voice: Int? = null,
        sms: Int? = null,
        battery: BatteryBucket? = BatteryBucket.MEDIUM,
        charging: Boolean? = false,
        granted: Set<TelephonyPermission> = TelephonyPermission.entries.toSet(),
    ) = DeviceStatus(sims, voice, sms, battery, charging, setOf<TelephonyRole>(), granted)

    @Test fun withoutPhoneAccessTheCardAsksForItInsteadOfSayingNoSim() {
        val noAccess = TelephonyPermission.entries.toSet() - TelephonyPermission.READ_PHONE_STATE
        assertEquals(Sims.NeedsPhoneAccess, DeviceCardPresenter.sims(status(granted = noAccess)))
        // Even if a snapshot somehow listed one, the card does not show it without the permission.
        assertEquals(Sims.NeedsPhoneAccess, DeviceCardPresenter.sims(status(sims = listOf(sim(subA, 0)), granted = noAccess)))
    }

    @Test fun noSimWithPhoneAccess() {
        assertEquals(Sims.NoSim, DeviceCardPresenter.sims(status()))
    }

    @Test fun oneSim() {
        val cards = DeviceCardPresenter.sims(status(listOf(sim(subA, 0, roaming = null)), voice = subA, sms = subA)) as Sims.Cards
        val row = cards.rows.single()
        assertEquals(SimName.Label("Work"), row.name)
        assertEquals("Synthetic Carrier", row.carrier)
        assertEquals(3, row.bars)
        assertEquals(R.string.shell_signal_good, row.signal)
        assertEquals("LTE", row.network)
        assertEquals(R.string.shell_service_in, row.service)
        assertFalse("unknown roaming is not shown as roaming", row.roaming)
        assertTrue(row.defaultForCalls)
        assertTrue(row.defaultForTexts)
    }

    @Test fun twoSimsBySlotWithTheirOwnDefaults() {
        val s = status(listOf(sim(subB, 1, label = "  ", carrier = null, signal = null, service = null, roaming = true),
            sim(subA, 0)), voice = subA, sms = subB)
        val rows = (DeviceCardPresenter.sims(s) as Sims.Cards).rows
        assertEquals(2, rows.size)
        assertEquals(SimName.Label("Work"), rows[0].name)
        assertTrue(rows[0].defaultForCalls)
        assertFalse(rows[0].defaultForTexts)
        assertEquals("a blank label falls back to the slot", SimName.Slot(2), rows[1].name)
        assertNull(rows[1].carrier)
        assertNull("unknown signal has no bars", rows[1].bars)
        assertEquals(R.string.shell_signal_unknown, rows[1].signal)
        assertNull(rows[1].service)
        assertTrue(rows[1].roaming)
        assertFalse(rows[1].defaultForCalls)
        assertTrue(rows[1].defaultForTexts)
    }

    @Test fun signalBarsFollowTheBucket() {
        assertEquals(listOf(0, 1, 2, 3, 4), SignalBucket.entries.map { b ->
            (DeviceCardPresenter.sims(status(listOf(sim(subA, 0, signal = b)))) as Sims.Cards).rows.single().bars
        })
        assertEquals(SignalBucket.entries.size + 1,
            (SignalBucket.entries + listOf(null)).map { DeviceCardPresenter.signalWord(it) }.toSet().size)
        assertEquals(ServiceBucket.entries.size, ServiceBucket.entries.map { DeviceCardPresenter.serviceWord(it) }.toSet().size)
    }

    @Test fun batteryIsAWordPerBucketNeverAPercent() {
        val expected = mapOf(
            BatteryBucket.CRITICAL to R.string.shell_battery_critical,
            BatteryBucket.LOW to R.string.shell_battery_low,
            BatteryBucket.MEDIUM to R.string.shell_battery_medium,
            BatteryBucket.HIGH to R.string.shell_battery_high,
            BatteryBucket.FULL to R.string.shell_battery_full,
            null to R.string.shell_battery_unknown,
        )
        for ((bucket, word) in expected) assertEquals("$bucket", word, DeviceCardPresenter.battery(status(battery = bucket)).level)
        assertEquals(R.string.shell_battery_charging, DeviceCardPresenter.battery(status(charging = true)).charging)
        assertEquals(R.string.shell_battery_not_charging, DeviceCardPresenter.battery(status(charging = false)).charging)
        assertNull(DeviceCardPresenter.battery(status(charging = null)).charging)
    }
}
