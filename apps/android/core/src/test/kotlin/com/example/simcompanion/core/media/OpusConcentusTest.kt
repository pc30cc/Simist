package com.example.simcompanion.core.media

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

/**
 * Concentus Opus with the media.opus profile, and the sender → receiver path with the jitter buffer. Synthetic signal,
 * host only: none of this is evidence for G2-MEDIA. Quality is judged by correlation, never by bytes.
 */
class OpusConcentusTest {
    private val frames = 100

    private fun roundTrip(drop: Set<Int> = emptySet()): Pair<ShortArray, MediaReceiver> {
        val sender = MediaSender(MediaStream.DOWNLINK, ConcentusOpusEncoder(), initialSequence = 65500, initialTimestamp = 0xFFFF_F000L)
        val receiver = MediaReceiver(MediaStream.DOWNLINK, ConcentusOpusDecoder())
        val out = ArrayList<Short>()
        var now = 0L
        var i = 0
        // Pull until every frame of the stream was played or concealed (no tail of concealment after its end).
        while (receiver.stats().let { it.played + it.lost } < frames) {
            if (i < frames) {
                val rec = sender.frame(SyntheticSignal.frame(i))!!
                if (i !in drop) receiver.onRecord(rec, now + 3)
            }
            i++
            now += 20
            val pcm = receiver.pull(now)
            if (receiver.lastAction != PullAction.BUFFERING) out.addAll(pcm.toList())
        }
        return out.toShortArray() to receiver
    }

    @Test
    fun encodesEveryFrameWithinTheLimits() {
        val enc = ConcentusOpusEncoder()
        var total = 0
        for (i in 0 until 50) {
            val p = enc.encode(SyntheticSignal.frame(i))!!
            assertTrue(p.size in 1..MediaConstants.MAX_PAYLOAD_BYTES)
            total += p.size
        }
        // 32 kbit/s for 1 s is 4000 bytes; constrained VBR stays near it.
        assertTrue(total in 2000..6000, "total $total")
        assertNull(enc.encode(ShortArray(319)))
        assertNull(enc.encode(ShortArray(640)))
    }

    @Test
    fun cleanRoundTripCorrelates() {
        val (out, rx) = roundTrip()
        val ref = SyntheticSignal.samples(frames)
        val score = Correlation.score(ref, out, from = 2 * 320, to = (frames - 8) * 320)
        assertTrue(score > 0.9, "correlation $score")
        val s = rx.stats()
        assertEquals(frames.toLong(), s.played)
        assertEquals(0L, s.lost)
        assertEquals(0L, rx.decodeFailures)
    }

    @Test
    fun singleLossesUseFecAndStillCorrelate() {
        val drop = setOf(20, 40, 60, 80)
        val (out, rx) = roundTrip(drop)
        val s = rx.stats()
        assertEquals(4L, s.fec)
        assertEquals(0L, s.plc)
        assertEquals(0L, rx.decodeFailures)
        val score = Correlation.score(SyntheticSignal.samples(frames), out, from = 2 * 320, to = (frames - 8) * 320)
        assertTrue(score > 0.8, "correlation with FEC $score")
    }

    @Test
    fun burstLossUsesPlc() {
        val (out, rx) = roundTrip(setOf(30, 31, 32))
        val s = rx.stats()
        assertEquals(2L, s.plc)
        assertEquals(1L, s.fec)
        assertEquals(0L, rx.decodeFailures)
        assertEquals(frames * 320, out.size)
    }

    @Test
    fun decoderRefusesGarbageWithoutThrowing() {
        val dec = ConcentusOpusDecoder()
        // A TOC byte announcing 120 ms of CELT frames with no data, and a truncated packet: no frame, no exception.
        assertNull(dec.decode(byteArrayOf(0xFF.toByte())))
        assertNotNull(dec.conceal())
    }

    @Test
    fun receiverCountsInvalidRecords() {
        val rx = MediaReceiver(MediaStream.DOWNLINK, ConcentusOpusDecoder())
        assertNull(rx.onRecord(ByteArray(5), 0))
        assertNull(rx.onRecord(MediaFrame.encode(MediaStream.UPLINK, 1, 960, byteArrayOf(1)), 0))
        assertEquals(1, rx.frameErrorCount(MediaFrameError.TOO_SHORT))
        assertEquals(1, rx.frameErrorCount(MediaFrameError.WRONG_STREAM))
        assertTrue(rx.logLine().contains("TOO_SHORT=1"), rx.logLine())
    }
}
