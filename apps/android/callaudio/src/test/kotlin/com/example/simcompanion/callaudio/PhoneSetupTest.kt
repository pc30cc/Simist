package com.example.simcompanion.callaudio

import android.app.Application
import android.content.ComponentName
import android.content.Intent
import android.content.IntentFilter
import android.provider.Settings
import com.example.simcompanion.selfadb.enable.EnableGuide
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf

@RunWith(RobolectricTestRunner::class)
class PhoneSetupTest {
    private lateinit var app: Application

    @Before fun setUp() {
        app = RuntimeEnvironment.getApplication()
        shadowOf(app).checkActivities(true) // startActivity throws for an intent nothing handles, as on a phone
    }

    @Test fun theSwitchesAreReadAsTheyAreNeverGuessedOn() {
        val cr = app.contentResolver
        assertEquals(EnableGuide.Flag.UNKNOWN, PhoneSetup.flag(cr, PhoneSetup.ADB_WIFI_ENABLED))
        Settings.Global.putString(cr, PhoneSetup.ADB_WIFI_ENABLED, "1")
        assertEquals(EnableGuide.Flag.ON, PhoneSetup.flag(cr, PhoneSetup.ADB_WIFI_ENABLED))
        Settings.Global.putString(cr, PhoneSetup.ADB_WIFI_ENABLED, "0")
        assertEquals(EnableGuide.Flag.OFF, PhoneSetup.flag(cr, PhoneSetup.ADB_WIFI_ENABLED))
        Settings.Global.putString(cr, PhoneSetup.ADB_WIFI_ENABLED, "2")
        assertEquals(EnableGuide.Flag.UNKNOWN, PhoneSetup.flag(cr, PhoneSetup.ADB_WIFI_ENABLED))
    }

    @Test fun factsFeedTheGuide() {
        val cr = app.contentResolver
        Settings.Global.putString(cr, Settings.Global.DEVELOPMENT_SETTINGS_ENABLED, "1")
        Settings.Global.putString(cr, PhoneSetup.ADB_WIFI_ENABLED, "0")
        val f = PhoneSetup.facts(cr, paired = false, pairingActive = false)
        assertEquals(EnableGuide.SetupFacts(EnableGuide.Flag.ON, EnableGuide.Flag.OFF, paired = false, pairingActive = false), f)
        assertEquals(EnableGuide.SetupStep.ENABLE_WIRELESS_DEBUGGING, EnableGuide.step(f))
        Settings.Global.putString(cr, PhoneSetup.ADB_WIFI_ENABLED, "1")
        assertEquals(EnableGuide.SetupStep.OPEN_PAIRING, EnableGuide.step(PhoneSetup.facts(cr, paired = false, pairingActive = false)))
        assertEquals(EnableGuide.SetupStep.READY, EnableGuide.step(PhoneSetup.facts(cr, paired = true, pairingActive = false)))
    }

    @Test fun theTargetPageOpensInANewTask() {
        handle(EnableGuide.SettingsTarget.DEVELOPER_OPTIONS.action)
        handle(Settings.ACTION_SETTINGS)
        assertTrue(PhoneSetup.open(app, EnableGuide.SettingsTarget.DEVELOPER_OPTIONS))
        val started = shadowOf(app).nextStartedActivity
        assertEquals(EnableGuide.SettingsTarget.DEVELOPER_OPTIONS.action, started.action)
        assertTrue(started.flags and Intent.FLAG_ACTIVITY_NEW_TASK != 0)
        assertEquals("full screen unless asked", 0, started.flags and Intent.FLAG_ACTIVITY_LAUNCH_ADJACENT)
        assertEquals("the running Settings task unless asked", 0, started.flags and Intent.FLAG_ACTIVITY_MULTIPLE_TASK)
    }

    /** S7 F4: the pairing step opens Settings beside the app (split screen where the phone can), the fallback too. */
    @Test fun besideAsksForSplitScreenInANewTask() {
        handle(EnableGuide.SettingsTarget.DEVELOPER_OPTIONS.action)
        assertTrue(PhoneSetup.open(app, EnableGuide.SettingsTarget.DEVELOPER_OPTIONS, beside = true))
        val started = shadowOf(app).nextStartedActivity
        assertEquals(EnableGuide.SettingsTarget.DEVELOPER_OPTIONS.action, started.action)
        assertTrue(started.flags and Intent.FLAG_ACTIVITY_NEW_TASK != 0)
        assertTrue(started.flags and Intent.FLAG_ACTIVITY_LAUNCH_ADJACENT != 0)
        // A new Settings task even while Settings runs from the earlier steps (else it comes back full screen; probe 1).
        assertTrue(started.flags and Intent.FLAG_ACTIVITY_MULTIPLE_TASK != 0)

        handle(Settings.ACTION_SETTINGS)
        assertTrue(PhoneSetup.open(app, EnableGuide.SettingsTarget.DEVICE_INFO, beside = true))
        val fallback = shadowOf(app).nextStartedActivity
        assertEquals(Settings.ACTION_SETTINGS, fallback.action)
        assertTrue(fallback.flags and Intent.FLAG_ACTIVITY_LAUNCH_ADJACENT != 0)
        assertTrue(fallback.flags and Intent.FLAG_ACTIVITY_MULTIPLE_TASK != 0)
    }

    @Test fun aPhoneWithoutThatPageGetsTheMainSettingsPage() {
        handle(Settings.ACTION_SETTINGS)
        assertTrue(PhoneSetup.open(app, EnableGuide.SettingsTarget.DEVICE_INFO))
        assertEquals(Settings.ACTION_SETTINGS, shadowOf(app).nextStartedActivity.action)
    }

    @Test fun nothingToOpenIsReportedNotThrown() {
        assertFalse(PhoneSetup.open(app, EnableGuide.SettingsTarget.DEVICE_INFO))
        assertNull(shadowOf(app).nextStartedActivity)
    }

    /** Registers a Settings activity for [action] with Robolectric's package manager. */
    private fun handle(action: String) {
        val pm = shadowOf(app.packageManager)
        val component = ComponentName("com.android.settings", "com.android.settings.Fake${action.substringAfterLast('.')}")
        pm.addActivityIfNotPresent(component)
        pm.addIntentFilterForActivity(component, IntentFilter(action).apply { addCategory(Intent.CATEGORY_DEFAULT) })
    }
}
