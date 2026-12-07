package com.example.simcompanion.gateway.media

import com.example.simcompanion.core.media.ConcentusOpusDecoder
import com.example.simcompanion.core.media.ConcentusOpusEncoder
import com.example.simcompanion.core.media.MediaConstants
import com.example.simcompanion.core.media.MediaFrame
import com.example.simcompanion.core.media.MediaSendQueue
import com.example.simcompanion.core.media.MediaSender
import com.example.simcompanion.core.media.MediaStream
import com.example.simcompanion.core.media.VoiceEncoder
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.PI
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * The gateway pump against a fake [CallAudioPort] and an in-memory channel, synthetic tones only (JVM). Host test: not
 * evidence for G2-MEDIA; no call, no helper, no phone.
 */
class GatewayMediaPumpTest {
    private fun tone(n: Int): Short = (12000 * sin(2 * PI * 300 * n / 16000.0) + 5000 * sin(2 * PI * 1100 * n / 16000.0)).toInt().toShort()
    private fun frame(i: Int) = ShortArray(MediaConstants.FRAME_SAMPLES) { tone(i * MediaConstants.FRAME_SAMPLES + it) }

    private fun correlation(ref: ShortArray, dec: ShortArray, from: Int, to: Int): Double {
        var best = -1.0
        for (lag in 0..640) {
            if (to + lag > dec.size) break
            var xy = 0.0; var xx = 0.0; var yy = 0.0
            for (i in from until to) { val x = ref[i].toDouble(); val y = dec[i + lag].toDouble(); xy += x * y; xx += x * x; yy += y * y }
            if (xx > 0 && yy > 0) best = maxOf(best, xy / sqrt(xx * yy))
        }
        return best
    }

    private class FakePort(private val accept: Boolean = true) : CallAudioPort {
        var sink: CallAudioPort.Sink? = null
        var stops = 0
        override fun start(sink: CallAudioPort.Sink): Boolean { if (accept) this.sink = sink; return accept }
        override fun stop() { stops++; sink = null }
    }

    private class Clock : MediaClock { var now = 0L; override fun nowMs() = now }

    @Test
    fun downlinkFramesBecomeMf1RecordsThatDecode() {
        val port = FakePort()
        val records = ArrayList<ByteArray>()
        val logs = ArrayList<String>()
        val pump = GatewayMediaPump(port, { records.add(it); true }, Clock(), statsEveryFrames = 25, log = { logs.add(it) })
        assertTrue(pump.start())
        repeat(60) { port.sink!!.onDownlink(frame(it)) }
        assertEquals(60, records.size)
        val first = MediaFrame.decode(records[0], MediaStream.DOWNLINK)
        assertTrue(first.discontinuity)
        val dec = ConcentusOpusDecoder()
        val out = records.flatMap { dec.decode(MediaFrame.decode(it).payload)!!.toList() }.toShortArray()
        val ref = ShortArray(60 * 320) { tone(it) }
        val score = correlation(ref, out, 640, 57 * 320)
        assertTrue("downlink correlation $score", score > 0.9)
        assertTrue(logs.any { it.contains("sent=50") })
        pump.stop()
        assertEquals(1, port.stops)
    }

    @Test
    fun uplinkRecordsArePlayedOutWhenThePortAsks() {
        val port = FakePort()
        val clock = Clock()
        val pump = GatewayMediaPump(port, { true }, clock, log = {})
        pump.start()
        val iphone = MediaSender(MediaStream.UPLINK, ConcentusOpusEncoder())
        val out = ArrayList<Short>()
        for (i in 0 until 80) {
            clock.now = i * 20L
            pump.onMediaRecord(iphone.frame(frame(i))!!)
            out.addAll(port.sink!!.nextUplink().toList())
        }
        val all = out.toShortArray()
        assertEquals(80 * 320, all.size)
        val start = all.indexOfFirst { it.toInt() != 0 }
        val score = correlation(ShortArray(80 * 320) { tone(it) }, all.copyOfRange(start, all.size), 640, 60 * 320)
        assertTrue("uplink correlation $score", score > 0.9)
        assertTrue(pump.statsLine(), pump.statsLine().contains("played="))
    }

    @Test
    fun invalidAndWrongDirectionRecordsAreCountedNotPlayed() {
        val port = FakePort()
        val pump = GatewayMediaPump(port, { true }, Clock(), log = {})
        pump.start()
        pump.onMediaRecord(ByteArray(3))
        pump.onMediaRecord(MediaFrame.encode(MediaStream.DOWNLINK, 0, 0, byteArrayOf(1)))
        val line = pump.statsLine()
        assertTrue(line, line.contains("TOO_SHORT=1") && line.contains("WRONG_STREAM=1") && line.contains("recv=0"))
    }

    @Test
    fun refusedPortStopsThePumpAndChannelDropsAreCounted() {
        val refused = GatewayMediaPump(FakePort(accept = false), { true }, Clock(), log = {})
        assertFalse(refused.start())
        assertEquals(GatewayMediaPump.State.STOPPED, refused.state)

        val port = FakePort()
        val pump = GatewayMediaPump(port, { false }, Clock(), log = {})
        pump.start()
        val sink = port.sink!!
        repeat(5) { sink.onDownlink(frame(it)) }
        assertEquals(5L, pump.channelDrops)
        pump.stop()
        pump.stop()
        assertEquals(1, port.stops)
        // After stop nothing is sent or decoded, even if a late callback still arrives.
        sink.onDownlink(frame(6))
        assertEquals(5L, pump.channelDrops)
    }

    @Test
    fun logLinesCarryNoPayloadOrSamples() {
        val port = FakePort()
        val logs = ArrayList<String>()
        val records = ArrayList<ByteArray>()
        val pump = GatewayMediaPump(port, { records.add(it); true }, Clock(), statsEveryFrames = 10, log = { logs.add(it) })
        pump.start()
        repeat(30) { port.sink!!.onDownlink(frame(it)) }
        pump.stop()
        val text = logs.joinToString("\n")
        // No 8-byte run of any record's payload appears in hex in the logs.
        for (r in records) {
            val hex = r.copyOfRange(MediaConstants.HEADER_BYTES, minOf(r.size, MediaConstants.HEADER_BYTES + 8)).joinToString("") { "%02x".format(it) }
            assertFalse(text.contains(hex))
        }
        assertTrue(logs.last().startsWith("media pump: stopped"))
    }

    @Test
    fun channelClosedStopsThePump() {
        val port = FakePort()
        val logs = ArrayList<String>()
        val pump = GatewayMediaPump(port, { true }, Clock(), log = { logs.add(it) })
        pump.start()
        pump.onChannelClosed("RELEASED")
        assertEquals(GatewayMediaPump.State.STOPPED, pump.state)
        assertEquals(1, port.stops)
        assertTrue(logs.any { it == "media pump: channel closed reason=RELEASED" })
    }

    @Test
    fun aPortFailureStopsThePumpAndLogsOnlyTheReasonAndCounts() {
        val port = FakePort()
        val logs = ArrayList<String>()
        val records = ArrayList<ByteArray>()
        val pump = GatewayMediaPump(port, { records.add(it); true }, Clock(), log = { logs.add(it) })
        pump.start()
        val sink = port.sink!!
        repeat(3) { sink.onDownlink(frame(it)) }
        sink.onPortFailed("helper START opened no capture")
        assertEquals(GatewayMediaPump.State.STOPPED, pump.state)
        assertEquals(1, port.stops)
        // Nothing is encoded after it, and a second report changes nothing.
        sink.onDownlink(frame(4))
        assertEquals(3, records.size)
        sink.onPortFailed("helper connection ended")
        assertEquals(1, port.stops)
        assertEquals(1, logs.count { it.startsWith("media pump: port failed") })
        assertTrue(logs.contains("media pump: port failed reason=helper START opened no capture"))
        // The stop line carries counts: key=value pairs of numbers, stream names and frame error names, no payload.
        val stopLine = logs.single { it.startsWith("media pump: stopped") }
        assertTrue(stopLine, stopLine.contains("sent=3"))
        val text = logs.joinToString("\n")
        for (r in records) {
            val hex = r.copyOfRange(MediaConstants.HEADER_BYTES, minOf(r.size, MediaConstants.HEADER_BYTES + 8)).joinToString("") { "%02x".format(it) }
            assertFalse(text.contains(hex))
        }
    }

    /**
     * Audio r2 U5: the timing figures on the stats line, from an injected encode clock and injected arrival times. 150
     * downlink frames (3 s), a periodic line every 50: one encode (the 11th) takes 5000 us and the rest 1000 us; one gap
     * (frames 49 to 50, across the first periodic line) is 60 ms and the rest 20 ms; the first second is all zeros, the
     * second is a tone with one zero frame, the third is zeros with one non-zero sample. Each periodic line carries its
     * own interval's figures and the stop line the whole call's (U5 review round 1).
     */
    @Test
    fun theStatsLineCarriesEncodeTimeCaptureSpacingZeroSecondsAndTheSendQueue() {
        val port = FakePort()
        val clock = Clock()
        var nanos = 0L
        val real = ConcentusOpusEncoder()
        var encodes = 0
        val timed = object : VoiceEncoder {
            override fun encode(pcm: ShortArray): ByteArray? {
                nanos += if (encodes++ == 10) 5_000_000L else 1_000_000L
                return real.encode(pcm)
            }
        }
        val queue = MediaSendQueue()
        val channel = object : MediaRecordChannel {
            override fun send(record: ByteArray) = queue.offer(record, clock.now)
            override fun countsLine() = queue.logLine()
        }
        val logs = ArrayList<String>()
        val pump = GatewayMediaPump(port, channel, clock, encoder = timed, statsEveryFrames = 50, log = { logs.add(it) }, nanoTime = { nanos })
        pump.start()
        val silent = ShortArray(MediaConstants.FRAME_SAMPLES)
        for (i in 0 until 150) {
            clock.now = i * 20L + if (i >= 50) 40 else 0 // one 60 ms gap, between frames 49 and 50
            val f = when {
                i < 50 -> silent.copyOf()
                i < 100 -> if (i == 75) silent.copyOf() else frame(i)
                else -> silent.copyOf().also { if (i == 120) it[7] = 1 }
            }
            port.sink!!.onDownlink(f)
        }
        pump.stop()
        val line = logs.single { it.startsWith("media pump: stopped") }
        val tx = Regex("""\| tx stream=DOWNLINK sent=150 [^|]* channel_drops=0 encode_us_avg=(\d+) encode_us_max=(\d+) \|""").find(line)
        assertTrue(line, tx != null)
        // (149 x 1000 + 5000) / 150 = 1026.7 us, truncated.
        assertEquals("1026", tx!!.groupValues[1])
        assertEquals("5000", tx.groupValues[2])
        // 149 gaps, |60 - 20| = 40 ms in all: 0.3 ms mean; the first second is the only zero second.
        assertTrue(line, line.contains(" | capture arrivals=150 gap_dev_ms=0.3 gap_worst_ms=60 gaps_over_50ms=1 zero_s=1 | rx stream=UPLINK "))
        assertTrue(line, line.endsWith(" | ${queue.logLine()}"))
        // The new fields are numbers only, in the periodic lines too.
        val periodic = logs.filter { it.startsWith("media pump: tx ") }
        assertEquals(3, periodic.size)
        // The first interval: the slow encode, 49 even gaps, the zero second.
        assertTrue(periodic[0], periodic[0].contains(" encode_us_avg=1080 encode_us_max=5000 | capture arrivals=50 gap_dev_ms=0.0 gap_worst_ms=20 gaps_over_50ms=0 zero_s=1 | "))
        // The second: the 60 ms gap from the first interval's last frame is this interval's; no slow encode, no zero second.
        assertTrue(periodic[1], periodic[1].contains(" encode_us_avg=1000 encode_us_max=1000 | capture arrivals=50 gap_dev_ms=0.8 gap_worst_ms=60 gaps_over_50ms=1 zero_s=0 | "))
        assertTrue(periodic[2], periodic[2].contains(" encode_us_avg=1000 encode_us_max=1000 | capture arrivals=50 gap_dev_ms=0.0 gap_worst_ms=20 gaps_over_50ms=0 zero_s=0 | "))
        // The counters stay cumulative on every line.
        for ((i, l) in periodic.withIndex()) assertTrue(l, l.startsWith("media pump: tx stream=DOWNLINK sent=${50 * (i + 1)} "))
        for (l in periodic + line) {
            val fields = Regex("""(encode_us_avg|encode_us_max|arrivals|gap_dev_ms|gap_worst_ms|gaps_over_50ms|zero_s)=(\S+)""").findAll(l).toList()
            assertEquals(l, 7, fields.size)
            for (f in fields) assertTrue(l, f.groupValues[2].matches(Regex("""\d+(\.\d)?""")))
            val sendq = l.substringAfter(" | sendq ", "")
            assertTrue(l, sendq.matches(Regex("""(?:[a-z_]+=\d+)(?: [a-z_]+=\d+){7}""")))
        }
    }

    @Test
    fun aChannelWithoutCountersAddsNoSendQueueSegment() {
        val port = FakePort()
        val pump = GatewayMediaPump(port, { true }, Clock(), log = {})
        pump.start()
        port.sink!!.onDownlink(frame(0))
        val line = pump.statsLine()
        assertFalse(line, line.contains("sendq"))
        assertTrue(line, Regex("""^tx [^|]* encode_us_avg=\d+ encode_us_max=\d+ \| capture arrivals=1 gap_dev_ms=0\.0 gap_worst_ms=0 gaps_over_50ms=0 zero_s=0 \| rx [^|]*$""").matches(line))
    }

    /**
     * U5 review round 1: `zero_s` counts each all-zero second wherever it falls, here the second and the fourth of five
     * (the third has one tone frame among 49 zero frames): 2 in the call, 1 in the intervals that hold them.
     */
    @Test
    fun allZeroSecondsAreCountedWhereverTheyFall() {
        val port = FakePort()
        val clock = Clock()
        val logs = ArrayList<String>()
        val pump = GatewayMediaPump(port, { true }, clock, statsEveryFrames = 50, log = { logs.add(it) })
        pump.start()
        val silent = ShortArray(MediaConstants.FRAME_SAMPLES)
        for (i in 0 until 250) {
            clock.now = i * 20L
            val second = i / 50
            val f = when (second) {
                1, 3 -> silent.copyOf()
                2 -> if (i == 120) frame(i) else silent.copyOf()
                else -> frame(i)
            }
            port.sink!!.onDownlink(f)
        }
        pump.stop()
        val zeros = logs.filter { it.startsWith("media pump: tx ") }.map { Regex(""" zero_s=(\d+) """).find(it)!!.groupValues[1].toInt() }
        assertEquals(listOf(0, 1, 0, 1, 0), zeros)
        val stop = logs.single { it.startsWith("media pump: stopped") }
        assertTrue(stop, stop.contains(" gaps_over_50ms=0 zero_s=2 | rx "))
        assertTrue(pump.statsLine(), pump.statsLine().contains(" zero_s=2 | rx "))
    }
}
