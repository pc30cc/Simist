package com.example.simcompanion.gateway.media

import com.example.simcompanion.core.media.MediaConstants
import com.example.simcompanion.selfadb.helper.HelperCallBridge

/**
 * The app's [CallAudioPort] over the product helper's call bridge (WS-SELFADB S4/S5-c): the bridge already speaks the
 * port's contract (16 kHz mono, 20 ms frames, downlink pushed, one uplink frame pulled per downlink frame, a failure
 * reported once), so this only renames the calls. [start] and [stop] are the route's `startCall` / `stopCall`.
 */
class HelperMediaPort(
    private val startCall: (HelperCallBridge.Sink) -> Boolean,
    private val stopCall: () -> Unit,
) : CallAudioPort {
    init {
        // The bridge's defaults; a change of the media format must change both.
        check(MediaConstants.SAMPLE_RATE_HZ == BRIDGE_RATE && MediaConstants.FRAME_SAMPLES == BRIDGE_FRAME) { "media format" }
    }

    override fun start(sink: CallAudioPort.Sink): Boolean = startCall(object : HelperCallBridge.Sink {
        override fun onDownlink(frame: ShortArray) = sink.onDownlink(frame)
        override fun nextUplink(): ShortArray = sink.nextUplink()
        override fun onFailed(reason: String) = sink.onPortFailed(reason)
    })

    override fun stop() = stopCall()

    companion object {
        const val BRIDGE_RATE = 16_000
        const val BRIDGE_FRAME = 320
    }
}
