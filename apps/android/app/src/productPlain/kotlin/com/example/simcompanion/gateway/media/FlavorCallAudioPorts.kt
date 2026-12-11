package com.example.simcompanion.gateway.media

/**
 * A product channel built without the self-ADB call-audio route (app/channels.properties = plain; D40): no call audio
 * port, so [CallMediaController] never offers a MEDIA channel and the call's audio stays on the Android phone. The
 * channels that carry the route have a class of the same name in src/productSelfadb.
 */
object FlavorCallAudioPorts : CallAudioPortSource {
    override fun current(): CallAudioPort? = null
}
