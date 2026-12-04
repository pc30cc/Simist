package com.example.simcompanion.core.capability

/**
 * Independent capability flags (master spec §03). Names mirror proto
 * `CapabilityId.CAPABILITY_ID_<NAME>`; CapabilityProtoMappingTest enforces that.
 */
enum class CapabilityId {
    LOCAL_TRANSPORT,
    SECURE_PAIRING,
    SMS_RECEIVE,
    SMS_HISTORY_READ,
    SMS_SEND,
    CALL_STATE_OBSERVE,
    CALL_ANSWER,
    CALL_REJECT,
    CALL_END,
    CALL_OUTGOING,
    DTMF,
    DUAL_SIM_SELECT,
    CELLULAR_AUDIO_DOWNLINK,
    CELLULAR_AUDIO_UPLINK,
    LOCAL_MEDIA_TRANSPORT,
    IOS_LOCKED_DELIVERY,
    IOS_SUSPENDED_DELIVERY,
    IOS_FORCE_QUIT_RECOVERY,
    ANDROID_REBOOT_RECOVERY,
    AIRPODS_ROUTE,
    LOCAL_WIFI,
    BLE_AUDIO_TRANSPORT,
    WIFI_AWARE,
    // Protocol minor 1 (WS-C): catalogue families without a 1.0 id. Same order as the wire enum (24..27).
    CONTACTS_READ,
    CALL_LOG_READ,
    USSD,
    L2CAP_CHANNEL,
}

/**
 * Runtime state computed on-device. There is intentionally no "verified/supported" value:
 * API presence is never evidence that a feature works (spec §01 status vocabulary, §09).
 * Functional verification lives in guided tests and evidence records.
 */
enum class CapabilityState {
    /** Hardware/OS lacks it, or primary sources document it as unavailable to this kind of app. */
    UNAVAILABLE,

    /** This build has no code path for the capability. */
    NOT_IMPLEMENTED,

    /** Implemented, but the user must act (e.g. turn Bluetooth on). */
    NEEDS_USER_ACTION,

    /** Implemented, but a role (default dialer/SMS) is required and not held. */
    NEEDS_ROLE,

    /** Implemented, but a runtime permission is missing. */
    NEEDS_PERMISSION,

    /** Local checks passed. NOT functionally verified. */
    PREREQUISITES_PRESENT,

    /** Not applicable on this platform (e.g. iOS lifecycle flags evaluated on Android). */
    NOT_APPLICABLE_ON_THIS_DEVICE,

    UNKNOWN,
}

/**
 * @param findings stable, non-localized keys explaining the state (e.g. "feature_missing:bluetooth_le").
 *   They are diagnostics keys, safe to show in a support bundle: no identifiers or personal data.
 * @param sourceIds primary-source ids from docs/SOURCES.md backing an UNAVAILABLE judgement.
 */
data class CapabilityAssessment(
    val id: CapabilityId,
    val state: CapabilityState,
    val findings: List<String> = emptyList(),
    val sourceIds: List<String> = emptyList(),
)
