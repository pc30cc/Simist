package com.example.simcompanion.gateway.link

import android.app.Application
import android.content.Intent
import com.example.simcompanion.gateway.pairing.FakeAndroidKeyStore
import com.example.simcompanion.gateway.pairing.storeSyntheticGatewayTrust
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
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

    /** LinkTestController is process-wide; Robolectric keeps static state between tests. */
    private fun noProcess() {
        LinkTestController::class.java.getDeclaredField("instance").apply { isAccessible = true }.set(null, null)
    }

    @After
    fun tearDown() {
        noProcess()
        FakeAndroidKeyStore.uninstall()
    }

    /**
     * S7 F3: the trust file exists from the gateway's first start on (its own key), paired or not. An update or a reboot
     * of a gateway that never paired (a record without a companion) starts nothing, whatever the permissions.
     */
    @Test
    fun aStoredRecordWithoutACompanionStartsNothing() {
        FakeAndroidKeyStore.install()
        noProcess()
        storeSyntheticGatewayTrust(app, peer = null)
        shadowOf(app).grantPermissions(*LinkTestController.REQUIRED_PERMISSIONS)
        assertEquals(false, BootReceiver.pairingStored(app, permissionsGranted = true))
        for (action in listOf(Intent.ACTION_MY_PACKAGE_REPLACED, Intent.ACTION_BOOT_COMPLETED)) {
            BootReceiver().onReceive(app, Intent(action))
            assertNull(action, shadowOf(app).nextStartedService)
        }
    }

    /** With a paired companion and the permissions, an update starts the session service (the iPhone reconnects). */
    @Test
    fun aStoredCompanionStartsTheSession() {
        FakeAndroidKeyStore.install()
        noProcess()
        storeSyntheticGatewayTrust(app, peer = ByteArray(32) { 0x33 })
        shadowOf(app).grantPermissions(*LinkTestController.REQUIRED_PERMISSIONS)
        assertEquals(true, BootReceiver.pairingStored(app, permissionsGranted = true))
        BootReceiver().onReceive(app, Intent(Intent.ACTION_MY_PACKAGE_REPLACED))
        val started = shadowOf(app).nextStartedService
        assertNotNull("the session service", started)
        assertEquals(LinkTestService::class.java.name, started!!.component?.className)
    }

    /** Without the permissions the sealed record is not opened: the line names the permissions, as before. */
    @Test
    fun withoutThePermissionsTheRecordIsNotOpened() {
        File(app.noBackupFilesDir, "trust-v1.bin").writeBytes(byteArrayOf(1)) // would not open: never read here
        assertEquals(true, BootReceiver.pairingStored(app, permissionsGranted = false))
        assertEquals(
            BootReceiver.Decision.NO_PERMISSIONS,
            BootReceiver.decide(BootReceiver.pairingStored(app, permissionsGranted = false), permissionsGranted = false),
        )
    }

    @Test
    fun anotherActionIsIgnored() {
        File(app.noBackupFilesDir, "trust-v1.bin").writeBytes(byteArrayOf(1))
        shadowOf(app).grantPermissions(*LinkTestController.REQUIRED_PERMISSIONS)
        BootReceiver().onReceive(app, Intent(Intent.ACTION_LOCKED_BOOT_COMPLETED))
        assertNull(shadowOf(app).nextStartedService)
    }
}
