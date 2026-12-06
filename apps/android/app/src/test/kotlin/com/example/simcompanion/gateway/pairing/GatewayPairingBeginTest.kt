package com.example.simcompanion.gateway.pairing

import android.app.Application
import android.os.Looper
import com.example.simcompanion.protocol.PairingState
import com.example.simcompanion.protocol.PairingWindow
import java.time.Duration
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf

/**
 * GatewayPairing.begin runs its callback (MainActivity's: end the running session's idle pause, LINK.md 5.1 "Idle
 * restart"; ADR-0005 amendment 2026-12-06, step 6, PROPOSED) once, after the window opened and its QR was published, and
 * never when the flow ignores Begin (PAIRED, or a window already open), so a Pair that opens no window ends no pause. A
 * real GatewayPairing over the app's KeystoreSealer and TrustStore; only the Keystore provider is the test's
 * [FakeAndroidKeyStore], and the stored record is synthetic ([storeSyntheticGatewayTrust]). Host-tested only
 * (Robolectric).
 */
@RunWith(RobolectricTestRunner::class)
class GatewayPairingBeginTest {
    private val app: Application get() = RuntimeEnvironment.getApplication()
    private val lines = mutableListOf<String>()

    @Before
    fun setUp() = FakeAndroidKeyStore.install()

    @After
    fun tearDown() = FakeAndroidKeyStore.uninstall()

    private fun pairing(peer: ByteArray?): GatewayPairing {
        storeSyntheticGatewayTrust(app, peer)
        return GatewayPairing(app, { lines += it }, forgetPairingData = {}, sendRevoke = {}) {}
    }

    private fun idleFor(ms: Long) = shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(ms))

    @Test
    fun theCallbackRunsOnceAfterTheWindowOpened() {
        val p = pairing(peer = null)
        assertEquals(PairingState.UNPAIRED, p.ui.value.state)
        val seen = mutableListOf<GatewayPairing.Ui>()
        val windowAtCallback = mutableListOf<PairingWindow.State>()
        val onOpened = {
            seen += p.ui.value
            windowAtCallback += p.keyring.window.state
        }

        p.begin(onOpened)
        assertEquals("once", 1, seen.size)
        assertEquals("the window is open when it runs", listOf(PairingWindow.State.OPEN), windowAtCallback)
        assertEquals(PairingState.PENDING_LOCAL_CONSENT, seen[0].state)
        assertNotNull("its QR is published when it runs", seen[0].qrText)

        p.begin(onOpened) // a window is open already: the flow ignores Begin
        assertEquals("not again", 1, seen.size)
        assertTrue(lines.toString(), lines.contains("pairing: Begin ignored in PENDING_LOCAL_CONSENT"))
        assertEquals(PairingWindow.State.OPEN, p.keyring.window.state)

        p.cancel()
        assertEquals(PairingState.UNPAIRED, p.ui.value.state)
        p.begin(onOpened) // a new window after Cancel
        assertEquals(2, seen.size)
        assertEquals(listOf(PairingWindow.State.OPEN, PairingWindow.State.OPEN), windowAtCallback)
        idleFor(1_000)
        assertEquals("nothing runs it later", 2, seen.size)
    }

    @Test
    fun aPairedGatewaysPairOpensNoWindowAndRunsNoCallback() {
        val p = pairing(peer = ByteArray(32) { 0x33 })
        assertEquals(PairingState.PAIRED, p.ui.value.state)
        var calls = 0

        p.begin { calls++ }
        idleFor(1_000)
        assertEquals(0, calls)
        assertTrue(lines.toString(), lines.contains("pairing: Begin ignored in PAIRED"))
        assertEquals(PairingState.PAIRED, p.ui.value.state)
        assertNull("no QR", p.ui.value.qrText)
        assertNotEquals(PairingWindow.State.OPEN, p.keyring.window.state)
    }
}
