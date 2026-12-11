package com.example.simcompanion.gateway.shell

import android.app.Application
import android.app.NotificationManager
import android.content.Intent
import android.os.Bundle
import android.view.WindowManager
import com.example.simcompanion.gateway.BuildConfig
import com.example.simcompanion.gateway.MainActivity
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.gateway.link.NoiseFixture
import com.example.simcompanion.gateway.telephony.calls.CallNotifications
import com.example.simcompanion.gateway.telephony.telephonyGraph
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import java.io.File

/**
 * The gateway shell takes no command from its intent (D17 step U6; DEV-UI-CONTRACT section 9): launched with every
 * MainActivity launch extra, the noise-fixture extras and main's BAT-1 debug extras (a new test history, arm and stop
 * a timed series; read by MainActivity through controller.syntheticRun only), at a fresh start, into the running
 * activity and at a recreation, with the Bluetooth permissions granted or not, it starts no service, opens no pairing
 * window, presses no Cancel or Unpair, sets no debug opt-in, probe plan or fixture key, sends no synthetic event (the
 * controller's log and last error stay as they were), starts no test history or series (their files are under
 * no_backup), posts no notification and stores no preference; the intent keeps its extras (nothing reads and removes
 * them). The launch commands stay MainActivity's (MainActivityLaunchCommandsTest).
 *
 * Reading the SIM cards builds the process-wide telephony graph (ShellActivity's KDoc): the only files a launch adds are
 * the graph's under no_backup/telephony, the only channels its two call channels; once the graph exists, a launch adds
 * no file and no channel at all. Development debug builds only: other variants do not declare the shell. Synthetic
 * fixture values, made for this test.
 */
@RunWith(RobolectricTestRunner::class)
class ShellActivityExtrasTest {
    private val app: Application get() = RuntimeEnvironment.getApplication()
    private val controller: LinkTestController get() = LinkTestController.get(app)
    private var cancels = 0
    private var unpairs = 0

    /** Every MainActivity EXTRA_* constant, read from the class, so a new one is covered without editing this test. */
    private val mainExtras: List<String> = MainActivity::class.java.declaredFields
        .filter { it.name.startsWith("EXTRA_") && it.type == String::class.java }
        .map { it.isAccessible = true; it.get(null) as String }

    private val fixtureExtras = listOf(NoiseFixture.EXTRA_STATIC, NoiseFixture.EXTRA_PSK, NoiseFixture.EXTRA_PUBLIC, NoiseFixture.EXTRA_ATTEMPT)

    /**
     * BAT-1's debug-only extras (DebugSyntheticRun.EXTRA_HISTORY_NEW, EXTRA_SERIES, EXTRA_SERIES_STOP), spelled out as in
     * MainActivityLaunchCommandsTest: that class exists in debug variants only.
     */
    private val batteryExtras = listOf("sc_synthetic_history_new", "sc_synthetic_series", "sc_synthetic_series_stop")

    private fun noProcess() {
        LinkTestController::class.java.getDeclaredField("instance").apply { isAccessible = true }.set(null, null)
    }

    @Before
    fun setUp() {
        assumeTrue("the shell runs in this build", shellRuns(BuildConfig.PRODUCT, BuildConfig.DEBUG, BuildConfig.FLAVOR, BuildConfig.LINK_TEST_ENABLED))
        noProcess()
        controller.cancelPairingForLaunch = { cancels++ }
        controller.unpairForLaunch = { unpairs++ }
    }

    @After
    fun tearDown() = noProcess()

    /** One `am start` with every launch extra MainActivity and the noise fixture know. */
    private fun everything(): Intent = Intent(app, ShellActivity::class.java).apply {
        for (key in mainExtras) when (key) {
            MainActivity.EXTRA_LINK_MODE -> putExtra(key, "session")
            MainActivity.EXTRA_L2CAP_PROBE -> putExtra(key, "count=20,sizes=16:1024,stale=1")
            MainActivity.EXTRA_SYNTHETIC_EVENT -> putExtra(key, 1)
            else -> putExtra(key, true)
        }
        putExtra(NoiseFixture.EXTRA_STATIC, "11".repeat(32))
        putExtra(NoiseFixture.EXTRA_PSK, "22".repeat(32))
        putExtra(NoiseFixture.EXTRA_PUBLIC, "33".repeat(32))
        putExtra(NoiseFixture.EXTRA_ATTEMPT, "44".repeat(8))
        putExtra("sc_synthetic_history_new", true)
        putExtra("sc_synthetic_series", "settle=900;gaps=60,120") // a synthetic plan, made for this test
        putExtra("sc_synthetic_series_stop", true)
    }

    private fun prefsFiles(): Map<String, String> =
        File(app.applicationInfo.dataDir, "shared_prefs").listFiles().orEmpty().associate { it.name to it.readText() }

    /** Every file under no_backup, by relative path, with its bytes (hex). */
    private fun noBackupFiles(): Map<String, String> = app.noBackupFilesDir.let { root ->
        root.walkTopDown().filter { it.isFile }
            .associate { it.relativeTo(root).invariantSeparatorsPath to it.readBytes().joinToString("") { b -> "%02x".format(b) } }
    }

    private val notifications: NotificationManager get() = app.getSystemService(NotificationManager::class.java)

    private fun channels(): Set<String> = notifications.notificationChannels.map { it.id }.toSet()

    /** What the process's telephony graph keeps once built (TelephonyGraph: its directory; CallNotifications). */
    private val graphChannels = setOf(CallNotifications.CH_CALLS, CallNotifications.CH_MISSED)

    private data class Stored(val prefs: Map<String, String>, val noBackup: Map<String, String>, val channels: Set<String>)

    private fun stored() = Stored(prefsFiles(), noBackupFiles(), channels())

    /**
     * No preference changed; no file outside the telephony graph's directory and no channel other than the graph's was
     * added or changed (exactly nothing when [graphBuilt] already held before).
     */
    private fun assertStoredNothing(what: String, before: Stored, graphBuilt: Boolean) {
        val now = stored()
        assertEquals("$what: something was stored", before.prefs, now.prefs)
        assertFalse("$what: the shell has no shell prefs", app.getSharedPreferences("shell", 0).all.isNotEmpty())
        if (graphBuilt) {
            assertEquals("$what: a file under no_backup", before.noBackup, now.noBackup)
            assertEquals("$what: a notification channel", before.channels, now.channels)
        } else {
            assertEquals("$what: a file outside the telephony graph's", before.noBackup.filterKeys { !it.startsWith("telephony/") },
                now.noBackup.filterKeys { !it.startsWith("telephony/") })
            assertTrue("$what: channels ${now.channels}", (now.channels - before.channels).all { it in graphChannels })
        }
        assertTrue("$what: a notification was posted", shadowOf(notifications).allNotifications.isEmpty())
    }

    private fun assertNothingHappened(what: String, logBefore: List<String>, before: Stored, graphBuilt: Boolean) {
        assertNull("$what: a service was started", shadowOf(app).nextStartedService)
        val state = controller.state.value
        assertEquals("$what: the controller's log", logBefore, state.log)
        assertNull("$what: last error", state.lastError)
        assertEquals("$what: phase", LinkTestController.Phase.IDLE, state.phase)
        assertFalse("$what: running", controller.isRunning)
        assertNull("$what: a pairing was made", controller.pairing)
        assertFalse("$what: the unauthenticated opt-in", controller.allowUnauthenticated)
        assertNull("$what: an L2CAP probe plan", controller.l2capProbe)
        assertEquals("$what: fixture keys", LinkTestController.Auth.NONE, controller.authFor(LinkTestController.Mode.SESSION))
        assertEquals("$what: Cancel pressed", 0, cancels)
        assertEquals("$what: Unpair pressed", 0, unpairs)
        assertStoredNothing(what, before, graphBuilt)
    }

    private fun check(permissions: Boolean, graphBuilt: Boolean = false) {
        if (permissions) shadowOf(app).grantPermissions(*LinkTestController.REQUIRED_PERMISSIONS)
        else shadowOf(app).denyPermissions(*LinkTestController.REQUIRED_PERMISSIONS)
        if (graphBuilt) app.telephonyGraph() // as the dial pad, the router or a pairing's start-up clean-up would
        val log = controller.state.value.log
        val prefs = stored()
        val intent = everything()
        val keys = intent.extras!!.keySet().toSet()
        assertTrue("every MainActivity extra is sent: $keys", keys.containsAll(mainExtras + fixtureExtras + batteryExtras))
        assertTrue("sc_pairing_open is among them", MainActivity.EXTRA_PAIRING_OPEN in keys)

        val ac = Robolectric.buildActivity(ShellActivity::class.java, intent).setup()
        assertFalse("the shell runs in this variant", ac.get().isFinishing)
        assertNothingHappened("fresh launch (permissions $permissions)", log, prefs, graphBuilt)
        assertEquals("the intent keeps its extras", keys, ac.get().intent.extras!!.keySet().toSet())

        ac.newIntent(everything()) // am start --activity-single-top into the running shell
        assertNothingHappened("launch into the running shell (permissions $permissions)", log, prefs, graphBuilt)

        val saved = Bundle()
        ac.pause().saveInstanceState(saved).stop().destroy()
        Robolectric.buildActivity(ShellActivity::class.java, everything()).setup(saved)
        assertNothingHappened("recreation (permissions $permissions)", log, prefs, graphBuilt)

        // The window is not secure while no pairing code is shown (QrCard sets it only with a code on screen).
        val again = Robolectric.buildActivity(ShellActivity::class.java, everything()).setup().get()
        assertEquals(0, again.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE)
    }

    @Test
    fun withoutBluetoothPermissionsNothingHappens() = check(permissions = false)

    @Test
    fun withBluetoothPermissionsNothingHappens() = check(permissions = true)

    @Test
    fun withTheTelephonyGraphBuiltALaunchStoresNothingAtAll() = check(permissions = true, graphBuilt = true)

    @Test
    fun aLaunchBuildsTheTelephonyGraphAsTheKDocSays() {
        // The relaxed comparison above is not vacuous: a fresh launch does build the graph (its key file and channels).
        assertTrue(noBackupFiles().keys.none { it.startsWith("telephony/") })
        Robolectric.buildActivity(ShellActivity::class.java, Intent(app, ShellActivity::class.java)).setup()
        assertTrue("${noBackupFiles().keys}", noBackupFiles().keys.any { it.startsWith("telephony/") })
        assertEquals(graphChannels, channels())
    }
}
