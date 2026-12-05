package com.example.simcompanion.gateway.link

import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.link.LinkTestController.Auth
import com.example.simcompanion.gateway.link.LinkTestController.Mode
import com.example.simcompanion.protocol.PairingState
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

    /** Every pairing state but PAIRED, and no pairing at all: nothing is paired. */
    private val notPaired: List<PairingState?> = PairingState.entries.filter { it != PairingState.PAIRED } + null

    @Test fun thePairedSessionIsNeverCalledNotAuthenticated() {
        val paired = LinkTestService.notificationText(Mode.SESSION, Auth.NOISE_PAIRED_KEYS, PairingState.PAIRED)
        assertEquals(R.string.link_notification_text_paired, paired)
        assertEquals(R.string.link_notification_title_paired,
            LinkTestService.notificationTitle(Mode.SESSION, Auth.NOISE_PAIRED_KEYS, PairingState.PAIRED))
        assertFalse(res.getString(paired).contains("not authenticated", ignoreCase = true))
        assertTrue(res.getString(paired).contains("Authenticated"))
        assertFalse(res.getString(R.string.link_notification_title_paired).contains("test", ignoreCase = true))
        // Debug fixture keys are a debug test; only unauthenticated runs say "not authenticated".
        for (state in notPaired + PairingState.PAIRED) {
            assertEquals(R.string.link_notification_text_fixture, LinkTestService.notificationText(Mode.SESSION, Auth.NOISE_FIXTURE_KEYS, state))
            for ((mode, auth) in listOf(Mode.ECHO to Auth.NONE, Mode.SESSION to Auth.NONE)) {
                assertEquals(R.string.link_test_notification_text, LinkTestService.notificationText(mode, auth, state))
                assertEquals(R.string.link_test_notification_title, LinkTestService.notificationTitle(mode, auth, state))
            }
        }
        assertFalse(res.getString(R.string.link_notification_text_fixture).contains("not authenticated"))
        assertTrue(res.getString(R.string.link_test_notification_text).contains("not authenticated"))
    }

    @Test fun thePairedIphoneIsNamedOnlyWhileOneIsPaired() {
        // Before the first pairing, during a pairing attempt, after Unpair (REVOKED), with the trust unreadable: the
        // session runs on the pairing's keys, but no iPhone is paired.
        for (state in notPaired) {
            assertEquals("$state", R.string.link_notification_text_unpaired,
                LinkTestService.notificationText(Mode.SESSION, Auth.NOISE_PAIRED_KEYS, state))
            assertEquals("$state", R.string.link_notification_title_unpaired,
                LinkTestService.notificationTitle(Mode.SESSION, Auth.NOISE_PAIRED_KEYS, state))
        }
        val text = res.getString(R.string.link_notification_text_unpaired)
        val title = res.getString(R.string.link_notification_title_unpaired)
        assertTrue(text.contains("No iPhone is paired"))
        for (s in listOf(text, title)) {
            assertFalse(s, s.contains("the paired iPhone"))
            assertFalse(s, s.contains("Authenticated", ignoreCase = true))
            assertFalse(s, s.contains("test", ignoreCase = true))
        }
    }

    @Test @Config(qualifiers = "fa")
    fun persianTextsSayTheSame() {
        val paired = res.getString(R.string.link_notification_text_paired)
        assertTrue("translated", paired.contains("احراز هویت"))
        assertFalse("never \"without authentication\"", paired.contains("بدون احراز هویت"))
        assertFalse(res.getString(R.string.link_notification_text_fixture).contains("بدون احراز هویت"))
        assertTrue(res.getString(R.string.link_test_notification_text).contains("بدون احراز هویت"))
        assertFalse(res.getString(R.string.link_notification_title_paired).contains("آزمون"))
        // Not paired: says so, and claims neither authentication nor a paired iPhone.
        val unpaired = res.getString(R.string.link_notification_text_unpaired)
        val unpairedTitle = res.getString(R.string.link_notification_title_unpaired)
        assertTrue(unpaired.contains("هیچ آیفونی جفت نشده است"))
        assertTrue(unpairedTitle.contains("هیچ آیفونی جفت نشده است"))
        for (s in listOf(unpaired, unpairedTitle)) {
            assertFalse(s, s.contains("احراز هویت"))
            assertFalse(s, s.contains("آیفون جفت‌شده"))
            assertFalse(s, s.contains("آزمون"))
        }
    }
}
