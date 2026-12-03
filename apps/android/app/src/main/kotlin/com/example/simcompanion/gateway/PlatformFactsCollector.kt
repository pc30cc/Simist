package com.example.simcompanion.gateway

import android.Manifest
import android.app.role.RoleManager
import android.bluetooth.BluetoothManager
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import com.example.simcompanion.core.capability.AndroidPlatformFacts

/**
 * Reads platform facts WITHOUT requesting anything: no permission prompts, no role requests,
 * no radio operations. Any fact that cannot be read safely is reported as null (unknown).
 */
class PlatformFactsCollector(private val context: Context) {

    /** Permissions later work packages may need; checked only to display current state. */
    val plannedPermissions: List<String> = listOf(
        Manifest.permission.BLUETOOTH_ADVERTISE,
        Manifest.permission.BLUETOOTH_CONNECT,
        Manifest.permission.BLUETOOTH_SCAN,
        Manifest.permission.RECEIVE_SMS,
        Manifest.permission.SEND_SMS,
        Manifest.permission.READ_SMS,
        Manifest.permission.READ_PHONE_STATE,
        Manifest.permission.CALL_PHONE,
        Manifest.permission.ANSWER_PHONE_CALLS,
        Manifest.permission.RECORD_AUDIO,
        Manifest.permission.POST_NOTIFICATIONS,
    )

    fun collect(): AndroidPlatformFacts {
        val pm = context.packageManager
        val adapter = context.getSystemService(BluetoothManager::class.java)?.adapter
        val roles = context.getSystemService(RoleManager::class.java)

        return AndroidPlatformFacts(
            sdkInt = Build.VERSION.SDK_INT,
            hasBluetoothLe = pm.hasSystemFeature(PackageManager.FEATURE_BLUETOOTH_LE),
            bluetoothAdapterPresent = adapter != null,
            bluetoothEnabled = safely { adapter?.isEnabled },
            bleMultipleAdvertisementSupported = safely { adapter?.isMultipleAdvertisementSupported },
            hasTelephonyCalling = pm.hasSystemFeature(PackageManager.FEATURE_TELEPHONY_CALLING),
            hasTelephonyMessaging = pm.hasSystemFeature(PackageManager.FEATURE_TELEPHONY_MESSAGING),
            hasTelephonySubscription = pm.hasSystemFeature(PackageManager.FEATURE_TELEPHONY_SUBSCRIPTION),
            hasWifi = pm.hasSystemFeature(PackageManager.FEATURE_WIFI),
            hasWifiAware = pm.hasSystemFeature(PackageManager.FEATURE_WIFI_AWARE),
            dialerRoleAvailable = safely { roles?.isRoleAvailable(RoleManager.ROLE_DIALER) },
            dialerRoleHeld = safely { roles?.isRoleHeld(RoleManager.ROLE_DIALER) },
            smsRoleAvailable = safely { roles?.isRoleAvailable(RoleManager.ROLE_SMS) },
            smsRoleHeld = safely { roles?.isRoleHeld(RoleManager.ROLE_SMS) },
            captureAudioOutputGranted = granted(CAPTURE_AUDIO_OUTPUT),
            grantedPermissions = plannedPermissions.filter(::granted).toSet(),
        )
    }

    private fun granted(permission: String): Boolean =
        context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    private inline fun <T> safely(block: () -> T?): T? =
        try {
            block()
        } catch (_: SecurityException) {
            null
        }

    companion object {
        // Not exposed as Manifest.permission constant for apps; documented in S01.
        const val CAPTURE_AUDIO_OUTPUT = "android.permission.CAPTURE_AUDIO_OUTPUT"
    }
}
