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

/** ADR-0009 decision 9: after a reboot the session service starts only with a stored pairing and the permissions. */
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

    @Test
    fun anotherActionIsIgnored() {
        File(app.noBackupFilesDir, "trust-v1.bin").writeBytes(byteArrayOf(1))
        shadowOf(app).grantPermissions(*LinkTestController.REQUIRED_PERMISSIONS)
        BootReceiver().onReceive(app, Intent(Intent.ACTION_LOCKED_BOOT_COMPLETED))
        assertNull(shadowOf(app).nextStartedService)
    }
}
