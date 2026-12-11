package com.example.simcompanion.gateway.shell

import android.app.Activity
import android.content.Intent
import android.content.res.Configuration
import androidx.core.view.WindowCompat
import com.example.simcompanion.gateway.BuildConfig
import com.example.simcompanion.gateway.link.LinkTestController
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * The shell's system bars (owner decision D37: Android's own conventions): the activity draws edge to edge and the
 * status and navigation bar icons follow the phone's light or dark setting, dark icons over the light page and light
 * icons over the dark one, as Android's own apps; never the fixed light-on-dark icons of the earlier Nightglass page.
 * Development debug builds only: other variants do not declare the shell.
 */
@RunWith(RobolectricTestRunner::class)
class ShellSystemBarsTest {
    private fun noProcess() {
        LinkTestController::class.java.getDeclaredField("instance").apply { isAccessible = true }.set(null, null)
    }

    @Before
    fun setUp() {
        assumeTrue("the shell runs in this build", shellRuns(BuildConfig.PRODUCT, BuildConfig.DEBUG, BuildConfig.FLAVOR, BuildConfig.LINK_TEST_ENABLED))
        noProcess()
    }

    @After
    fun tearDown() = noProcess()

    private fun launch(): Activity {
        val app = RuntimeEnvironment.getApplication()
        val activity = Robolectric.buildActivity(ShellActivity::class.java, Intent(app, ShellActivity::class.java)).setup().get()
        assertFalse("the shell runs in this variant", activity.isFinishing)
        return activity
    }

    private fun assertBars(light: Boolean) {
        val activity = launch()
        val night = activity.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK
        assertEquals(if (light) Configuration.UI_MODE_NIGHT_NO else Configuration.UI_MODE_NIGHT_YES, night)
        val bars = WindowCompat.getInsetsController(activity.window, activity.window.decorView)
        assertEquals("dark status bar icons on a light page", light, bars.isAppearanceLightStatusBars)
        assertEquals("dark navigation bar icons on a light page", light, bars.isAppearanceLightNavigationBars)
    }

    @Test
    @Config(qualifiers = "notnight")
    fun aLightPhoneGetsDarkBarIcons() = assertBars(light = true)

    @Test
    @Config(qualifiers = "night")
    fun aDarkPhoneGetsLightBarIcons() = assertBars(light = false)
}
