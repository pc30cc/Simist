package com.example.simcompanion.core.capability

import com.example.simcompanion.protocol.v1.CapabilityId as WireCapabilityId
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

class AndroidCapabilityEvaluatorTest {
    private val typicalPhone = AndroidPlatformFacts(
        sdkInt = 36,
        hasBluetoothLe = true,
        bluetoothAdapterPresent = true,
        bluetoothEnabled = true,
        bleMultipleAdvertisementSupported = true,
        hasTelephonyCalling = true,
        hasTelephonyMessaging = true,
        hasTelephonySubscription = true,
        hasWifi = true,
        hasWifiAware = false,
        dialerRoleAvailable = true,
        dialerRoleHeld = false,
        smsRoleAvailable = true,
        smsRoleHeld = false,
        captureAudioOutputGranted = false,
        grantedPermissions = emptySet(),
    )

    private fun List<CapabilityAssessment>.of(id: CapabilityId) = single { it.id == id }

    @Test
    fun everyFlagIsReportedExactlyOnce() {
        val r = AndroidCapabilityEvaluator.evaluate(typicalPhone)
        assertEquals(CapabilityId.entries.toSet(), r.map { it.id }.toSet())
        assertEquals(CapabilityId.entries.size, r.size)
    }

    @Test
    fun diagnosticsOnlyBuildNeverClaimsAWorkingFeature() {
        val r = AndroidCapabilityEvaluator.evaluate(typicalPhone)
        assertTrue(r.none { it.state == CapabilityState.PREREQUISITES_PRESENT })
        assertEquals(CapabilityState.NOT_IMPLEMENTED, r.of(CapabilityId.SMS_SEND).state)
        assertEquals(CapabilityState.NOT_IMPLEMENTED, r.of(CapabilityId.LOCAL_TRANSPORT).state)
    }

    @Test
    fun cellularAudioIsUnavailableForStoreAppsWithSources() {
        val r = AndroidCapabilityEvaluator.evaluate(typicalPhone)
        val down = r.of(CapabilityId.CELLULAR_AUDIO_DOWNLINK)
        assertEquals(CapabilityState.UNAVAILABLE, down.state)
        assertTrue("permission_reserved_for_system:CAPTURE_AUDIO_OUTPUT" in down.findings)
        assertEquals(listOf("S01", "S02"), down.sourceIds)
        val up = r.of(CapabilityId.CELLULAR_AUDIO_UPLINK)
        assertEquals(CapabilityState.UNAVAILABLE, up.state)
        assertEquals(
            listOf("no_public_uplink_injection_api_found", "injection_api_system_only:CALL_AUDIO_INTERCEPTION"),
            up.findings,
        )
        assertEquals(listOf("S03", "S36"), up.sourceIds)
    }

    @Test
    fun uplinkInjectionNeverCitesTheCapturePermission() {
        // Capture and injection are separate problems (E01, ADR-0006): the capture permission is
        // neither the reason injection is unavailable nor evidence that it is available.
        val up = AndroidCapabilityEvaluator.evaluate(typicalPhone).of(CapabilityId.CELLULAR_AUDIO_UPLINK)
        assertTrue(up.findings.none { "CAPTURE_AUDIO_OUTPUT" in it }, up.findings.toString())
        assertTrue("S01" !in up.sourceIds && "S02" !in up.sourceIds, up.sourceIds.toString())
    }

    @Test
    fun cellularAudioUplinkStaysUnavailableEvenIfCapturePermissionWereGranted() {
        // A capture grant is no uplink proof.
        val r = AndroidCapabilityEvaluator.evaluate(typicalPhone.copy(captureAudioOutputGranted = true))
        assertEquals(CapabilityState.NOT_IMPLEMENTED, r.of(CapabilityId.CELLULAR_AUDIO_DOWNLINK).state)
        val up = r.of(CapabilityId.CELLULAR_AUDIO_UPLINK)
        assertEquals(CapabilityState.UNAVAILABLE, up.state)
        assertTrue("no_public_uplink_injection_api_found" in up.findings)
    }

    @Test
    fun missingHardwareIsUnavailableNotNotImplemented() {
        val tablet = typicalPhone.copy(hasTelephonyCalling = false, hasTelephonyMessaging = false, hasTelephonySubscription = false)
        val r = AndroidCapabilityEvaluator.evaluate(tablet)
        listOf(CapabilityId.SMS_SEND, CapabilityId.CALL_ANSWER, CapabilityId.DTMF, CapabilityId.DUAL_SIM_SELECT).forEach {
            assertEquals(CapabilityState.UNAVAILABLE, r.of(it).state, it.name)
        }
    }

    @Test
    fun noBlePeripheralSupportBlocksTransport() {
        val r = AndroidCapabilityEvaluator.evaluate(typicalPhone.copy(bleMultipleAdvertisementSupported = false))
        assertEquals(CapabilityState.UNAVAILABLE, r.of(CapabilityId.LOCAL_TRANSPORT).state)
        assertTrue("ble_peripheral_advertising_unsupported" in r.of(CapabilityId.LOCAL_TRANSPORT).findings)
    }

    @Test
    fun unknownAdvertisingSupportIsNotTreatedAsSupported() {
        val r = AndroidCapabilityEvaluator.evaluate(typicalPhone.copy(bleMultipleAdvertisementSupported = null))
        val t = r.of(CapabilityId.LOCAL_TRANSPORT)
        assertFalse(t.state == CapabilityState.PREREQUISITES_PRESENT)
        assertTrue("ble_peripheral_advertising_unknown" in t.findings)
    }

    @Test
    fun belowMinimumSdkIsUnavailable() {
        val r = AndroidCapabilityEvaluator.evaluate(typicalPhone.copy(sdkInt = 32))
        assertTrue(r.filter { it.state != CapabilityState.NOT_APPLICABLE_ON_THIS_DEVICE }.all { it.state == CapabilityState.UNAVAILABLE })
    }

    @Test
    fun implementedFlagWithoutPathChecksIsUnknownNotPresent() {
        val r = AndroidCapabilityEvaluator.evaluate(typicalPhone, BuildImplementation(setOf(CapabilityId.SMS_SEND)))
        assertEquals(CapabilityState.UNKNOWN, r.of(CapabilityId.SMS_SEND).state)
    }

    @Test
    fun iosOnlyFlagsAreNotApplicable() {
        val r = AndroidCapabilityEvaluator.evaluate(typicalPhone)
        assertEquals(CapabilityState.NOT_APPLICABLE_ON_THIS_DEVICE, r.of(CapabilityId.IOS_FORCE_QUIT_RECOVERY).state)
    }

    @Test
    fun domainEnumMatchesWireSchema() {
        val wire = WireCapabilityId.entries.filter { it != WireCapabilityId.UNRECOGNIZED && it != WireCapabilityId.CAPABILITY_ID_UNSPECIFIED }
        assertEquals(wire.map { it.name.removePrefix("CAPABILITY_ID_") }, CapabilityId.entries.map { it.name })
        // Ordinal + 1 == wire number keeps mapping trivial and reviewable.
        CapabilityId.entries.forEach { assertEquals(it.ordinal + 1, WireCapabilityId.valueOf("CAPABILITY_ID_${it.name}").number) }
    }
}
