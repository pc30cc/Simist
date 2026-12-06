package com.example.simcompanion.gateway.media

import com.example.simcompanion.gateway.lab.LabBridgeHolder
import com.example.simcompanion.gateway.lab.LabCallAudioPort
import com.example.simcompanion.gateway.lab.LabMediaPort

/**
 * The lab flavor's call audio (WS-G, LAB-001 only): a [LabMediaPort] over the helper bridge that the lab screen has
 * connected ([LabBridgeHolder]), or null while none is connected (then no MEDIA offer is made). Lives in `src/lab`, so
 * the development and production builds never carry it (`scripts/check-lab-isolation.sh`); their class of the same
 * name returns null. A change of the connected bridge is reported to [observe]rs (audio r2 U2), so a bridge connected
 * during an ACTIVE call is offered at once.
 */
object FlavorCallAudioPorts : CallAudioPortSource {
    override fun current(): CallAudioPort? {
        val bridge = LabBridgeHolder.bridge ?: return null
        val s = bridge.state
        if (s != LabCallAudioPort.State.CONNECTED && s != LabCallAudioPort.State.BRIDGING) return null
        return LabMediaPort(bridge)
    }

    override fun observe(listener: () -> Unit): AutoCloseable = LabBridgeHolder.observe(listener)
}
