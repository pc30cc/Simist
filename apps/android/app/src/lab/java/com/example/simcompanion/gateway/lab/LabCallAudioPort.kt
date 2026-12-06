package com.example.simcompanion.gateway.lab

/**
 * The seam between the LAB-001 shell-uid helper and the media workstream (WS-A). The coordinator glues a media
 * pipeline to this port; this workstream does not build Opus or the link transport (WS-M scope).
 *
 * All PCM is 16-bit mono little-endian at [sampleRate]. Downlink frames (the far end's voice, captured by the helper)
 * arrive on [onDownlink]; uplink frames (what should be injected into the call — in the lab, a [com.example.simcompanion.lab.helper.SynthPhrase])
 * are pushed in with [offerUplink]. No audio is persisted: frames pass through memory only.
 */
interface LabCallAudioPort {
    val sampleRate: Int

    /** The current state of the helper link and the bridged call. */
    val state: State

    /** Set by the consumer to receive captured downlink PCM frames (helper → app). Called on a reader thread. */
    var onDownlink: ((ShortArray) -> Unit)?

    /** Observe state changes (connect, start, stop, error). Called on internal threads. */
    var onStateChange: ((State) -> Unit)?

    /**
     * Set by the consumer: the bridged session failed after [start] (the helper's START opened no capture, or the helper
     * connection ended while bridging), so no audio will come. A fixed reason phrase; called on internal threads.
     */
    var onFailed: ((String) -> Unit)?

    /** Offer one uplink PCM frame to be injected into the call (app → helper). Dropped when not bridging. */
    fun offerUplink(frame: ShortArray)

    /** Begin a bridged session with the given capture/inject methods ("auto" picks the best available). */
    fun start(captureMethod: String = "auto", injectMethod: String = "auto")

    /** End the bridged session (the helper keeps running). */
    fun stop()

    enum class State { DISCONNECTED, CONNECTED, BRIDGING, ERROR }
}
