package com.example.simcompanion.gateway

import android.app.Application
import android.content.Intent
import android.os.Bundle
import com.example.simcompanion.gateway.link.LinkTestController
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
import org.robolectric.android.controller.ActivityController

/**
 * What a launch leaves on MainActivity itself, next to its commands (MainActivityLaunchCommandsTest):
 * - `sc_pairing_allow_screenshot` is a setting, not a command: it lasts across a recreation through the saved state,
 *   also when the current intent (after a later `am start` without it) no longer carries it; an `am start` without it
 *   leaves it as it is, and a new activity starts with FLAG_SECURE (secureQr true).
 * - The link test tab a launch selects is selected at that launch only: a recreation keeps the tab shown before it.
 * The tests run the development debug variant (BuildConfig.DEBUG true); a release build ignores the setting.
 */
@RunWith(RobolectricTestRunner::class)
class MainActivityLaunchSettingsTest {
    private val app: Application get() = RuntimeEnvironment.getApplication()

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

    private fun plain() = Intent(app, MainActivity::class.java)

    /** `--ez sc_pairing_allow_screenshot <allow>`. */
    private fun screenshots(allow: Boolean) = plain().putExtra(MainActivity.EXTRA_PAIRING_ALLOW_SCREENSHOT, allow)

    /** Android's relaunch of [ac] in the same process with its current intent (setIntent) and the saved state. */
    private fun relaunch(ac: ActivityController<MainActivity>): ActivityController<MainActivity> {
        val current = ac.get().intent
        val saved = Bundle()
        ac.pause().saveInstanceState(saved).stop().destroy()
        return Robolectric.buildActivity(MainActivity::class.java, current).setup(saved)
    }

    @Test
    fun withoutTheExtraTheQrIsSecure() {
        val ac = Robolectric.buildActivity(MainActivity::class.java, plain()).setup()
        assertTrue(ac.get().secureQr)
        ac.recreate()
        assertTrue(ac.get().secureQr)
    }

    @Test
    fun theSettingOfAFreshLaunchLastsAcrossARecreationAndARestore() {
        val ac = Robolectric.buildActivity(MainActivity::class.java, screenshots(true)).setup()
        assertFalse(ac.get().secureQr)
        ac.recreate()
        assertFalse("a configuration change keeps it", ac.get().secureQr)
        val saved = Bundle()
        ac.pause().saveInstanceState(saved).stop().destroy()
        newProcess()
        val restored = Robolectric.buildActivity(MainActivity::class.java, screenshots(true)).setup(saved)
        assertFalse("a restore after process death keeps it", restored.get().secureQr)
    }

    @Test
    fun aRecreationKeepsTheSettingWhenTheCurrentIntentNoLongerCarriesIt() {
        val ac = Robolectric.buildActivity(MainActivity::class.java, plain()).setup()
        ac.newIntent(screenshots(true)) // gw Q5 … --ez sc_pairing_allow_screenshot true
        assertFalse(ac.get().secureQr)
        ac.newIntent(plain().putExtra(MainActivity.EXTRA_PAIRING_CANCEL, true)) // gw Q5-cancel: no screenshot extra
        assertFalse("an am start without the extra leaves it", ac.get().secureQr)
        assertFalse(ac.get().intent.hasExtra(MainActivity.EXTRA_PAIRING_ALLOW_SCREENSHOT))
        val again = relaunch(ac)
        assertFalse("the recreation keeps it from the saved state, not the current intent", again.get().secureQr)
    }

    @Test
    fun anAmStartWithTheExtraFalseMakesTheQrSecureAgain() {
        val ac = Robolectric.buildActivity(MainActivity::class.java, screenshots(true)).setup()
        assertFalse(ac.get().secureQr)
        ac.newIntent(screenshots(false))
        assertTrue(ac.get().secureQr)
        ac.recreate()
        assertTrue(ac.get().secureQr)
    }

    @Test
    fun aNewActivityStartsSecure() {
        val first = Robolectric.buildActivity(MainActivity::class.java, screenshots(true)).setup()
        assertFalse(first.get().secureQr)
        first.get().finish()
        first.pause().stop().destroy()
        // A relaunch from Recents gets the task's base intent again (here the first launch's) but acts on none of it.
        val fromRecents = screenshots(true).addFlags(Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY)
        val second = Robolectric.buildActivity(MainActivity::class.java, fromRecents).setup()
        assertTrue(second.get().secureQr)
        second.get().finish()
        second.pause().stop().destroy()
        assertTrue(Robolectric.buildActivity(MainActivity::class.java, plain()).setup().get().secureQr)
    }

    @Test
    fun aLinkTestLaunchSelectsTheLinkTabOnceARecreationKeepsTheTabShown() {
        val ac = Robolectric.buildActivity(MainActivity::class.java, plain().putExtra(MainActivity.EXTRA_LINK_TEST, true)).setup()
        assertEquals("the launch shows the link test", 1, ac.get().tab)
        ac.get().tab = 0 // the person taps Diagnostics
        ac.recreate()
        assertEquals("the recreation keeps Diagnostics", 0, ac.get().tab)
        ac.newIntent(plain().putExtra(MainActivity.EXTRA_LINK_TEST, true))
        assertEquals("the next launch shows the link test", 1, ac.get().tab)
        ac.get().tab = 0
        assertEquals("after a launch into the running activity too", 0, relaunch(ac).get().tab)
    }
}
