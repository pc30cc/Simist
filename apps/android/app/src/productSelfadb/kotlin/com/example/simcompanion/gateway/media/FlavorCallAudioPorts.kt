package com.example.simcompanion.gateway.media

/**
 * A product channel that carries the self-ADB call-audio route (app/channels.properties = selfadb; D40). The port over
 * the helper (`:callaudio`, `HelperCallBridge`) is wired with the lifecycle service; until a helper is serving there is
 * no port, so no MEDIA offer is made and nothing claims call audio (CALL-AUDIO-2 §7).
 */
object FlavorCallAudioPorts : CallAudioPortSource {
    override fun current(): CallAudioPort? = null
}
