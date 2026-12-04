package com.example.simcompanion.gateway.media

import com.example.simcompanion.gateway.lab.LabBridgeHolder
import com.example.simcompanion.gateway.lab.LabCallAudioPort
import com.example.simcompanion.gateway.lab.LabMediaPort
import org.junit.After
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/** The lab flavor's call audio provider (WS-G): a LabMediaPort only over a connected helper bridge. */
class FlavorCallAudioPortsLabTest {
    private class FakeLab(override var state: LabCallAudioPort.State) : LabCallAudioPort {
        override val sampleRate = 16000
        override var onDownlink: ((ShortArray) -> Unit)? = null
        override var onStateChange: ((LabCallAudioPort.State) -> Unit)? = null
        override fun offerUplink(frame: ShortArray) {}
        override fun start(captureMethod: String, injectMethod: String) {}
        override fun stop() {}
    }

    @After
    fun tearDown() = LabBridgeHolder.clear(LabBridgeHolder.bridge)

    @Test
    fun noBridgeNoPort() {
        assertNull(LabBridgeHolder.bridge)
        assertNull(FlavorCallAudioPorts.current())
    }

    @Test
    fun aConnectedOrBridgingBridgeGivesALabMediaPort() {
        val lab = FakeLab(LabCallAudioPort.State.CONNECTED)
        LabBridgeHolder.set(lab)
        assertTrue(FlavorCallAudioPorts.current() is LabMediaPort)
        lab.state = LabCallAudioPort.State.BRIDGING
        assertTrue(FlavorCallAudioPorts.current() is LabMediaPort)
        lab.state = LabCallAudioPort.State.ERROR
        assertNull(FlavorCallAudioPorts.current())
        lab.state = LabCallAudioPort.State.DISCONNECTED
        assertNull(FlavorCallAudioPorts.current())
    }

    @Test
    fun clearingAnOldBridgeKeepsTheNewOne() {
        val old = FakeLab(LabCallAudioPort.State.CONNECTED)
        val new = FakeLab(LabCallAudioPort.State.CONNECTED)
        LabBridgeHolder.set(old)
        LabBridgeHolder.set(new)
        LabBridgeHolder.clear(old)
        assertSame(new, LabBridgeHolder.bridge)
        LabBridgeHolder.clear(new)
        assertNull(LabBridgeHolder.bridge)
    }
}
