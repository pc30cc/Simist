package com.example.simcompanion.gateway

import android.content.Intent
import com.example.simcompanion.gateway.link.LinkTestController.Mode
import com.example.simcompanion.gateway.link.NoiseFixture
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/**
 * The exported launcher's debug extras are honoured only in debug builds (PRIVACY_DATA_MAP RG6). `debug` stands for
 * `BuildConfig.DEBUG`, so the release rule is checked on the host; no release build was run.
 */
@RunWith(RobolectricTestRunner::class)
class LaunchExtrasTest {
    private val fixtureExtras = listOf(NoiseFixture.EXTRA_STATIC, NoiseFixture.EXTRA_PSK, NoiseFixture.EXTRA_PUBLIC,
        NoiseFixture.EXTRA_ATTEMPT)

    private fun launch(vararg extras: Pair<String, Any>) = Intent().apply {
        for ((k, v) in extras) when (v) {
            is Boolean -> putExtra(k, v)
            is String -> putExtra(k, v)
        }
    }

    @Test fun onlyADebugBuildStartsALinkTestFromALaunch() {
        val session = launch(MainActivity.EXTRA_LINK_TEST to true, MainActivity.EXTRA_LINK_MODE to "session")
        val echo = launch(MainActivity.EXTRA_LINK_TEST to true)
        val pairing = launch(MainActivity.EXTRA_PAIRING_OPEN to true)
        assertNull("another app cannot start the unauthenticated echo service", LaunchExtras.linkTestStart(false, echo))
        assertNull(LaunchExtras.linkTestStart(false, session))
        assertFalse(LaunchExtras.opensLinkTest(false, session))
        assertFalse(LaunchExtras.opensLinkTest(false, pairing))
        // Debug builds as before (the Mac device runs use debug builds).
        assertEquals(Mode.SESSION, LaunchExtras.linkTestStart(true, session))
        assertEquals(Mode.ECHO, LaunchExtras.linkTestStart(true, echo))
        assertNull(LaunchExtras.linkTestStart(true, launch()))
        assertNull(LaunchExtras.linkTestStart(true, launch(MainActivity.EXTRA_LINK_TEST to false)))
        assertTrue(LaunchExtras.opensLinkTest(true, session))
        assertTrue(LaunchExtras.opensLinkTest(true, pairing))
        assertFalse(LaunchExtras.opensLinkTest(true, launch()))
    }

    @Test fun onlyADebugBuildReadsFixtureKeysAndOtherBuildsDropThemUnread() {
        val key = "11".repeat(32)
        val keys = launch(NoiseFixture.EXTRA_STATIC to key, NoiseFixture.EXTRA_PSK to key, NoiseFixture.EXTRA_PUBLIC to key,
            NoiseFixture.EXTRA_ATTEMPT to "22".repeat(8))
        assertEquals(NoiseFixture.Outcome.Absent, LaunchExtras.noiseFixture(false, keys))
        assertTrue("removed from the intent, not left for a later read", fixtureExtras.none { keys.hasExtra(it) })
        // A debug build reads them: a malformed key is refused (not ignored).
        val bad = launch(NoiseFixture.EXTRA_STATIC to "zz", NoiseFixture.EXTRA_PSK to key)
        assertTrue(LaunchExtras.noiseFixture(true, bad) is NoiseFixture.Outcome.Invalid)
        assertTrue(fixtureExtras.none { bad.hasExtra(it) })
        assertEquals(NoiseFixture.Outcome.Absent, LaunchExtras.noiseFixture(true, launch()))
    }
}
