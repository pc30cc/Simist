package com.example.simcompanion.protocol

import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import kotlin.random.Random

/**
 * Synchronous in-memory loopback: [send] on one end delivers the unit to the other end's handler.
 * Test-only; it records every unit size it carries so tests can check MTU compliance.
 */
private class InMemoryUnitTransport(override val maxUnitBytes: Int) : UnitTransport {
    private var handler: ((ByteArray) -> Unit)? = null
    var peer: InMemoryUnitTransport? = null
    val sentSizes = mutableListOf<Int>()

    override fun send(unit: ByteArray) {
        sentSizes += unit.size
        peer!!.handler!!.invoke(unit.copyOf())
    }

    override fun onReceive(handler: (ByteArray) -> Unit) {
        this.handler = handler
    }

    override fun close() {
        handler = null
    }

    companion object {
        fun pair(maxUnitBytes: Int): Pair<InMemoryUnitTransport, InMemoryUnitTransport> {
            val a = InMemoryUnitTransport(maxUnitBytes)
            val b = InMemoryUnitTransport(maxUnitBytes)
            a.peer = b
            b.peer = a
            return a to b
        }
    }
}

/** LF1 records end to end over a [UnitTransport] (LINK.md section 6). */
class RecordLinkTest {
    private data class Got(val channel: LinkFraming.Channel, val bytes: ByteArray)

    private fun bytes(n: Int, seed: Int) = Random(seed).nextBytes(n)

    /** Wire a sender link to a receiver link over a fresh loopback; collect what B receives. */
    private fun link(mtu: Int): Triple<RecordLink, InMemoryUnitTransport, MutableList<Got>> {
        val (ta, tb) = InMemoryUnitTransport.pair(mtu)
        val a = RecordLink(ta)
        val b = RecordLink(tb)
        val got = mutableListOf<Got>()
        b.onRecord = { ch, data -> got += Got(ch, data) }
        b.onError = { e -> throw AssertionError("unexpected LF1 error $e") }
        return Triple(a, ta, got)
    }

    @Test
    fun smallRecordFitsOneUnit() {
        val (a, ta, got) = link(mtu = 185)
        val rec = bytes(40, 1)
        a.send(LinkFraming.Channel.CONTROL, rec)
        assertEquals(1, ta.sentSizes.size, "a 40-byte record fits one 185-byte unit")
        assertEquals(1, got.size)
        assertEquals(LinkFraming.Channel.CONTROL, got[0].channel)
        assertArrayEquals(rec, got[0].bytes)
    }

    @Test
    fun largeRecordFragmentsToMtuAndReassembles() {
        val mtu = 32
        val (a, ta, got) = link(mtu)
        val rec = bytes(5_000, 2)
        a.send(LinkFraming.Channel.BULK, rec)
        assertTrue(ta.sentSizes.size > 1, "a 5 000-byte record must fragment at MTU $mtu")
        assertTrue(ta.sentSizes.all { it <= mtu }, "every unit respects the MTU")
        assertEquals(1, got.size)
        assertArrayEquals(rec, got[0].bytes)
    }

    @Test
    fun sequentialRecordsArriveInOrder() {
        val (a, _, got) = link(mtu = 64)
        val recs = (0 until 50).map { bytes(1 + it * 7, 100 + it) }
        recs.forEach { a.send(LinkFraming.Channel.CONTROL, it) }
        assertEquals(recs.size, got.size)
        recs.indices.forEach { assertArrayEquals(recs[it], got[it].bytes, "record $it") }
    }

    @Test
    fun everyChannelIsCarried() {
        val (a, _, got) = link(mtu = 48)
        val byChannel = LinkFraming.Channel.entries.associateWith { bytes(300, it.wire) }
        byChannel.forEach { (ch, rec) -> a.send(ch, rec) }
        assertEquals(byChannel.size, got.size)
        got.forEach { g -> assertArrayEquals(byChannel.getValue(g.channel), g.bytes) }
    }

    @Test
    fun bothDirectionsAreIndependent() {
        val (ta, tb) = InMemoryUnitTransport.pair(40)
        val a = RecordLink(ta)
        val b = RecordLink(tb)
        val atB = mutableListOf<ByteArray>()
        val atA = mutableListOf<ByteArray>()
        b.onRecord = { _, d -> atB += d }
        a.onRecord = { _, d -> atA += d }
        val ab = bytes(400, 7)
        val ba = bytes(250, 8)
        a.send(LinkFraming.Channel.CONTROL, ab)
        b.send(LinkFraming.Channel.CONTROL, ba)
        assertArrayEquals(ab, atB.single())
        assertArrayEquals(ba, atA.single())
    }

    /** The sender's per-channel sequence must wrap at 0xFFFF exactly as the reassembler expects. */
    @Test
    fun sequenceWrapsWithoutDesync() {
        val (a, _, got) = link(mtu = 64)
        val n = 0x10000 + 3
        repeat(n) { a.send(LinkFraming.Channel.CONTROL, byteArrayOf((it and 0xFF).toByte())) }
        assertEquals(n, got.size, "no record lost across the 0xFFFF wrap")
        assertEquals(((n - 1) and 0xFF).toByte(), got.last().bytes[0])
    }

    /** A rejected record sends nothing and must not advance the sequence (else the next record desyncs). */
    @Test
    fun rejectedRecordDoesNotDesyncTheSequence() {
        val (a, ta, got) = link(mtu = 64)
        a.send(LinkFraming.Channel.CONTROL, bytes(10, 1))
        val sentBefore = ta.sentSizes.size
        assertThrows(IllegalArgumentException::class.java) { a.send(LinkFraming.Channel.CONTROL, ByteArray(0)) }
        assertThrows(IllegalArgumentException::class.java) {
            a.send(LinkFraming.Channel.CONTROL, ByteArray(ProtocolLimits.MAX_RECORD_BYTES + 1))
        }
        assertEquals(sentBefore, ta.sentSizes.size, "a rejected record puts nothing on the transport")
        val next = bytes(20, 2)
        a.send(LinkFraming.Channel.CONTROL, next) // would raise UNEXPECTED_RECORD_SEQ at B if seq had advanced
        assertEquals(2, got.size)
        assertArrayEquals(next, got[1].bytes)
    }

    @Test
    fun malformedUnitSurfacesAnLf1Error() {
        val (ta, tb) = InMemoryUnitTransport.pair(64)
        RecordLink(ta)
        val b = RecordLink(tb)
        var error: LinkFramingError? = null
        b.onError = { error = it }
        // A unit with an unsupported LF1 version nibble (0x2_) delivered straight to B.
        ta.send(byteArrayOf(0x23, 1, 0, 0, 0, 0, 0, 0, 0, 1, 0x7F))
        assertEquals(LinkFramingError.UNSUPPORTED_VERSION, error)
    }
}
