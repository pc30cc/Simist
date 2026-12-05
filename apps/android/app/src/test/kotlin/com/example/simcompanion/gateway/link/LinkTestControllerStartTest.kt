package com.example.simcompanion.gateway.link

import android.app.Application
import com.example.simcompanion.gateway.BuildConfig
import com.example.simcompanion.gateway.link.LinkTestController.Mode
import com.example.simcompanion.gateway.link.LinkTestController.Refusal
import com.example.simcompanion.protocol.PairingState
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf

/**
 * The start gate as [LinkTestController.start] applies it (EV-B04-BG-2 F8), not only the pure [LinkTestController.startRefusal]
 * of LinkStartGateTest: a tap's start of the echo test on a paired gateway is refused, logged and shown, and nothing runs.
 * A host test cannot make a Keystore-sealed pairing, so the pairing state comes from
 * [LinkTestController.pairingStateForStart]; whether that default reads the stored pairing is not tested here.
 */
@RunWith(RobolectricTestRunner::class)
class LinkTestControllerStartTest {
    private val app: Application get() = RuntimeEnvironment.getApplication()
    private lateinit var controller: LinkTestController

    /** The controller is process-wide, and Robolectric keeps static state between tests. */
    private fun newProcess() {
        LinkTestController::class.java.getDeclaredField("instance").apply { isAccessible = true }.set(null, null)
    }

    @Before
    fun setUp() {
        newProcess()
        shadowOf(app).grantPermissions(*LinkTestController.REQUIRED_PERMISSIONS)
        controller = LinkTestController.get(app)
        assertTrue("the development debug variant", BuildConfig.DEBUG)
    }

    @After
    fun tearDown() {
        controller.stop()
        newProcess()
    }

    private fun pairingState(state: PairingState?) {
        controller.pairingStateForStart = { state }
    }

    private val log: List<String> get() = controller.state.value.log

    private fun assertRefused(refusal: Refusal, mode: Mode) {
        assertFalse("nothing is running", controller.isRunning)
        val s = controller.state.value
        assertEquals(refusal.reason, s.lastError)
        assertEquals(mode, s.mode)
        assertEquals(LinkTestController.Auth.NONE, s.auth)
        assertEquals(LinkTestController.Phase.IDLE, s.phase)
        assertEquals(refusal.line, log.last())
        assertFalse(log.toString(), log.any { it.startsWith("start: GATT server") })
    }

    @Test
    fun aTapOnTheEchoStartOfAPairedGatewayIsRefused() {
        pairingState(PairingState.PAIRED)
        controller.allowUnauthenticated = false // the screen's buttons never set it
        assertFalse(controller.start(Mode.ECHO))
        assertRefused(Refusal.ECHO_WHILE_PAIRED, Mode.ECHO)
        // A second tap is refused the same way.
        assertFalse(controller.start(Mode.ECHO))
        assertFalse(controller.isRunning)
    }

    @Test
    fun aPairedDebugGatewayRunsTheEchoTestWithTheOptIn() {
        pairingState(PairingState.PAIRED)
        controller.allowUnauthenticated = true // `--ez sc_link_unauthenticated true` on a debug build
        assertTrue(controller.start(Mode.ECHO))
        assertTrue(controller.isRunning)
        assertTrue(log.toString(), log.contains("start: GATT server, unauthenticated LT1 echo test"))
    }

    @Test
    fun anUnpairedGatewayRunsTheEchoTestOnATap() {
        for (state in listOf(null) + PairingState.entries.filter { it != PairingState.PAIRED }) {
            newProcess()
            controller = LinkTestController.get(app)
            pairingState(state)
            assertTrue("$state", controller.start(Mode.ECHO))
            assertTrue("$state", controller.isRunning)
            // The link thread may log more (the transport under Robolectric) after the start line.
            assertTrue("$state $log", log.contains("start: GATT server, unauthenticated LT1 echo test"))
            assertFalse("$state $log", log.contains(Refusal.ECHO_WHILE_PAIRED.line))
            controller.stop()
        }
    }

    @Test
    fun aSessionWithoutKeysIsRefusedWithoutTheOptIn() {
        // No stored pairing and no fixture keys (TEST_RESULTS #111): the session rule through start().
        pairingState(null)
        controller.allowUnauthenticated = false
        assertFalse(controller.start(Mode.SESSION))
        assertRefused(Refusal.SESSION_WITHOUT_KEYS, Mode.SESSION)
    }

    /** The modes of the LinkTestService starts since the last call. */
    private fun serviceStarts(): List<String?> =
        generateSequence { shadowOf(app).nextStartedService }.map { it.getStringExtra("mode") }.toList()

    @Test
    fun aStartTheGateRefusesNeverStartsTheService() {
        // PRIVACY_DATA_MAP RG8: the service's notification must not name a test that does not run. Started and refused
        // in onStartCommand, the refused echo showed "Development Bluetooth test, not authenticated" until stopSelf.
        pairingState(PairingState.PAIRED)
        controller.allowUnauthenticated = false
        LinkTestService.start(app, Mode.ECHO)
        assertEquals("no service, so no notification", emptyList<String?>(), serviceStarts())
        assertRefused(Refusal.ECHO_WHILE_PAIRED, Mode.ECHO)
        // A session that cannot authenticate (no pairing, no fixture keys, no opt-in): the same.
        pairingState(null)
        LinkTestService.start(app, Mode.SESSION)
        assertEquals(emptyList<String?>(), serviceStarts())
        assertRefused(Refusal.SESSION_WITHOUT_KEYS, Mode.SESSION)
    }

    @Test
    fun aStartTheGateAllowsStartsTheService() {
        pairingState(PairingState.PAIRED)
        controller.allowUnauthenticated = true // a debug build's opt-in
        LinkTestService.start(app, Mode.ECHO)
        assertEquals(listOf<String?>("ECHO"), serviceStarts())
        assertFalse("the service starts the test, not the request", controller.isRunning)
        assertEquals(null, controller.state.value.lastError)
        pairingState(null)
        controller.allowUnauthenticated = false
        LinkTestService.start(app, Mode.ECHO) // an unpaired gateway's echo test
        assertEquals(listOf<String?>("ECHO"), serviceStarts())
        // A running test is left as it is: the request still reaches the service, whatever the gate says now.
        assertTrue(controller.start(Mode.ECHO))
        pairingState(PairingState.PAIRED) // paired since the start
        LinkTestService.start(app, Mode.ECHO)
        assertEquals(listOf<String?>("ECHO"), serviceStarts())
        assertFalse(log.toString(), log.contains(Refusal.ECHO_WHILE_PAIRED.line))
    }

    @Test
    fun withoutAStoredPairingTheDefaultStateIsNone() {
        // A fresh app's no-backup storage holds no trust: no pairing object, and the gate reads no state.
        assertEquals(null, controller.pairing)
        assertEquals(null, controller.pairingStateForStart())
    }
}
