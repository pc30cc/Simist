package com.example.simcompanion.selfadb

import com.example.simcompanion.selfadb.service.CallAudioLifecycle
import com.example.simcompanion.selfadb.service.CallAudioLifecycle.Effect
import com.example.simcompanion.selfadb.service.CallAudioLifecycle.Event
import com.example.simcompanion.selfadb.service.CallAudioLifecycle.Model
import com.example.simcompanion.selfadb.service.CallAudioState
import com.example.simcompanion.selfadb.service.CallAudioState.ACTIVE
import com.example.simcompanion.selfadb.service.CallAudioState.CONNECTING
import com.example.simcompanion.selfadb.service.CallAudioState.DEGRADED
import com.example.simcompanion.selfadb.service.CallAudioState.DISCONNECTED_AFTER_REBOOT
import com.example.simcompanion.selfadb.service.CallAudioState.NEEDS_SETUP
import com.example.simcompanion.selfadb.service.CallAudioState.NOT_SUPPORTED
import com.example.simcompanion.selfadb.service.CallAudioState.PAIRING
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import kotlin.random.Random

/** Drives [CallAudioLifecycle] like the Android service would, recording every effect. */
private class Driver(var m: Model = Model()) {
    val effects = ArrayList<Effect>()
    var timers = HashMap<Int, Long>()

    fun on(e: Event): List<Effect> {
        val (next, fx) = CallAudioLifecycle.reduce(m, e)
        m = next
        effects += fx
        fx.filterIsInstance<Effect.StartTimer>().forEach { timers[it.token] = it.delayMillis }
        return fx
    }

    /** Fires the current timer (what the service's handler would do when it expires). */
    fun fire(): List<Effect> = on(Event.Timer(m.timer))
    val state: CallAudioState get() = m.state
}

class CallAudioLifecycleTest {
    private fun started(
        paired: Boolean = true, debuggingOn: Boolean = true, wifi: Boolean = true, auto: Boolean = true, canWrite: Boolean = true,
        afterBoot: Boolean = false,
    ) = Event.Started(paired, debuggingOn, wifi, auto, canWrite, afterBoot)

    private fun active(): Driver = Driver().apply {
        on(started())
        assertEquals(CONNECTING, state)
        on(Event.HelperReady)
        assertEquals(ACTIVE, state)
        effects.clear()
    }

    @Test
    fun `not paired - setup needed, pairing then connect then ACTIVE only on the helper answer`() {
        val d = Driver()
        d.on(started(paired = false))
        assertEquals(NEEDS_SETUP, d.state)
        d.on(Event.PairingStarted)
        assertEquals(PAIRING, d.state)
        // Facts arriving during pairing do not pull the card out of PAIRING.
        d.on(Event.WifiChanged(false)); d.on(Event.WifiChanged(true))
        assertEquals(PAIRING, d.state)
        val fx = d.on(Event.PairingSucceeded)
        assertEquals(CONNECTING, d.state)
        assertTrue(Effect.Connect in fx)
        d.on(Event.HelperReady)
        assertEquals(ACTIVE, d.state)
        // A failed pairing goes back to setup.
        val f = Driver()
        f.on(started(paired = false)); f.on(Event.PairingStarted); f.on(Event.PairingFailed)
        assertEquals(NEEDS_SETUP, f.state)
    }

    @Test
    fun `ACTIVE is entered only by HelperReady during a connect`() {
        // Fuzz: random events from random starts; every entry into ACTIVE is a HelperReady with a connect pending.
        val events = listOf(
            Event.DebuggingChanged(true), Event.DebuggingChanged(false), Event.WifiChanged(true), Event.WifiChanged(false),
            Event.AutoReEnableChanged(true), Event.AutoReEnableChanged(false), Event.PairingStarted, Event.PairingSucceeded,
            Event.PairingFailed, Event.PairingLost, Event.HelperReady, Event.HelperUnsupported, Event.ConnectFailed, Event.Lost,
            Event.ReEnableFailed,
        )
        val rnd = Random(20261208)
        repeat(2000) {
            val d = Driver()
            d.on(started(rnd.nextBoolean(), rnd.nextBoolean(), rnd.nextBoolean(), rnd.nextBoolean(), rnd.nextBoolean(), rnd.nextBoolean()))
            repeat(30) {
                val before = d.m
                val e = if (rnd.nextInt(5) == 0) Event.Timer(if (rnd.nextBoolean()) d.m.timer else d.m.timer - 1) else events[rnd.nextInt(events.size)]
                val fx = d.on(e)
                if (d.state == ACTIVE && before.state != ACTIVE) {
                    assertEquals(Event.HelperReady, e)
                    assertEquals(CallAudioLifecycle.Pending.CONNECT, before.pending)
                    assertTrue(before.paired && before.debuggingOn && before.wifiConnected)
                }
                // Never a re-enable unless every condition of the owner's rule holds.
                if (Effect.ReEnableDebugging in fx) {
                    assertTrue(d.m.autoReEnable && d.m.canWriteSecureSettings && d.m.paired, "re-enable without the user's grant")
                    assertTrue(!d.m.debuggingOn && d.m.wifiConnected && !d.m.unsupported)
                    assertEquals(CallAudioLifecycle.OffCause.SYSTEM, d.m.offCause)
                }
                // Connect only when it can work.
                if (Effect.Connect in fx) assertTrue(d.m.paired && d.m.debuggingOn && d.m.wifiConnected && !d.m.unsupported)
            }
        }
    }

    @Test
    fun `after a restart - debugging is re-enabled automatically then connect, without the switch or grant it waits for the user`() {
        val d = Driver()
        val fx = d.on(started(debuggingOn = false, afterBoot = true))
        assertEquals(CONNECTING, d.state)
        assertTrue(Effect.ReEnableDebugging in fx)
        val connect = d.on(Event.DebuggingChanged(true))
        assertTrue(Effect.Connect in connect)
        d.on(Event.HelperReady)
        assertEquals(ACTIVE, d.state)

        // Switch off: never touched; the card says what to do after a restart.
        val off = Driver()
        assertFalse(Effect.ReEnableDebugging in off.on(started(debuggingOn = false, afterBoot = true, auto = false)))
        assertEquals(DISCONNECTED_AFTER_REBOOT, off.state)
        // No WRITE_SECURE_SETTINGS grant: same.
        val noGrant = Driver()
        assertFalse(Effect.ReEnableDebugging in noGrant.on(started(debuggingOn = false, afterBoot = true, canWrite = false)))
        assertEquals(DISCONNECTED_AFTER_REBOOT, noGrant.state)
        // Not paired: setup, never a re-enable.
        val unpaired = Driver()
        assertFalse(Effect.ReEnableDebugging in unpaired.on(started(paired = false, debuggingOn = false, afterBoot = true)))
        assertEquals(NEEDS_SETUP, unpaired.state)
        // A plain app start with debugging off: nobody knows who turned it off, so it is the user's choice.
        val plain = Driver()
        assertFalse(Effect.ReEnableDebugging in plain.on(started(debuggingOn = false)))
        assertEquals(NEEDS_SETUP, plain.state)
        // After a restart with no Wi-Fi yet: wait, then re-enable when Wi-Fi comes.
        val noWifi = Driver()
        noWifi.on(started(debuggingOn = false, wifi = false, afterBoot = true))
        assertEquals(DISCONNECTED_AFTER_REBOOT, noWifi.state)
        assertTrue(Effect.ReEnableDebugging in noWifi.on(Event.WifiChanged(true)))
    }

    @Test
    fun `re-enable that does not take effect gives up once, and a revoked permission stops it`() {
        val d = Driver()
        d.on(started(debuggingOn = false, afterBoot = true))
        assertEquals(CallAudioLifecycle.REENABLE_TIMEOUT_MILLIS, d.timers[d.m.timer])
        val fx = d.fire()
        assertEquals(DISCONNECTED_AFTER_REBOOT, d.state)
        assertFalse(Effect.ReEnableDebugging in fx)
        // The user turns it on themselves: connect.
        assertTrue(Effect.Connect in d.on(Event.DebuggingChanged(true)))

        val revoked = Driver()
        revoked.on(started(debuggingOn = false, afterBoot = true))
        revoked.on(Event.ReEnableFailed)
        assertEquals(DISCONNECTED_AFTER_REBOOT, revoked.state)
        assertFalse(revoked.m.canWriteSecureSettings)
    }

    @Test
    fun `a grant during setup lets the next system turn-off be re-enabled without a restart`() {
        // First setup: the app started without WRITE_SECURE_SETTINGS; the connect granted it over our own adb.
        val d = Driver()
        d.on(started(canWrite = false))
        d.on(Event.HelperReady)
        assertEquals(ACTIVE, d.state)
        assertTrue(d.on(Event.SecureSettingsGranted).isEmpty()) // nothing to do while serving
        assertEquals(ACTIVE, d.state)
        assertTrue(d.m.canWriteSecureSettings)
        // Later the system turns Wireless debugging off together with Wi-Fi; once Wi-Fi is back, the app turns it on.
        d.on(Event.WifiChanged(false))
        d.on(Event.DebuggingChanged(false))
        assertTrue(Effect.ReEnableDebugging in d.on(Event.WifiChanged(true)))

        // Without the grant the same sequence leaves it to the user.
        val noGrant = Driver()
        noGrant.on(started(canWrite = false))
        noGrant.on(Event.HelperReady)
        noGrant.on(Event.WifiChanged(false))
        noGrant.on(Event.DebuggingChanged(false))
        assertFalse(Effect.ReEnableDebugging in noGrant.on(Event.WifiChanged(true)))
    }

    @Test
    fun `user turns Wireless debugging off with Wi-Fi up - the app leaves it off`() {
        val d = active()
        val fx = d.on(Event.DebuggingChanged(false))
        assertTrue(Effect.Disconnect in fx)
        assertEquals(DEGRADED, d.state) // a short grace for a matching Wi-Fi loss
        assertEquals(CallAudioLifecycle.OFF_GRACE_MILLIS, d.timers[d.m.timer])
        val after = d.fire()
        assertEquals(NEEDS_SETUP, d.state)
        assertFalse(Effect.ReEnableDebugging in after)
        // Wi-Fi coming and going later does not change who turned it off.
        d.on(Event.WifiChanged(false))
        assertFalse(Effect.ReEnableDebugging in d.on(Event.WifiChanged(true)))
        assertEquals(NEEDS_SETUP, d.state)
    }

    @Test
    fun `phone leaves Wi-Fi - system turned it off in either order - re-enabled when Wi-Fi returns`() {
        // Order 1: Wi-Fi loss first, then the "off".
        val a = active()
        assertTrue(Effect.Disconnect in a.on(Event.WifiChanged(false)))
        assertEquals(DEGRADED, a.state)
        a.on(Event.DebuggingChanged(false))
        assertEquals(DEGRADED, a.state)
        assertTrue(Effect.ReEnableDebugging in a.on(Event.WifiChanged(true)))
        assertTrue(Effect.Connect in a.on(Event.DebuggingChanged(true)))
        a.on(Event.HelperReady)
        assertEquals(ACTIVE, a.state)

        // Order 2: the "off" first (Wi-Fi still up for a moment), then the Wi-Fi loss within the grace.
        val b = active()
        b.on(Event.DebuggingChanged(false))
        val graceToken = b.m.timer
        b.on(Event.WifiChanged(false))
        assertEquals(CallAudioLifecycle.OffCause.SYSTEM, b.m.offCause)
        assertEquals(DEGRADED, b.state)
        // The grace timer is stale now and changes nothing.
        b.on(Event.Timer(graceToken))
        assertEquals(DEGRADED, b.state)
        assertTrue(Effect.ReEnableDebugging in b.on(Event.WifiChanged(true)))

        // Wi-Fi loss with debugging still on, and Wi-Fi back before Android turned it off: just reconnect.
        val c = active()
        c.on(Event.WifiChanged(false))
        assertTrue(Effect.Connect in c.on(Event.WifiChanged(true)))
    }

    @Test
    fun `losses back off 1, 2, 4 s up to 60 s, and a success resets the count`() {
        val d = active()
        assertTrue(Effect.Disconnect in d.on(Event.Lost))
        assertEquals(DEGRADED, d.state)
        val delays = ArrayList<Long>()
        delays += d.timers.getValue(d.m.timer)
        repeat(8) {
            assertTrue(Effect.Connect in d.fire())   // backoff over → connect
            assertEquals(CONNECTING, d.state)
            d.on(Event.ConnectFailed)
            delays += d.timers.getValue(d.m.timer)
        }
        assertEquals(listOf(1_000L, 2_000L, 4_000L, 8_000L, 16_000L, 32_000L, 60_000L, 60_000L, 60_000L), delays)
        d.fire(); d.on(Event.HelperReady)
        assertEquals(ACTIVE, d.state)
        assertEquals(0, d.m.attempt)
        // A connect that hangs counts as failed when its timer fires.
        val h = Driver()
        h.on(started())
        assertEquals(CallAudioLifecycle.CONNECT_TIMEOUT_MILLIS, h.timers[h.m.timer])
        h.fire()
        assertEquals(DEGRADED, h.state)
        assertEquals(1, h.m.attempt)
        // A late HelperReady after the model gave up is dropped (the service closes that link).
        assertEquals(listOf(Effect.Disconnect), h.on(Event.HelperReady))
        assertEquals(DEGRADED, h.state)
    }

    @Test
    fun `adbd forgot our key - pairing record dropped and back to setup, unsupported phone is final until restart`() {
        val d = active()
        val fx = d.on(Event.PairingLost)
        assertTrue(Effect.ForgetPairing in fx && Effect.Disconnect in fx)
        assertEquals(NEEDS_SETUP, d.state)
        assertFalse(d.m.paired)

        val u = Driver()
        u.on(started())
        u.on(Event.HelperUnsupported)
        assertEquals(NOT_SUPPORTED, u.state)
        u.on(Event.WifiChanged(false)); u.on(Event.WifiChanged(true)); u.on(Event.PairingStarted); u.on(Event.DebuggingChanged(false))
        assertEquals(NOT_SUPPORTED, u.state)
        u.on(started())
        assertEquals(CONNECTING, u.state)
    }

    @Test
    fun `retry delays are monotonic and capped`() {
        var last = 0L
        for (a in 1..40) {
            val d = CallAudioLifecycle.retryDelay(a)
            assertTrue(d >= last && d <= CallAudioLifecycle.RETRY_MAX_MILLIS)
            last = d
        }
    }
}
