package com.example.simcompanion.selfadb.service

import com.example.simcompanion.selfadb.helper.CaptureMethod
import com.example.simcompanion.selfadb.helper.FaultCode
import com.example.simcompanion.selfadb.helper.HelperMessage
import com.example.simcompanion.selfadb.helper.InjectMethod
import com.example.simcompanion.selfadb.helper.Opened

/**
 * What THIS phone can do for call audio, decided from evidence and **never from a list of phone models** (owner
 * decision D41, 2026-12-09). The verdict is worked out automatically from two things the helper already reports: the
 * routes this Android build exposes (the HELLO), and what actually opened in a real call (a [HelperMessage.Started]).
 *
 * A phone is "supported" only once a route opened on *it*. The verdict only ever firms up on good news — a confirmed
 * call outcome is authoritative and a one-off call that carried no audio never condemns a phone (the user may simply
 * not have been on a call); only the helper's own `UNSUPPORTED_SDK` fault, or a HELLO that offers no capture route at
 * all, marks a phone unsupported.
 *
 * Pure (no Android types); the app feeds it from the helper link and the call bridge, and maps the verdict to the home
 * card state (docs/lab/CALL-AUDIO-2 §7).
 */
sealed interface CallAudioCapability {
    /** No helper has connected yet, so nothing is known about this phone. */
    data object Unknown : CallAudioCapability

    /** The helper connected and this phone exposes these routes, but no real call has confirmed audio yet. */
    data class Offered(val capture: Set<CaptureMethod>, val inject: Set<InjectMethod>) : CallAudioCapability

    /** A real call opened downlink capture but no routed uplink: the far side is heard; the user's voice is not
     *  confirmed to reach the call. */
    data object DownlinkOnly : CallAudioCapability

    /** A real call opened capture and a routed uplink: two-way call audio has worked on this phone. */
    data object Working : CallAudioCapability

    /** This phone cannot do call audio. */
    data class Unsupported(val reason: Reason) : CallAudioCapability

    enum class Reason {
        /** The helper's HELLO offered no capture route on this Android build. */
        NO_ROUTE_OFFERED,

        /** The helper reported `UNSUPPORTED_SDK` (Android too old for any route it can open). */
        UNSUPPORTED_SDK,
    }

    companion object {
        /** The two-way vs one-way reading of one running route's [HelperMessage.Started] (capture already open). */
        fun confirmedBy(started: HelperMessage.Started): CallAudioCapability? = when {
            started.capture != Opened.OPEN -> null // no capture opened: carries no capability evidence
            started.inject == Opened.OPEN && started.routedToCall == true -> Working
            else -> DownlinkOnly
        }
    }
}

/**
 * Folds helper evidence into the best [CallAudioCapability] this phone has shown. Not thread-safe; the app calls it on
 * one thread (the link/lifecycle thread). Call [onHello] when a helper connects, [onStarted] for each call the bridge
 * actually started, and [onFault] for a helper fault; read [capability] for the current verdict.
 */
class CapabilityProbe {
    private var offered: HelperMessage.Hello? = null
    private var confirmed: CallAudioCapability? = null // Working or DownlinkOnly, the best real-call outcome seen
    private var sdkUnsupported = false

    /** A helper connected and told us the routes this phone exposes. */
    fun onHello(hello: HelperMessage.Hello) {
        offered = hello
    }

    /** A call the bridge started. Upgrades the verdict only; a call that opened no capture is ignored (see the class
     *  note: it may just mean no call was up). */
    fun onStarted(started: HelperMessage.Started) {
        when (CallAudioCapability.confirmedBy(started)) {
            CallAudioCapability.Working -> confirmed = CallAudioCapability.Working
            CallAudioCapability.DownlinkOnly ->
                if (confirmed != CallAudioCapability.Working) confirmed = CallAudioCapability.DownlinkOnly
            else -> Unit
        }
    }

    /** A helper fault. Only `UNSUPPORTED_SDK` bears on capability (the helper itself says no route can open here). */
    fun onFault(fault: FaultCode) {
        if (fault == FaultCode.UNSUPPORTED_SDK) sdkUnsupported = true
    }

    /**
     * The best real-call outcome seen ([CallAudioCapability.Working] or [CallAudioCapability.DownlinkOnly]), or null:
     * what the app keeps across restarts, so a phone that only ever carried one-way audio is not shown as two-way
     * again after an app restart.
     */
    val confirmedOutcome: CallAudioCapability? get() = confirmed

    /** Takes back a kept [confirmedOutcome] (anything else is ignored); like [onStarted], it only ever upgrades. */
    fun restore(outcome: CallAudioCapability?) {
        when (outcome) {
            CallAudioCapability.Working -> confirmed = CallAudioCapability.Working
            CallAudioCapability.DownlinkOnly -> if (confirmed != CallAudioCapability.Working) confirmed = CallAudioCapability.DownlinkOnly
            else -> Unit
        }
    }

    /** Forget everything learned (on unpair, or when the user re-pairs after a factory reset). */
    fun reset() {
        offered = null
        confirmed = null
        sdkUnsupported = false
    }

    /** The current verdict. A confirmed real-call outcome outranks everything; then the SDK fault; then the offer. */
    val capability: CallAudioCapability
        get() = confirmed
            ?: when {
                sdkUnsupported -> CallAudioCapability.Unsupported(CallAudioCapability.Reason.UNSUPPORTED_SDK)
                offered == null -> CallAudioCapability.Unknown
                offered!!.captureMethods.isEmpty() ->
                    CallAudioCapability.Unsupported(CallAudioCapability.Reason.NO_ROUTE_OFFERED)
                else -> CallAudioCapability.Offered(offered!!.captureMethods, offered!!.injectMethods)
            }
}
