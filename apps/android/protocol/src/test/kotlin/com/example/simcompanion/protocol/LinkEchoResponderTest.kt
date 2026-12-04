package com.example.simcompanion.protocol

import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Test
import kotlin.random.Random

/** Loopback whose send can be made to overflow or to corrupt units (test-only). */
private class LoopTransport(override val maxUnitBytes: Int) : UnitTransport {
    var peer: LoopTransport? = null
    private var handler: ((ByteArray) -> Unit)? = null
    var overflow = false
    var mutate: ((ByteArray) -> ByteArray)? = null

    override fun send(unit: ByteArray) {
        if (overflow) throw TransportOverflowException("test overflow")
        val out = mutate?.invoke(unit.copyOf()) ?: unit.copyOf()
        peer!!.handler!!.invoke(out)
    }

    override fun onReceive(handler: (ByteArray) -> Unit) {
        this.handler = handler
    }

    override fun close() {
        handler = null
    }
}

class LinkEchoResponderTest {
    private class Rig(mtu: Int) {
        val proberSide = LoopTransport(mtu)
        val echoSide = LoopTransport(mtu)
        init {
            proberSide.peer = echoSide
            echoSide.peer = proberSide
        }
        val prober = RecordLink(proberSide)
        val echo = LinkEchoResponder(RecordLink(echoSide))
        val got = mutableListOf<Pair<LinkFraming.Channel, ByteArray>>()
        val proberErrors = mutableListOf<LinkFramingError>()
        val failures = mutableListOf<String>()
        init {
            prober.onRecord = { ch, b -> got += ch to b }
            prober.onError = { proberErrors += it }
            echo.onFailure = { failures += it }
        }
    }

    @Test
    fun echoesEveryRecordUnchangedOnItsChannel() {
        val rig = Rig(mtu = 20)
        val rnd = Random(7)
        val sent = listOf(1, 10, 11, 172, 173, 1_000, 4_096, ProtocolLimits.MAX_LOGICAL_PAYLOAD_BYTES).mapIndexed { i, n ->
            LinkFraming.Channel.entries[i % 3] to rnd.nextBytes(n)
        }
        for ((ch, b) in sent) rig.prober.send(ch, b)
        assertEquals(sent.size, rig.got.size)
        sent.zip(rig.got).forEach { (s, g) ->
            assertEquals(s.first, g.first)
            assertArrayEquals(s.second, g.second)
        }
        assertEquals(sent.size.toLong(), rig.echo.recordsEchoed)
        assertEquals(sent.sumOf { it.second.size }.toLong(), rig.echo.bytesEchoed)
        assertNull(rig.echo.failure)
        assertEquals(emptyList<LinkFramingError>(), rig.proberErrors)
    }

    @Test
    fun overflowFailsOnceAndStopsEchoing() {
        val rig = Rig(mtu = 182)
        rig.echoSide.overflow = true
        rig.prober.send(LinkFraming.Channel.CONTROL, byteArrayOf(1, 2, 3))
        rig.prober.send(LinkFraming.Channel.CONTROL, byteArrayOf(4))
        assertEquals(listOf("overflow: test overflow"), rig.failures)
        assertEquals(0L, rig.echo.recordsEchoed)
        assertEquals(0, rig.got.size)
    }

    @Test
    fun malformedUnitIsAnLf1FailureAndLaterRecordsAreIgnored() {
        val rig = Rig(mtu = 182)
        rig.proberSide.mutate = { u -> u.also { it[0] = 0x23 } } // wrong LF1 version
        rig.prober.send(LinkFraming.Channel.CONTROL, byteArrayOf(1))
        assertEquals("LF1 UNSUPPORTED_VERSION", rig.echo.failure)
        rig.proberSide.mutate = null
        rig.prober.send(LinkFraming.Channel.CONTROL, byteArrayOf(2))
        assertEquals(1, rig.failures.size)
        assertEquals(0L, rig.echo.recordsEchoed)
    }
}
