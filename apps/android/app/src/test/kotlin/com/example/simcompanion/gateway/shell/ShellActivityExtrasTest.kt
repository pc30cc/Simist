package com.example.simcompanion.gateway.shell

import android.app.Application
import android.content.Intent
import android.os.Bundle
import android.view.WindowManager
import com.example.simcompanion.gateway.BuildConfig
import com.example.simcompanion.gateway.MainActivity
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.gateway.link.NoiseFixture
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
 * MainActivity launch extra and the noise-fixture extras, at a fresh start, into the running activity and at a
 * recreation, with the Bluetooth permissions granted or not, it starts no service, opens no pairing window, presses
 * no Cancel or Unpair, sets no debug opt-in, probe plan or fixture key, sends no synthetic event (the controller's log
 * and last error stay as they were) and stores nothing; the intent keeps its extras (nothing reads and removes them).
 * The launch commands stay MainActivity's (MainActivityLaunchCommandsTest). Development debug builds only: other
 * variants do not declare the shell. Synthetic fixture values, made for this test.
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

    private fun noProcess() {
        LinkTestController::class.java.getDeclaredField("instance").apply { isAccessible = true }.set(null, null)
    }

    @Before
    fun setUp() {
        assumeTrue("the shell exists in development debug builds only", BuildConfig.FLAVOR == "development" && BuildConfig.DEBUG)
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
    }

    private fun prefsFiles(): Map<String, String> =
        File(app.applicationInfo.dataDir, "shared_prefs").listFiles().orEmpty().associate { it.name to it.readText() }

    private fun assertNothingHappened(what: String, logBefore: List<String>, prefsBefore: Map<String, String>) {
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
        assertEquals("$what: something was stored", prefsBefore, prefsFiles())
        assertFalse("$what: the shell has no shell prefs", app.getSharedPreferences("shell", 0).all.isNotEmpty())
    }

    private fun check(permissions: Boolean) {
        if (permissions) shadowOf(app).grantPermissions(*LinkTestController.REQUIRED_PERMISSIONS)
        else shadowOf(app).denyPermissions(*LinkTestController.REQUIRED_PERMISSIONS)
        val log = controller.state.value.log
        val prefs = prefsFiles()
        val intent = everything()
        val keys = intent.extras!!.keySet().toSet()
        assertTrue("every MainActivity extra is sent: $keys", keys.containsAll(mainExtras + fixtureExtras))
        assertTrue("sc_pairing_open is among them", MainActivity.EXTRA_PAIRING_OPEN in keys)

        val ac = Robolectric.buildActivity(ShellActivity::class.java, intent).setup()
        assertFalse("the shell runs in this variant", ac.get().isFinishing)
        assertNothingHappened("fresh launch (permissions $permissions)", log, prefs)
        assertEquals("the intent keeps its extras", keys, ac.get().intent.extras!!.keySet().toSet())

        ac.newIntent(everything()) // am start --activity-single-top into the running shell
        assertNothingHappened("launch into the running shell (permissions $permissions)", log, prefs)

        val saved = Bundle()
        ac.pause().saveInstanceState(saved).stop().destroy()
        Robolectric.buildActivity(ShellActivity::class.java, everything()).setup(saved)
        assertNothingHappened("recreation (permissions $permissions)", log, prefs)

        // The window is not secure while no pairing code is shown (QrCard sets it only with a code on screen).
        val again = Robolectric.buildActivity(ShellActivity::class.java, everything()).setup().get()
        assertEquals(0, again.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE)
    }

    @Test
    fun withoutBluetoothPermissionsNothingHappens() = check(permissions = false)

    @Test
    fun withBluetoothPermissionsNothingHappens() = check(permissions = true)
}
