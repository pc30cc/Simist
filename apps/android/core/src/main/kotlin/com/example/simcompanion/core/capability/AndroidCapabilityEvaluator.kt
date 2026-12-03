package com.example.simcompanion.core.capability

/**
 * Platform facts gathered by the Android app (PlatformFactsCollector). Pure data so the
 * evaluation logic is host-testable. `null` means the fact could not be determined
 * (e.g. a SecurityException or a missing service) and must never be treated as `true`.
 */
data class AndroidPlatformFacts(
    val sdkInt: Int,
    val hasBluetoothLe: Boolean,
    val bluetoothAdapterPresent: Boolean,
    val bluetoothEnabled: Boolean?,
    val bleMultipleAdvertisementSupported: Boolean?,
    val hasTelephonyCalling: Boolean,
    val hasTelephonyMessaging: Boolean,
    val hasTelephonySubscription: Boolean,
    val hasWifi: Boolean,
    val hasWifiAware: Boolean,
    val dialerRoleAvailable: Boolean?,
    val dialerRoleHeld: Boolean?,
    val smsRoleAvailable: Boolean?,
    val smsRoleHeld: Boolean?,
    /** Result of checkSelfPermission for CAPTURE_AUDIO_OUTPUT (expected false for store apps, S01). */
    val captureAudioOutputGranted: Boolean,
    /** Runtime permissions currently granted, by full Manifest.permission name. */
    val grantedPermissions: Set<String>,
)

/**
 * Which capability code paths exist in this build. P00 builds implement none of the
 * product capabilities, so every product flag reports NOT_IMPLEMENTED unless a platform
 * prerequisite is already known to be missing or documented as unavailable.
 */
data class BuildImplementation(val implemented: Set<CapabilityId>) {
    companion object {
        val DIAGNOSTICS_ONLY = BuildImplementation(emptySet())
    }
}

object AndroidCapabilityEvaluator {
    const val MIN_SUPPORTED_SDK = 33 // provisional minimum, spec §05 (ADR required to change)

    private val IOS_ONLY = setOf(
        CapabilityId.IOS_LOCKED_DELIVERY,
        CapabilityId.IOS_SUSPENDED_DELIVERY,
        CapabilityId.IOS_FORCE_QUIT_RECOVERY,
        CapabilityId.AIRPODS_ROUTE,
    )

    fun evaluate(facts: AndroidPlatformFacts, build: BuildImplementation = BuildImplementation.DIAGNOSTICS_ONLY): List<CapabilityAssessment> =
        CapabilityId.entries.map { evaluateOne(it, facts, build) }

    private fun evaluateOne(id: CapabilityId, f: AndroidPlatformFacts, build: BuildImplementation): CapabilityAssessment {
        if (id in IOS_ONLY) return CapabilityAssessment(id, CapabilityState.NOT_APPLICABLE_ON_THIS_DEVICE)

        val missing = mutableListOf<String>()
        val sources = mutableListOf<String>()
        if (f.sdkInt < MIN_SUPPORTED_SDK) missing += "os_below_min_sdk:$MIN_SUPPORTED_SDK"

        when (id) {
            CapabilityId.LOCAL_TRANSPORT, CapabilityId.SECURE_PAIRING -> {
                if (!f.hasBluetoothLe) missing += "feature_missing:bluetooth_le"
                if (!f.bluetoothAdapterPresent) missing += "bluetooth_adapter_missing"
                when (f.bleMultipleAdvertisementSupported) {
                    false -> missing += "ble_peripheral_advertising_unsupported"
                    null -> Unit // unknown; reported via findings below if otherwise ok
                    true -> Unit
                }
            }
            CapabilityId.SMS_RECEIVE, CapabilityId.SMS_HISTORY_READ, CapabilityId.SMS_SEND -> {
                if (!f.hasTelephonyMessaging) missing += "feature_missing:telephony_messaging"
            }
            CapabilityId.CALL_STATE_OBSERVE, CapabilityId.CALL_ANSWER, CapabilityId.CALL_REJECT,
            CapabilityId.CALL_END, CapabilityId.CALL_OUTGOING, CapabilityId.DTMF -> {
                if (!f.hasTelephonyCalling) missing += "feature_missing:telephony_calling"
            }
            CapabilityId.DUAL_SIM_SELECT -> {
                if (!f.hasTelephonySubscription) missing += "feature_missing:telephony_subscription"
            }
            CapabilityId.CELLULAR_AUDIO_DOWNLINK, CapabilityId.CELLULAR_AUDIO_UPLINK -> {
                if (!f.hasTelephonyCalling) missing += "feature_missing:telephony_calling"
                // S01/S02: VOICE_CALL/VOICE_DOWNLINK/VOICE_UPLINK capture requires
                // CAPTURE_AUDIO_OUTPUT, reserved for system components / pre-installed apps.
                // Uplink injection has no documented third-party API (UNKNOWN -> treated as
                // unavailable until evidence shows otherwise). Never infer from mic/speaker access.
                if (!f.captureAudioOutputGranted) {
                    missing += "permission_reserved_for_system:CAPTURE_AUDIO_OUTPUT"
                    sources += listOf("S01", "S02")
                }
                if (id == CapabilityId.CELLULAR_AUDIO_UPLINK) {
                    missing += "no_documented_third_party_uplink_injection_api"
                    sources += "S03"
                }
            }
            CapabilityId.LOCAL_MEDIA_TRANSPORT, CapabilityId.BLE_AUDIO_TRANSPORT -> {
                if (!f.hasBluetoothLe) missing += "feature_missing:bluetooth_le"
            }
            CapabilityId.ANDROID_REBOOT_RECOVERY -> Unit
            CapabilityId.LOCAL_WIFI -> if (!f.hasWifi) missing += "feature_missing:wifi"
            CapabilityId.WIFI_AWARE -> if (!f.hasWifiAware) missing += "feature_missing:wifi_aware"
            CapabilityId.IOS_LOCKED_DELIVERY, CapabilityId.IOS_SUSPENDED_DELIVERY,
            CapabilityId.IOS_FORCE_QUIT_RECOVERY, CapabilityId.AIRPODS_ROUTE -> Unit
        }

        if (missing.isNotEmpty()) return CapabilityAssessment(id, CapabilityState.UNAVAILABLE, missing, sources.distinct())
        if (id !in build.implemented) return CapabilityAssessment(id, CapabilityState.NOT_IMPLEMENTED, unknownFindings(id, f))

        // Implemented-path checks (role/permission/user action) are added together with the
        // corresponding feature work packages (B03, C01, C02). Until then an implemented flag
        // can at most report UNKNOWN, never PREREQUISITES_PRESENT by default.
        return CapabilityAssessment(id, CapabilityState.UNKNOWN, listOf("implemented_path_checks_missing"))
    }

    private fun unknownFindings(id: CapabilityId, f: AndroidPlatformFacts): List<String> = buildList {
        if ((id == CapabilityId.LOCAL_TRANSPORT || id == CapabilityId.SECURE_PAIRING) && f.bleMultipleAdvertisementSupported == null) {
            add("ble_peripheral_advertising_unknown")
        }
        if (id == CapabilityId.LOCAL_TRANSPORT && f.bluetoothEnabled == false) add("bluetooth_off")
    }
}
