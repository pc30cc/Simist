package com.example.simcompanion.gateway.media

/**
 * The development flavor's call audio (WS-G): none. There is no call audio port outside the lab flavor (G2-MEDIA is
 * open, ADR-0006), so [CallMediaController] never offers a MEDIA channel in this build and the call's audio stays on
 * the Android phone. The lab flavor has a class of the same name over the LAB-001 helper.
 */
object FlavorCallAudioPorts : CallAudioPortSource {
    override fun current(): CallAudioPort? = null
}
