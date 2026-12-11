package com.example.simcompanion.callaudio

import android.Manifest
import android.content.Context
import android.net.ConnectivityManager
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import com.example.simcompanion.selfadb.service.CallAudioCard
import com.example.simcompanion.selfadb.service.CallAudioState
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.shadows.ShadowNetwork
import java.time.Duration
import java.util.concurrent.Executor

/**
 * The route's Android side (S5-c): the facts it starts from (a phone restart told apart from an app restart), the
 * Wireless debugging and Wi-Fi observers, what it keeps across restarts, and the holders that keep it running.
 */
@RunWith(RobolectricTestRunner::class)
class CallAudioRouteTest {
    private val app = RuntimeEnvironment.getApplication()
    private val resolver = app.contentResolver
    private val handler = Handler(Looper.getMainLooper())
    private val ops = FakeRouteOps()
    private val runtime = CallAudioRuntime(ops, HandlerLoop(handler), Executor { it.run() })
    private val prefs = app.getSharedPreferences(CallAudioRoute.PREFS, Context.MODE_PRIVATE)
    private val route = CallAudioRoute(app, runtime, handler, prefs) { true }
    private val debuggingUri = Settings.Global.getUriFor(PhoneSetup.ADB_WIFI_ENABLED)

    @After
    fun tearDown() {
        ops.channels.forEach { it.hangUp() }
    }

    private fun idle() = shadowOf(Looper.getMainLooper()).idle()

    private fun phone(debuggingOn: Boolean, bootCount: Int, linkedBoot: Int?, canWrite: Boolean = true) {
        Settings.Global.putInt(resolver, PhoneSetup.ADB_WIFI_ENABLED, if (debuggingOn) 1 else 0)
        Settings.Global.putInt(resolver, Settings.Global.BOOT_COUNT, bootCount)
        prefs.edit().apply { if (linkedBoot == null) remove(CallAudioRoute.KEY_LINKED_BOOT) else putInt(CallAudioRoute.KEY_LINKED_BOOT, linkedBoot) }.commit()
        if (canWrite) shadowOf(app).grantPermissions(Manifest.permission.WRITE_SECURE_SETTINGS)
        else shadowOf(app).denyPermissions(Manifest.permission.WRITE_SECURE_SETTINGS)
    }

    private fun wifiUp() {
        val cm = app.getSystemService(ConnectivityManager::class.java)
        shadowOf(cm).networkCallbacks.toList().forEach { it.onAvailable(ShadowNetwork.newInstance(7)) }
        idle()
    }

    private fun flipDebugging(on: Boolean) {
        Settings.Global.putInt(resolver, PhoneSetup.ADB_WIFI_ENABLED, if (on) 1 else 0)
        shadowOf(resolver).getContentObservers(debuggingUri).toList().forEach { it.dispatchChange(false, debuggingUri) }
        idle()
    }

    @Test
    fun `after a phone restart the system's turn-off is undone`() {
        phone(debuggingOn = false, bootCount = 8, linkedBoot = 7)
        route.acquire()
        idle()
        wifiUp()
        assertEquals(1, ops.reEnables)
        assertEquals(CallAudioState.CONNECTING, route.snapshot.state)
    }

    @Test
    fun `after an app restart in the same boot an off switch is the user's and stays off`() {
        phone(debuggingOn = false, bootCount = 8, linkedBoot = 8)
        route.acquire()
        idle()
        wifiUp()
        assertEquals(0, ops.reEnables)
        assertEquals(CallAudioState.NEEDS_SETUP, route.snapshot.state)
    }

    @Test
    fun `without the permission nothing is written, even after a restart`() {
        phone(debuggingOn = false, bootCount = 8, linkedBoot = 7, canWrite = false)
        route.acquire()
        idle()
        wifiUp()
        assertEquals(0, ops.reEnables)
        assertEquals(CallAudioState.DISCONNECTED_AFTER_REBOOT, route.snapshot.state)
    }

    @Test
    fun `it follows the Wireless debugging switch and keeps the boot it linked in`() {
        phone(debuggingOn = true, bootCount = 3, linkedBoot = null)
        ops.outcomes += ops.ready()
        route.acquire()
        idle()
        wifiUp()
        assertEquals(CallAudioState.ACTIVE, route.snapshot.state)
        assertEquals(3, prefs.getInt(CallAudioRoute.KEY_LINKED_BOOT, -1))
        // The user turns it off with Wi-Fi up: the route lets go, and after the grace it is the user's choice.
        flipDebugging(false)
        assertFalse(route.snapshot.serving)
        assertEquals(1, ops.connections[0].closes)
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofSeconds(6))
        assertEquals(CallAudioState.NEEDS_SETUP, route.snapshot.state)
        assertEquals(0, ops.reEnables)
    }

    @Test
    fun `a kept one-way outcome comes back, and an unpair forgets it`() {
        phone(debuggingOn = true, bootCount = 3, linkedBoot = 3)
        prefs.edit().putString(CallAudioRoute.KEY_OUTCOME, CallAudioRoute.OUTCOME_DOWNLINK_ONLY).commit()
        ops.outcomes += ops.ready()
        route.acquire()
        idle()
        wifiUp()
        assertEquals(CallAudioCard.DownlinkOnly, route.snapshot.card)
        route.unpair()
        idle()
        assertEquals(CallAudioState.NEEDS_SETUP, route.snapshot.state)
        assertNull(prefs.getString(CallAudioRoute.KEY_OUTCOME, null))
    }

    @Test
    fun `the route runs while anyone holds it and its observers go with the last holder`() {
        phone(debuggingOn = true, bootCount = 3, linkedBoot = 3)
        ops.outcomes += ops.ready()
        val service = route.acquire()
        val screen = route.acquire()
        idle()
        wifiUp()
        assertTrue(route.snapshot.serving)
        val cm = app.getSystemService(ConnectivityManager::class.java)
        assertEquals(1, shadowOf(resolver).getContentObservers(debuggingUri).size)
        screen.close()
        screen.close() // a second close of one handle is not a second release
        idle()
        assertTrue(route.snapshot.serving)
        service.close()
        idle()
        assertFalse(route.snapshot.serving)
        assertEquals(1, ops.connections[0].closes)
        assertTrue(shadowOf(resolver).getContentObservers(debuggingUri).isEmpty())
        assertTrue(shadowOf(cm).networkCallbacks.isEmpty())
    }

    @Test
    fun `the automatic switch is on by default and kept`() {
        assertTrue(route.autoReEnable)
        phone(debuggingOn = true, bootCount = 3, linkedBoot = 3)
        route.acquire()
        idle()
        route.setAutoReEnable(false)
        idle()
        assertFalse(route.autoReEnable)
        assertFalse(route.snapshot.autoReEnable)
        assertFalse(prefs.getBoolean(CallAudioRoute.KEY_AUTO, true))
    }
}
