package com.example.simcompanion.lab.helper

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The helper's downlink wiring (audio r2 U5 review round 1): [CaptureReader]'s read position and backlog estimate, and
 * [HelperMain.downlinkLoop]'s order of read, backlog, drain and send, over a fake capture device on a sample clock
 * (16 kHz). No AudioRecord, no audio: the samples are zeros and only their counts matter.
 */
class DownlinkLoopTest {
    private val rate = 16000

    /**
     * A capture device: the microphone has captured [mic] samples; a sample reaches the AudioRecord [delay] samples
     * after the microphone (a fixed input delay in the HAL or DSP); [taken] samples were read or drained. The timestamp
     * gives the microphone's position now, as AudioRecord.getTimestamp does. A blocking read waits (the clock runs)
     * until a whole buffer is there; a non-blocking read takes what is there.
     */
    private class Device(val delay: Int) {
        var mic = 0L
        var taken = 0L
        val calls = mutableListOf<String>()
        private val available: Long get() = mic - delay - taken

        fun pass(samples: Long) { mic += samples }
        fun nanos(): Long = 1_000_000_000L + mic * 62_500L

        fun reader(bufferFrames: Int = 4096) = CaptureReader(
            name = "fake",
            rate = 16000,
            bufferFrames = bufferFrames,
            readBlocking = { b ->
                calls += "read"
                if (available < b.size) pass(b.size - available)
                taken += b.size
                b.size
            },
            readNonBlocking = { _, n ->
                calls += "drain"
                val k = minOf(n.toLong(), maxOf(available, 0L)).toInt()
                taken += k
                k
            },
            timestamp = { out ->
                calls += "backlog"
                out[0] = mic
                out[1] = nanos()
                true
            },
            nanoTime = { nanos() },
        )
    }

    /** Runs [frames] frames of the loop; each send costs [sendCost] samples of time. */
    private fun run(d: Device, guard: CaptureBacklogGuard, frames: Int, sendCost: Long) {
        val c = d.reader()
        var sent = 0
        HelperMain.downlinkLoop(c, guard, { sent < frames }) { _, n ->
            assertEquals(320, n)
            d.calls += "send"
            d.pass(sendCost)
            sent++
            true
        }
        assertEquals(frames, sent)
    }

    @Test
    fun everySampleReadOrDrainedCountsInTheReadPosition() {
        val d = Device(delay = 0)
        val c = d.reader()
        d.pass(3200) // 200 ms captured, none read
        assertEquals(3200, c.backlogFrames())
        assertEquals(320, c.read(ShortArray(320)))
        assertEquals(2880, c.backlogFrames())
        // A drain lowers the next estimate by exactly what it discarded.
        assertEquals(2000, c.drain(2000))
        assertEquals(880, c.backlogFrames())
        assertEquals(880, c.drain(5000))
        assertEquals(0, c.backlogFrames())
        assertEquals(3200L, c.readSamples)
        assertEquals(d.taken, c.readSamples)
    }

    @Test
    fun noTimestampOrAnImplausibleOneIsUnknown() {
        var answer = false
        val c = CaptureReader("fake", rate, 640, { it.size }, { _, _ -> 0 }, { out -> out[0] = 0; out[1] = 0; answer }, { 5_000_000_000L })
        assertEquals(CaptureBacklogGuard.UNKNOWN, c.backlogFrames())
        // A zero timestamp reported as success.
        answer = true
        assertEquals(CaptureBacklogGuard.UNKNOWN, c.backlogFrames())
    }

    /**
     * The backlog is measured right after each read, when the AudioRecord holds least: the 300-sample input delay
     * (under one frame) stays under the trim line, though each send takes 40 samples of time. Measured before the read
     * it would be 340 and ask for a trim every second.
     */
    @Test
    fun eachReadsBacklogIsMeasuredRightAfterItsRead() {
        val d = Device(delay = 300)
        val g = CaptureBacklogGuard(rate, trimming = true)
        run(d, g, frames = 150, sendCost = 40)
        assertEquals(listOf("read", "backlog", "send", "read", "backlog", "send"), d.calls.take(6))
        assertEquals(150L, g.reads)
        assertEquals(0L, g.unknown)
        assertEquals(3L, g.windows)
        assertEquals(300, g.maxBacklog)
        assertEquals(0L, g.trimRequests)
        assertTrue(d.calls.none { it == "drain" })
    }

    /**
     * Finding 1 of the U5 review: a fixed input delay over one frame (50 ms) looks like a standing backlog, and the
     * guard asks for a trim every second, yet right after a read the AudioRecord holds nothing to drain. Trimming, the
     * requests are counted and no trim is (nothing was removed); measuring only (the default), nothing is drained.
     */
    @Test
    fun aFixedInputDelayIsRequestedButNothingIsTrimmed() {
        val d = Device(delay = 800)
        val g = CaptureBacklogGuard(rate, trimming = true)
        run(d, g, frames = 150, sendCost = 40)
        assertEquals(3L, g.trimRequests)
        assertEquals(3L * (800 - 160), g.trimAsked)
        assertEquals(3, d.calls.count { it == "drain" })
        assertEquals(0L, g.trims)
        assertEquals(0L, g.trimmed)

        val m = Device(delay = 800)
        val measure = CaptureBacklogGuard(rate)
        run(m, measure, frames = 150, sendCost = 40)
        assertEquals(3L, measure.trimRequests)
        assertTrue(m.calls.none { it == "drain" })
    }

    /**
     * A reader slower than the device (each send takes 21 ms against 20 ms of audio) builds a real buffered backlog,
     * 16 samples a frame. The first window's minimum is 0; the second's is 800 (50 reads in), drained by 640 at its
     * 50th read; with the drained samples counted, the estimate drops with them, so the third window starts from 944
     * and asks for 800. Not counting them would leave the estimate 640 too high and drain 1440 at the third window.
     */
    @Test
    fun aRealBacklogIsDrainedAndTheEstimateFollows() {
        val d = Device(delay = 0)
        val g = CaptureBacklogGuard(rate, trimming = true)
        run(d, g, frames = 150, sendCost = 336)
        assertEquals(3L, g.windows)
        assertEquals(2L, g.trimRequests)
        assertEquals(640L + 800L, g.trimAsked)
        assertEquals(2L, g.trims)
        assertEquals(640L + 800L, g.trimmed)
        assertEquals(944 + 50 * 16, g.maxBacklog)
    }

    @Test
    fun theLoopEndsOnAFailedReadOrSend() {
        val g = CaptureBacklogGuard(rate)
        val calls = mutableListOf<String>()
        val failing = object : CallAudio.Capture {
            override val name = "fake"
            override fun read(buf: ShortArray): Int { calls += "read"; return -3 }
            override fun backlogFrames(): Int { calls += "backlog"; return 0 }
            override fun drain(max: Int): Int = 0
            override fun stop() {}
        }
        HelperMain.downlinkLoop(failing, g, { true }) { _, _ -> calls += "send"; true }
        assertEquals("no timestamp asked after a failed read", listOf("read"), calls)
        assertEquals(0L, g.reads)
        val d = Device(delay = 0)
        var sends = 0
        HelperMain.downlinkLoop(d.reader(), g, { true }) { _, _ -> sends++; false }
        assertEquals(1, sends)
    }
}
