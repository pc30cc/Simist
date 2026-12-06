package com.example.simcompanion.gateway.media

import com.example.simcompanion.core.media.ConcentusOpusDecoder
import com.example.simcompanion.core.media.ConcentusOpusEncoder
import com.example.simcompanion.core.media.MediaConstants
import com.example.simcompanion.core.media.MediaFrame
import com.example.simcompanion.core.media.MediaSender
import com.example.simcompanion.core.media.MediaStream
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
}
