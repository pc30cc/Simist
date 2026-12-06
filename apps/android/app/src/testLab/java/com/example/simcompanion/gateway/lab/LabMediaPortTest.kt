package com.example.simcompanion.gateway.lab

import com.example.simcompanion.core.media.MediaConstants
import com.example.simcompanion.gateway.media.CallAudioPort
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LabMediaPortTest {
    private class FakeLab(override val sampleRate: Int = 16000) : LabCallAudioPort {
        override var state = LabCallAudioPort.State.CONNECTED
        override var onDownlink: ((ShortArray) -> Unit)? = null
        override var onStateChange: ((LabCallAudioPort.State) -> Unit)? = null
        override var onFailed: ((String) -> Unit)? = null
        val offered = mutableListOf<ShortArray>()
        var started: Pair<String, String>? = null
        var stopped = 0
        override fun offerUplink(frame: ShortArray) { offered += frame }
        override fun start(captureMethod: String, injectMethod: String) { started = captureMethod to injectMethod }
        override fun stop() { stopped++ }
        fun capture(samples: ShortArray) = onDownlink?.invoke(samples)
    }

    private class FakeSink : CallAudioPort.Sink {
        val down = mutableListOf<ShortArray>()
        var pulls = 0
        val failures = mutableListOf<String>()
        override fun onDownlink(frame: ShortArray) { down += frame }
        override fun nextUplink(): ShortArray { pulls++; return ShortArray(MediaConstants.FRAME_SAMPLES) { pulls.toShort() } }
        override fun onPortFailed(reason: String) { failures += reason }
    }

    private fun ramp(n: Int, from: Int = 0) = ShortArray(n) { (from + it).toShort() }

    @Test fun eachDownlinkFramePacesOneUplinkFrame() {
        val lab = FakeLab(); val sink = FakeSink(); val port = LabMediaPort(lab)
        assertTrue(port.start(sink))
        assertEquals("auto" to "auto", lab.started)
        repeat(3) { lab.capture(ramp(320, it * 320)) }
        assertEquals(3, sink.down.size)
        assertEquals(3, sink.pulls)
        assertEquals(3, lab.offered.size)
        assertArrayEquals(ramp(320, 640), sink.down[2])
        assertEquals(3.toShort(), lab.offered[2][0])
        assertEquals(3L, port.downlinkFrames); assertEquals(3L, port.uplinkFrames)
    }

    @Test fun otherSizesAreRechunkedIntoTwentyMillisecondFrames() {
        val lab = FakeLab(); val sink = FakeSink(); val port = LabMediaPort(lab)
        assertTrue(port.start(sink))
        lab.capture(ramp(160)); assertEquals(0, sink.down.size)
        lab.capture(ramp(500, 160)); assertEquals(2, sink.down.size)
        assertArrayEquals(ramp(320), sink.down[0])
        assertArrayEquals(ramp(320, 320), sink.down[1])
        lab.capture(ramp(20, 660)); assertEquals(2, sink.down.size)
        assertEquals(2, lab.offered.size)
    }

    @Test fun nothingReachesTheSinkAfterStop() {
        val lab = FakeLab(); val sink = FakeSink(); val port = LabMediaPort(lab)
        assertTrue(port.start(sink))
        lab.capture(ramp(320))
        val keep = lab.onDownlink!!
        port.stop()
        assertEquals(1, lab.stopped)
        keep(ramp(320)) // a frame already in flight on the reader thread
        assertEquals(1, sink.down.size)
        assertEquals(1, lab.offered.size)
    }

    @Test fun refusedWhenTheHelperIsNotConnectedOrUsesAnotherRate() {
        val down = FakeLab().apply { state = LabCallAudioPort.State.DISCONNECTED }
        assertFalse(LabMediaPort(down).start(FakeSink()))
        assertEquals(null, down.started)
        val err = FakeLab().apply { state = LabCallAudioPort.State.ERROR }
        assertFalse(LabMediaPort(err).start(FakeSink()))
        val wide = FakeLab(sampleRate = 48000)
        assertFalse(LabMediaPort(wide).start(FakeSink()))
        assertEquals(null, wide.started)
    }

    @Test fun aFailureFromTheBridgeReachesTheSinkOnceAndNothingAfterStop() {
        val lab = FakeLab(); val sink = FakeSink(); val port = LabMediaPort(lab)
        assertTrue(port.start(sink))
        val fail = lab.onFailed!!
        fail(HelperBridge.REASON_NO_CAPTURE)
        fail(HelperBridge.REASON_CONNECTION_ENDED)
        assertEquals("once per start", listOf(HelperBridge.REASON_NO_CAPTURE), sink.failures)
        port.stop()
        assertNull(lab.onFailed)
        fail(HelperBridge.REASON_CONNECTION_ENDED) // a callback already in hand on the reader thread
        assertEquals(1, sink.failures.size)
        // A new start can report its own failure.
        assertTrue(port.start(sink))
        lab.onFailed!!(HelperBridge.REASON_CONNECTION_ENDED)
        assertEquals(listOf(HelperBridge.REASON_NO_CAPTURE, HelperBridge.REASON_CONNECTION_ENDED), sink.failures)
    }

    @Test fun capturedSamplesAreCopiedNotShared() {
        val lab = FakeLab(); val sink = FakeSink(); val port = LabMediaPort(lab)
        assertTrue(port.start(sink))
        lab.capture(ramp(320))
        lab.capture(ramp(320, 1000))
        assertEquals(0.toShort(), sink.down[0][0])
        assertEquals(1000.toShort(), sink.down[1][0])
    }
}
