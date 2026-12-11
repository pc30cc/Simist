package com.example.simcompanion.gateway

import android.app.Application
import android.content.Intent
import android.os.Bundle
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.protocol.PairingState
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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
 * The link test launch extras (`sc_link_test`, `sc_link_unauthenticated`) act once per launch: at a fresh launch or in
 * onNewIntent, never again when the activity is recreated with the same intent (a configuration change, or a restore
 * after process death). Otherwise an LT1 launch with the opt-in on a paired debug gateway turns the opt-in back on and
 * restarts the unauthenticated echo test later, with nobody asking (verifier finding on EV-B04-BG-2 F8). The tests run
 * the development debug variant, so BuildConfig.DEBUG is true and the opt-in is honoured.
 */
@RunWith(RobolectricTestRunner::class)
class MainActivityLinkExtrasTest {
    private val app: Application get() = RuntimeEnvironment.getApplication()
    private val controller: LinkTestController get() = LinkTestController.get(app)

    /** A new process: the controller is process-wide, and Robolectric keeps static state between tests. */
    private fun newProcess() {
        LinkTestController::class.java.getDeclaredField("instance").apply { isAccessible = true }.set(null, null)
    }

    @Before
    fun setUp() {
        // The development screens' launch extras and link test: development and lab builds only, never a product
        // channel (D21, D42; the product shell has its own tests).
        assumeTrue(!BuildConfig.PRODUCT)
        newProcess()
        shadowOf(app).grantPermissions(*LinkTestController.REQUIRED_PERMISSIONS)
    }

    @After
    fun tearDown() = newProcess()

    /** `am start … --ez sc_link_test true --ez sc_link_unauthenticated true`: the LT1 echo test with the debug opt-in. */
    private fun echoWithOptIn() = Intent(app, MainActivity::class.java)
        .putExtra(MainActivity.EXTRA_LINK_TEST, true)
        .putExtra(MainActivity.EXTRA_LINK_UNAUTHENTICATED, true)

    /** The modes of the LinkTestService starts since the last call. */
    private fun serviceStarts(): List<String?> =
        generateSequence { shadowOf(app).nextStartedService }.map { it.getStringExtra("mode") }.toList()

    @Test
    fun aFreshLaunchAppliesTheOptInAndStartsTheEchoTest() {
        Robolectric.buildActivity(MainActivity::class.java, echoWithOptIn()).setup()
        assertEquals(listOf("ECHO"), serviceStarts())
        assertTrue(controller.allowUnauthenticated)
    }

    @Test
    fun aLaunchIntoTheRunningActivityStillAppliesThem() {
        val ac = Robolectric.buildActivity(MainActivity::class.java, Intent(app, MainActivity::class.java)).setup()
        assertEquals(emptyList<String?>(), serviceStarts())
        ac.newIntent(echoWithOptIn()) // am start --activity-single-top
        assertEquals(listOf("ECHO"), serviceStarts())
        assertTrue(controller.allowUnauthenticated)
    }

    @Test
    fun aConfigurationChangeDoesNotApplyTheLaunchAgain() {
        val ac = Robolectric.buildActivity(MainActivity::class.java, echoWithOptIn()).setup()
        assertEquals(listOf("ECHO"), serviceStarts())
        // Clear the flag so that applying the old intent again is visible (it is still true in the process otherwise).
        controller.allowUnauthenticated = false
        ac.recreate() // dark mode, font scale, locale: the activity has no configChanges
        assertEquals("no test started again", emptyList<String?>(), serviceStarts())
        assertFalse("the opt-in is not set again from the old intent", controller.allowUnauthenticated)
    }

    @Test
    fun aConfigurationChangeAfterALaunchIntoTheRunningActivityDoesNotApplyItAgain() {
        val ac = Robolectric.buildActivity(MainActivity::class.java, Intent(app, MainActivity::class.java)).setup()
        ac.newIntent(echoWithOptIn()) // am start --activity-single-top; onNewIntent calls setIntent
        assertEquals(listOf("ECHO"), serviceStarts())
        controller.allowUnauthenticated = false
        // Android relaunches a recreated activity with its current intent (the one setIntent stored), while
        // Robolectric's recreate() attaches the first launch's intent again: relaunch by hand, same process.
        val current = ac.get().intent
        assertTrue(current.getBooleanExtra(MainActivity.EXTRA_LINK_TEST, false))
        val saved = Bundle()
        ac.pause().saveInstanceState(saved).stop().destroy()
        Robolectric.buildActivity(MainActivity::class.java, current).setup(saved)
        assertEquals(emptyList<String?>(), serviceStarts())
        assertFalse(controller.allowUnauthenticated)
    }

    @Test
    fun anEchoLaunchOnAPairedGatewayStartsNoService() {
        // The echo guard (LinkTestController.startRefusal) before the service starts: a refused launch shows no
        // notification (PRIVACY_DATA_MAP RG8). The pairing state comes from the controller's seam (no Keystore here).
        controller.pairingStateForStart = { PairingState.PAIRED }
        val launch = Intent(app, MainActivity::class.java).putExtra(MainActivity.EXTRA_LINK_TEST, true)
        Robolectric.buildActivity(MainActivity::class.java, launch).setup()
        assertEquals(emptyList<String?>(), serviceStarts())
        assertEquals(LinkTestController.Refusal.ECHO_WHILE_PAIRED.reason, controller.state.value.lastError)
        assertFalse(controller.isRunning)
    }

    @Test
    fun aRestoreAfterProcessDeathDoesNotApplyTheLaunchAgain() {
        val first = Robolectric.buildActivity(MainActivity::class.java, echoWithOptIn()).setup()
        assertEquals(listOf("ECHO"), serviceStarts())
        val saved = Bundle()
        first.pause().saveInstanceState(saved).stop().destroy()
        newProcess() // the process dies; the service is START_NOT_STICKY and the opt-in was in memory only
        // The task is restored from Recents: the same launch intent, with the saved state.
        Robolectric.buildActivity(MainActivity::class.java, echoWithOptIn()).setup(saved)
        assertEquals("no test started by the restore", emptyList<String?>(), serviceStarts())
        assertFalse("the new process has no opt-in", controller.allowUnauthenticated)
    }
}
