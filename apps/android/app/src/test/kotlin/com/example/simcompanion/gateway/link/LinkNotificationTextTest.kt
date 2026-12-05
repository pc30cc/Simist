package com.example.simcompanion.gateway.link

import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.link.LinkTestController.Auth
import com.example.simcompanion.gateway.link.LinkTestController.Mode
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** The link service's ongoing notification says what runs (PRIVACY_DATA_MAP RG8), in English and Persian; no content. */
@RunWith(RobolectricTestRunner::class)
class LinkNotificationTextTest {
    private val res get() = RuntimeEnvironment.getApplication().resources

    @Test fun thePairedSessionIsNeverCalledNotAuthenticated() {
        val paired = LinkTestService.notificationText(Mode.SESSION, Auth.NOISE_PAIRED_KEYS)
        assertEquals(R.string.link_notification_text_paired, paired)
        assertEquals(R.string.link_notification_title_paired, LinkTestService.notificationTitle(Mode.SESSION, Auth.NOISE_PAIRED_KEYS))
        assertFalse(res.getString(paired).contains("not authenticated", ignoreCase = true))
        assertTrue(res.getString(paired).contains("Authenticated"))
        assertFalse(res.getString(R.string.link_notification_title_paired).contains("test", ignoreCase = true))
        // Debug fixture keys are a debug test; only unauthenticated runs say "not authenticated".
        assertEquals(R.string.link_notification_text_fixture, LinkTestService.notificationText(Mode.SESSION, Auth.NOISE_FIXTURE_KEYS))
        assertFalse(res.getString(R.string.link_notification_text_fixture).contains("not authenticated"))
        for ((mode, auth) in listOf(Mode.ECHO to Auth.NONE, Mode.SESSION to Auth.NONE)) {
            assertEquals(R.string.link_test_notification_text, LinkTestService.notificationText(mode, auth))
            assertEquals(R.string.link_test_notification_title, LinkTestService.notificationTitle(mode, auth))
        }
        assertTrue(res.getString(R.string.link_test_notification_text).contains("not authenticated"))
    }

    @Test @Config(qualifiers = "fa")
    fun persianTextsSayTheSame() {
        val paired = res.getString(R.string.link_notification_text_paired)
        assertTrue("translated", paired.contains("احراز هویت"))
        assertFalse("never \"without authentication\"", paired.contains("بدون احراز هویت"))
        assertFalse(res.getString(R.string.link_notification_text_fixture).contains("بدون احراز هویت"))
        assertTrue(res.getString(R.string.link_test_notification_text).contains("بدون احراز هویت"))
        assertFalse(res.getString(R.string.link_notification_title_paired).contains("آزمون"))
    }
}
