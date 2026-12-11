package com.example.simcompanion.selfadb

import com.example.simcompanion.selfadb.helper.CaptureMethod
import com.example.simcompanion.selfadb.helper.FaultCode
import com.example.simcompanion.selfadb.helper.HelperMessage
import com.example.simcompanion.selfadb.helper.InjectMethod
import com.example.simcompanion.selfadb.helper.Opened
import com.example.simcompanion.selfadb.service.CallAudioCapability
import com.example.simcompanion.selfadb.service.CapabilityProbe
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Test

/**
 * The per-phone capability verdict (owner D41: no model allowlist). The verdict is worked out from what the helper
 * offers and what a real call opens, and only firms up on good news.
 */
class CallAudioCapabilityTest {
    private fun hello(capture: Set<CaptureMethod>, inject: Set<InjectMethod> = emptySet()) =
        HelperMessage.Hello(version = 1, sdk = 37, uid = 2000, pid = 123, captureMethods = capture, injectMethods = inject)

    private fun started(
        capture: Opened,
        inject: Opened = Opened.NOT_REQUESTED,
        routedToCall: Boolean? = null,
    ) = HelperMessage.Started(
        seq = 1, rate = 16_000, capture = capture, captureError = com.example.simcompanion.selfadb.helper.ErrorKind.NONE,
        inject = inject, injectError = com.example.simcompanion.selfadb.helper.ErrorKind.NONE, routedToCall = routedToCall,
    )

    @Test fun `unknown before any helper connects`() {
        assertEquals(CallAudioCapability.Unknown, CapabilityProbe().capability)
    }

    @Test fun `helper offering routes but no call yet is Offered`() {
        val p = CapabilityProbe()
        p.onHello(hello(setOf(CaptureMethod.INTERCEPT, CaptureMethod.VOICE_DOWNLINK), setOf(InjectMethod.INTERCEPT)))
        assertEquals(
            CallAudioCapability.Offered(setOf(CaptureMethod.INTERCEPT, CaptureMethod.VOICE_DOWNLINK), setOf(InjectMethod.INTERCEPT)),
            p.capability,
        )
    }

    @Test fun `a helper that offers no capture route marks the phone unsupported`() {
        val p = CapabilityProbe()
        p.onHello(hello(emptySet(), emptySet()))
        assertEquals(CallAudioCapability.Unsupported(CallAudioCapability.Reason.NO_ROUTE_OFFERED), p.capability)
    }

    @Test fun `an UNSUPPORTED_SDK fault marks the phone unsupported even if routes were offered`() {
        val p = CapabilityProbe()
        p.onHello(hello(setOf(CaptureMethod.INTERCEPT)))
        p.onFault(FaultCode.UNSUPPORTED_SDK)
        assertEquals(CallAudioCapability.Unsupported(CallAudioCapability.Reason.UNSUPPORTED_SDK), p.capability)
    }

    @Test fun `other faults do not mark the phone unsupported`() {
        val p = CapabilityProbe()
        p.onHello(hello(setOf(CaptureMethod.INTERCEPT)))
        p.onFault(FaultCode.ENVIRONMENT)
        p.onFault(FaultCode.PROTOCOL)
        assertEquals(CallAudioCapability.Offered(setOf(CaptureMethod.INTERCEPT), emptySet()), p.capability)
    }

    @Test fun `a real call that opens capture and a routed uplink is Working`() {
        val p = CapabilityProbe()
        p.onHello(hello(setOf(CaptureMethod.INTERCEPT), setOf(InjectMethod.INTERCEPT)))
        p.onStarted(started(capture = Opened.OPEN, inject = Opened.OPEN, routedToCall = true))
        assertEquals(CallAudioCapability.Working, p.capability)
    }

    @Test fun `capture open but no routed uplink is DownlinkOnly`() {
        val p = CapabilityProbe()
        p.onStarted(started(capture = Opened.OPEN, inject = Opened.FAILED))
        assertEquals(CallAudioCapability.DownlinkOnly, p.capability)
        // Injection open but not confirmed routed is still only downlink (we never claim two-way unconfirmed).
        assertEquals(CallAudioCapability.DownlinkOnly, CapabilityProbe().apply {
            onStarted(started(capture = Opened.OPEN, inject = Opened.OPEN, routedToCall = null))
        }.capability)
    }

    @Test fun `the verdict only upgrades, never downgrades, across calls`() {
        val p = CapabilityProbe()
        p.onStarted(started(capture = Opened.OPEN, inject = Opened.FAILED)) // DownlinkOnly
        assertEquals(CallAudioCapability.DownlinkOnly, p.capability)
        p.onStarted(started(capture = Opened.OPEN, inject = Opened.OPEN, routedToCall = true)) // Working
        assertEquals(CallAudioCapability.Working, p.capability)
        p.onStarted(started(capture = Opened.OPEN, inject = Opened.FAILED)) // a later one-way call must not downgrade
        assertEquals(CallAudioCapability.Working, p.capability)
    }

    @Test fun `a call that opened no capture carries no capability evidence`() {
        val p = CapabilityProbe()
        p.onHello(hello(setOf(CaptureMethod.INTERCEPT)))
        p.onStarted(started(capture = Opened.FAILED))
        assertEquals(CallAudioCapability.Offered(setOf(CaptureMethod.INTERCEPT), emptySet()), p.capability)
        assertNull(CallAudioCapability.confirmedBy(started(capture = Opened.FAILED)))
    }

    @Test fun `a confirmed working phone stays working even after a later unsupported-sdk fault`() {
        val p = CapabilityProbe()
        p.onStarted(started(capture = Opened.OPEN, inject = Opened.OPEN, routedToCall = true))
        p.onFault(FaultCode.UNSUPPORTED_SDK)
        assertEquals(CallAudioCapability.Working, p.capability)
    }

    @Test fun `a kept outcome comes back after a restart and only ever upgrades`() {
        val first = CapabilityProbe()
        first.onStarted(started(capture = Opened.OPEN, inject = Opened.FAILED))
        assertEquals(CallAudioCapability.DownlinkOnly, first.confirmedOutcome)
        // The app restarts: a new probe told what was kept shows one-way, not "two-way" from the helper's offer alone.
        val next = CapabilityProbe()
        next.restore(first.confirmedOutcome)
        next.onHello(hello(setOf(CaptureMethod.INTERCEPT), setOf(InjectMethod.INTERCEPT)))
        assertEquals(CallAudioCapability.DownlinkOnly, next.capability)
        // Restoring never downgrades, and only a real-call outcome is taken back.
        next.onStarted(started(capture = Opened.OPEN, inject = Opened.OPEN, routedToCall = true))
        next.restore(CallAudioCapability.DownlinkOnly)
        assertEquals(CallAudioCapability.Working, next.capability)
        val other = CapabilityProbe()
        other.restore(CallAudioCapability.Unsupported(CallAudioCapability.Reason.UNSUPPORTED_SDK))
        other.restore(null)
        assertNull(other.confirmedOutcome)
        assertEquals(CallAudioCapability.Unknown, other.capability)
    }

    @Test fun `reset forgets everything learned`() {
        val p = CapabilityProbe()
        p.onHello(hello(setOf(CaptureMethod.INTERCEPT)))
        p.onStarted(started(capture = Opened.OPEN, inject = Opened.OPEN, routedToCall = true))
        p.reset()
        assertEquals(CallAudioCapability.Unknown, p.capability)
        assertNull(p.confirmedOutcome)
    }
}
