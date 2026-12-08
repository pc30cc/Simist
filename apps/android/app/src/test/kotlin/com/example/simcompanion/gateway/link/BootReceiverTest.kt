package com.example.simcompanion.gateway.link

import android.app.Application
import android.content.Intent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import java.io.File

/**
 * ADR-0009 decision 9: after a reboot (and, owner handover 2026-12-08, after an update of this app) the session service
 * starts only with a stored pairing and the permissions.
 */
@RunWith(RobolectricTestRunner::class)
class BootReceiverTest {
    private val app: Application get() = RuntimeEnvironment.getApplication()

    @Test
    fun decisionNeedsAPairingAndThePermissions() {
        assertEquals(BootReceiver.Decision.NO_PAIRING, BootReceiver.decide(pairingStored = false, permissionsGranted = true))
        assertEquals(BootReceiver.Decision.NO_PAIRING, BootReceiver.decide(pairingStored = false, permissionsGranted = false))
        assertEquals(BootReceiver.Decision.NO_PERMISSIONS, BootReceiver.decide(pairingStored = true, permissionsGranted = false))
        assertEquals(BootReceiver.Decision.START, BootReceiver.decide(pairingStored = true, permissionsGranted = true))
    }

    @Test
    fun withoutAPairingNothingStarts() {
        shadowOf(app).grantPermissions(*LinkTestController.REQUIRED_PERMISSIONS)
        BootReceiver().onReceive(app, Intent(Intent.ACTION_BOOT_COMPLETED))
        assertNull(shadowOf(app).nextStartedService)
    }

    @Test
    fun withAPairingButNoPermissionsNothingStarts() {
        File(app.noBackupFilesDir, "trust-v1.bin").writeBytes(byteArrayOf(1)) // presence only; never read here
        BootReceiver().onReceive(app, Intent(Intent.ACTION_BOOT_COMPLETED))
        assertNull(shadowOf(app).nextStartedService)
    }

    /** The B10 report reads "start: after boot"; an app update says so instead (owner handover 2026-12-08). */
    @Test
    fun linesNameWhatWokeTheReceiver() {
        assertEquals(
            "start: after boot, pairing stored and Bluetooth permissions granted: starting the LK1 session service",
            BootReceiver.Decision.START.line,
        )
        assertEquals("start: after boot skipped: no pairing stored", BootReceiver.Decision.NO_PAIRING.line)
        assertEquals(
            "start: after app update, pairing stored and Bluetooth permissions granted: starting the LK1 session service",
            BootReceiver.Decision.START.lineAfter(BootReceiver.Trigger.APP_UPDATE),
        )
        assertEquals(
            "start: after app update skipped: Bluetooth permissions not granted",
            BootReceiver.Decision.NO_PERMISSIONS.lineAfter(BootReceiver.Trigger.APP_UPDATE),
        )
    }

    @Test
    fun anAppUpdateWithoutAPairingStartsNothing() {
        shadowOf(app).grantPermissions(*LinkTestController.REQUIRED_PERMISSIONS)
        BootReceiver().onReceive(app, Intent(Intent.ACTION_MY_PACKAGE_REPLACED))
        assertNull(shadowOf(app).nextStartedService)
    }

    @Test
    fun anAppUpdateWithAPairingButNoPermissionsStartsNothing() {
        File(app.noBackupFilesDir, "trust-v1.bin").writeBytes(byteArrayOf(1))
        BootReceiver().onReceive(app, Intent(Intent.ACTION_MY_PACKAGE_REPLACED))
        assertNull(shadowOf(app).nextStartedService)
    }

    @Test
    fun anotherActionIsIgnored() {
        File(app.noBackupFilesDir, "trust-v1.bin").writeBytes(byteArrayOf(1))
        shadowOf(app).grantPermissions(*LinkTestController.REQUIRED_PERMISSIONS)
        BootReceiver().onReceive(app, Intent(Intent.ACTION_LOCKED_BOOT_COMPLETED))
        assertNull(shadowOf(app).nextStartedService)
    }
}
