package com.example.simcompanion.selfadb

import com.example.simcompanion.selfadb.helper.CaptureMethod
import com.example.simcompanion.selfadb.service.CallAudioCapability
import com.example.simcompanion.selfadb.service.CallAudioCard
import com.example.simcompanion.selfadb.service.CallAudioState
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Test

/** The honest status card (§7): composes the connection state with the per-phone capability verdict. */
class CallAudioCardTest {
    private val unknown = CallAudioCapability.Unknown
    private val offered = CallAudioCapability.Offered(setOf(CaptureMethod.INTERCEPT), emptySet())

    @Test fun `each connection state maps one-to-one when capability is unknown`() {
        assertEquals(CallAudioCard.NeedsSetup, CallAudioCard.of(CallAudioState.NEEDS_SETUP, unknown))
        assertEquals(CallAudioCard.Pairing, CallAudioCard.of(CallAudioState.PAIRING, unknown))
        assertEquals(CallAudioCard.Connecting, CallAudioCard.of(CallAudioState.CONNECTING, unknown))
        assertEquals(CallAudioCard.Degraded, CallAudioCard.of(CallAudioState.DEGRADED, unknown))
        assertEquals(CallAudioCard.DisconnectedAfterReboot, CallAudioCard.of(CallAudioState.DISCONNECTED_AFTER_REBOOT, unknown))
        assertEquals(CallAudioCard.Active, CallAudioCard.of(CallAudioState.ACTIVE, unknown))
    }

    @Test fun `capability unsupported overrides any connection state, carrying its reason`() {
        val noRoute = CallAudioCapability.Unsupported(CallAudioCapability.Reason.NO_ROUTE_OFFERED)
        val oldSdk = CallAudioCapability.Unsupported(CallAudioCapability.Reason.UNSUPPORTED_SDK)
        // Even mid-pairing or while serving, "this phone can't" wins.
        assertEquals(CallAudioCard.NotSupported(CallAudioCapability.Reason.NO_ROUTE_OFFERED), CallAudioCard.of(CallAudioState.PAIRING, noRoute))
        assertEquals(CallAudioCard.NotSupported(CallAudioCapability.Reason.UNSUPPORTED_SDK), CallAudioCard.of(CallAudioState.ACTIVE, oldSdk))
    }

    @Test fun `the lifecycle's own NOT_SUPPORTED reads as unsupported-sdk`() {
        assertEquals(
            CallAudioCard.NotSupported(CallAudioCapability.Reason.UNSUPPORTED_SDK),
            CallAudioCard.of(CallAudioState.NOT_SUPPORTED, unknown),
        )
    }

    @Test fun `active shows two-way for working, offered and unknown`() {
        assertEquals(CallAudioCard.Active, CallAudioCard.of(CallAudioState.ACTIVE, CallAudioCapability.Working))
        assertEquals(CallAudioCard.Active, CallAudioCard.of(CallAudioState.ACTIVE, offered))
        assertEquals(CallAudioCard.Active, CallAudioCard.of(CallAudioState.ACTIVE, unknown))
    }

    @Test fun `active with a downlink-only phone shows the downlink-only card`() {
        assertEquals(CallAudioCard.DownlinkOnly, CallAudioCard.of(CallAudioState.ACTIVE, CallAudioCapability.DownlinkOnly))
    }

    @Test fun `the downlink-only downgrade applies only while serving, not while connecting`() {
        assertEquals(CallAudioCard.Connecting, CallAudioCard.of(CallAudioState.CONNECTING, CallAudioCapability.DownlinkOnly))
        assertEquals(CallAudioCard.Degraded, CallAudioCard.of(CallAudioState.DEGRADED, CallAudioCapability.DownlinkOnly))
    }
}
