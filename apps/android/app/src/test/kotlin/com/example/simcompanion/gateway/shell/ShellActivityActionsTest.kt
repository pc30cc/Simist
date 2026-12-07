package com.example.simcompanion.gateway.shell

import android.Manifest
import android.app.Activity
import android.app.Application
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothManager
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Looper
import com.example.simcompanion.gateway.BuildConfig
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.gateway.link.LinkTestController.Mode
import com.example.simcompanion.gateway.link.LinkTestController.Phase
import com.example.simcompanion.gateway.pairing.FakeAndroidKeyStore
import com.example.simcompanion.gateway.pairing.storeSyntheticGatewayTrust
import com.example.simcompanion.gateway.shell.model.PermissionChecklist
import com.example.simcompanion.protocol.PairingState
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf

/**
 * How ShellActivity wires the shell's buttons (review AND-R3-2): the real activity's [ShellActions], pressed on the real
 * process-wide [LinkTestController], with the effects the round-2 fixes are about, one layer below the recording
 * ShellActions the screen tests use:
 * - Turn on link queues LinkTestService in SESSION mode (the controller starts in the service's onStartCommand).
 * - Restart link on a FAILED controller stops and really starts again (U5-R3; LinkFailedRestartTest shows a plain start
 *   does nothing there).
 * - Pair goes through PairingLauncher: the pairing is made, its window opens and the LK1 session start is queued (A1).
 * - The rationale Android offered just before a request is captured, so a second denial counts as refused for good (A3).
 *
 * Host only (Robolectric, development debug builds: other variants do not declare the shell). A host test cannot make a
 * Keystore-sealed pairing of its own, so the link tests run with the debug opt-in, and the Pair test with a synthetic
 * stored record over the test's [FakeAndroidKeyStore] (as PairingLauncherPauseTest). Nothing here has run on a phone.
 */
@RunWith(RobolectricTestRunner::class)
class ShellActivityActionsTest {
    private val app: Application get() = RuntimeEnvironment.getApplication()
    private val adapter: BluetoothAdapter get() = app.getSystemService(BluetoothManager::class.java).adapter
    private val controller: LinkTestController get() = LinkTestController.get(app)

    /** LinkTestController is process-wide, ShellRefusals lives for the process; Robolectric keeps both between tests. */
    private fun newProcess() {
        LinkTestController::class.java.getDeclaredField("instance").apply { isAccessible = true }.set(null, null)
        ShellRefusals.value = PermissionChecklist.Refusals()
    }

    @Before
    fun setUp() {
        assumeTrue(
            "the shell exists in development debug builds only",
            BuildConfig.FLAVOR == "development" && BuildConfig.DEBUG && BuildConfig.LINK_TEST_ENABLED,
        )
        newProcess()
        shadowOf(app).grantPermissions(*LinkTestController.REQUIRED_PERMISSIONS)
        shadowOf(adapter).setState(BluetoothAdapter.STATE_ON)
    }

    @After
    fun tearDown() {
        val running = controller.isRunning
        controller.stop()
        // The link thread closes the transport before the next test makes a new controller.
        if (running) waitFor("the stop") { controller.state.value.phase == Phase.STOPPED }
        newProcess()
    }

    /** A started, resumed ShellActivity, and the buttons it gives its screens. */
    private fun shell(): Pair<ShellActivity, ShellActions> {
        val activity = Robolectric.buildActivity(ShellActivity::class.java).setup().get()
        assertFalse("the shell runs in this variant", activity.isFinishing)
        return activity to activity.actions(controller)
    }

    /** The debug opt-in: a host test has no Keystore pairing, so a session runs without the pairing's keys. */
    private fun unauthenticatedSessions() {
        controller.pairingStateForStart = { null }
        controller.allowUnauthenticated = true
    }

    private fun serviceModes(): List<String?> =
        generateSequence { shadowOf(app).nextStartedService }.map { it.getStringExtra("mode") }.toList()

    private val startLines: Int get() = controller.state.value.log.count { it.startsWith("start: GATT server") }

    /** The link thread is a real thread; the main looper is idled while waiting. */
    private fun waitFor(what: String, condition: () -> Boolean) {
        val until = System.currentTimeMillis() + 10_000
        while (!condition()) {
            assertTrue("timed out waiting for $what: ${controller.state.value.log}", System.currentTimeMillis() < until)
            shadowOf(Looper.getMainLooper()).idle()
            Thread.sleep(5)
        }
    }

    @Test
    fun turnOnLinkQueuesTheSessionServiceAndStartsNothingItself() {
        val (_, actions) = shell()
        unauthenticatedSessions()
        serviceModes() // whatever the launch queued (nothing, ShellActivityExtrasTest)
        actions.turnOnLink()
        assertEquals(listOf<String?>("SESSION"), serviceModes())
        assertFalse("the service starts the controller, not the button", controller.isRunning)
        assertEquals(0, startLines)
    }

    @Test
    fun restartLinkStartsAFailedSessionAgainAndQueuesNoService() {
        val (_, actions) = shell()
        unauthenticatedSessions()
        shadowOf(adapter).setState(BluetoothAdapter.STATE_OFF)
        assertTrue(controller.start(Mode.SESSION))
        waitFor("the failed start") { controller.state.value.phase == Phase.FAILED }
        assertTrue("a failed start keeps its link thread", controller.isRunning)
        assertEquals(1, startLines)
        shadowOf(adapter).setState(BluetoothAdapter.STATE_ON)
        serviceModes()

        actions.restartLink()
        waitFor("the second start") { startLines == 2 }
        assertEquals("a restart, not a service start", emptyList<String?>(), serviceModes())
        waitFor("the second start's transport") { controller.state.value.phase != Phase.STOPPED }
        assertTrue("${controller.state.value}", controller.state.value.phase != Phase.FAILED)
    }

    @Test
    fun pairMakesThePairingOpensItsWindowAndQueuesTheSession() {
        FakeAndroidKeyStore.install()
        try {
            storeSyntheticGatewayTrust(app, peer = null) // unpaired: Pair opens a window
            val (_, actions) = shell()
            serviceModes()
            actions.pair()
            shadowOf(Looper.getMainLooper()).idle()
            val pairing = controller.pairing
            assertNotNull("Pair made the pairing", pairing)
            pairing!!
            assertEquals(PairingState.PENDING_LOCAL_CONSENT, pairing.ui.value.state)
            assertNotNull("the window is open", pairing.ui.value.qrText)
            assertEquals("the LK1 session the window needs", listOf<String?>("SESSION"), serviceModes())
        } finally {
            FakeAndroidKeyStore.uninstall()
        }
    }

    @Test
    fun aSecondDenialAfterTheRationaleOfferedBeforeItIsRefusedForGood() {
        val (activity, actions) = shell()
        val wanted = Manifest.permission.READ_CONTACTS
        val packages = shadowOf(app.packageManager)

        // The first request: no rationale before it; the answer is no, and Android now offers a rationale: it may ask
        // again, so nothing is refused yet.
        packages.setShouldShowRequestPermissionRationale(wanted, false)
        answer(activity, actions, wanted, rationaleAfter = true)
        assertEquals(PermissionChecklist.Refusals(), ShellRefusals.value)

        // The second request: Android offered a rationale just before it; the answer is no again, and no rationale is
        // offered after it: refused for good, which only the rationale captured before the request can tell (without
        // it this answer would look like a first denial, PermissionChecklist.afterAnswer).
        answer(activity, actions, wanted, rationaleAfter = false)
        assertEquals(PermissionChecklist.Refusals(forGood = setOf(wanted)), ShellRefusals.value)
    }

    /**
     * Presses the shell's request for [wanted] and answers it with a denial, as Android's permission screen does (the
     * activity result Activity.requestPermissions asked for, so the activity's one-request-at-a-time flag clears);
     * Android's rationale is [rationaleAfter] then.
     */
    private fun answer(activity: ShellActivity, actions: ShellActions, wanted: String, rationaleAfter: Boolean) {
        actions.requestPermissions(listOf(wanted))
        val request = shadowOf(activity).lastRequestedPermission
        assertNotNull("a permission request", request)
        assertArrayEquals(arrayOf(wanted), request.requestedPermissions)
        val screen = shadowOf(activity).nextStartedActivityForResult
        assertNotNull("Android's permission screen", screen)
        shadowOf(app.packageManager).setShouldShowRequestPermissionRationale(wanted, rationaleAfter)
        shadowOf(activity).receiveResult(
            screen.intent, Activity.RESULT_OK,
            Intent().putExtra(EXTRA_NAMES, arrayOf(wanted)).putExtra(EXTRA_RESULTS, intArrayOf(PackageManager.PERMISSION_DENIED)),
        )
        shadowOf(Looper.getMainLooper()).idle()
    }

    private companion object {
        /** PackageManager's extras on the permission screen's result (hidden in the SDK). */
        const val EXTRA_NAMES = "android.content.pm.extra.REQUEST_PERMISSIONS_NAMES"
        const val EXTRA_RESULTS = "android.content.pm.extra.REQUEST_PERMISSIONS_RESULTS"
    }
}
