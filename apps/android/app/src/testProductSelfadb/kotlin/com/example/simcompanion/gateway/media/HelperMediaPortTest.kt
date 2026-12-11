package com.example.simcompanion.gateway.media

import com.example.simcompanion.selfadb.helper.HelperCallBridge
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The product port over the helper's call bridge (S5-c): calls renamed one-to-one, nothing added or dropped. */
class HelperMediaPortTest {
    private class Pump : CallAudioPort.Sink {
        val down = mutableListOf<ShortArray>()
        val failures = mutableListOf<String>()
        var uplinks = 0
        override fun onDownlink(frame: ShortArray) {
            down += frame
        }

        override fun nextUplink(): ShortArray = ShortArray(320) { (++uplinks).toShort() }
        override fun onPortFailed(reason: String) {
            failures += reason
        }
    }

    @Test
    fun `frames and the failure reach the pump as the bridge gives them`() {
        var bridgeSink: HelperCallBridge.Sink? = null
        var stops = 0
        val port = HelperMediaPort({ bridgeSink = it; true }, { stops++ })
        val pump = Pump()
        assertTrue(port.start(pump))
        val frame = ShortArray(320) { it.toShort() }
        bridgeSink!!.onDownlink(frame)
        assertArrayEquals(frame, pump.down.single())
        assertEquals(1.toShort(), bridgeSink!!.nextUplink()[0])
        bridgeSink!!.onFailed("capture ended")
        assertEquals(listOf("capture ended"), pump.failures)
        port.stop()
        assertEquals(1, stops)
    }

    @Test
    fun `a bridge that cannot start is reported as a port that cannot run`() {
        val port = HelperMediaPort({ false }, {})
        assertFalse(port.start(Pump()))
    }

    @Test
    fun `no port before the route was ever started`() {
        assertNull(FlavorCallAudioPorts.current())
    }
}
