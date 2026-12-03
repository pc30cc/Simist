package com.example.simcompanion.protocol

import com.example.simcompanion.protocol.v1.Channel
import com.example.simcompanion.protocol.v1.Direction
import com.example.simcompanion.protocol.v1.PeerRole
import com.example.simcompanion.protocol.v1.envelope
import com.example.simcompanion.protocol.v1.ping
import com.google.protobuf.ByteString
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.assertThrows
import kotlin.random.Random

class EnvelopeReceiverPropertyTest {
    private val sid = ByteArray(16) { (0x40 + it).toByte() }

    private fun validPing(seq: Long) = envelope {
        protocolMajor = 1
        messageId = ByteString.copyFrom(ByteArray(16) { (seq + it).toByte() })
        sessionId = ByteString.copyFrom(sid)
        direction = Direction.DIRECTION_GATEWAY_TO_COMPANION
        channel = Channel.CHANNEL_CONTROL
        sequence = seq
        ping = ping { nonce = ByteString.copyFrom(byteArrayOf(1, 2, 3)) }
    }.toByteArray()

    private fun companion() = EnvelopeReceiver(PeerRole.PEER_ROLE_IOS_COMPANION, sid)

    @Test
    fun builtEnvelopeIsAccepted() {
        val v = companion().accept(1, validPing(1))
        assertTrue(v is EnvelopeVerdict.Accepted, "$v")
    }

    @Test
    fun mutatedAndRandomInputsNeverThrowAndFailClosed() {
        val rng = Random(0x5C0FFEE)
        val base = validPing(1)
        repeat(20_000) { iteration ->
            val input = when (iteration % 4) {
                0 -> base.copyOf().also { b -> repeat(1 + rng.nextInt(4)) { b[rng.nextInt(b.size)] = rng.nextInt(256).toByte() } }
                1 -> base.copyOf(rng.nextInt(base.size + 1))
                2 -> base + rng.nextBytes(rng.nextInt(64))
                else -> rng.nextBytes(rng.nextInt(512))
            }
            val r = companion()
            when (val v = r.accept(1 + rng.nextInt(3), input)) {
                is EnvelopeVerdict.RejectedFatal -> assertEquals(EnvelopeReceiver.State.FAILED, r.state)
                is EnvelopeVerdict.RejectedMessage, is EnvelopeVerdict.Accepted -> {
                    assertEquals(EnvelopeReceiver.State.OPEN, r.state)
                    assertTrue(r.lastSequence > 0uL, "a non-fatal verdict consumes a sequence number: $v")
                }
            }
        }
    }

    @Test
    fun failedStateIsSticky() {
        val r = companion()
        assertEquals(EnvelopeVerdict.RejectedFatal(EnvelopeRejection.MALFORMED_ENCODING), r.accept(1, byteArrayOf(0x0f)))
        repeat(3) { assertEquals(EnvelopeVerdict.RejectedFatal(EnvelopeRejection.FAILED), r.accept(1, validPing(2L + it))) }
    }

    @Test
    fun sequenceIsStrictlyIncreasingUnsigned() {
        val r = companion()
        assertTrue(r.accept(1, validPing(-2)) is EnvelopeVerdict.Accepted) // 2^64 - 2 as unsigned
        assertEquals(ULong.MAX_VALUE - 1uL, r.lastSequence)
        assertTrue(r.accept(1, validPing(-1)) is EnvelopeVerdict.Accepted)
        assertEquals(EnvelopeVerdict.RejectedFatal(EnvelopeRejection.SEQUENCE_REPLAY), r.accept(1, validPing(-1)))
    }

    @Test
    fun constructorValidatesAndCopiesInputs() {
        assertThrows<IllegalArgumentException> { EnvelopeReceiver(PeerRole.PEER_ROLE_IOS_COMPANION, ByteArray(15)) }
        assertThrows<IllegalArgumentException> { EnvelopeReceiver(PeerRole.PEER_ROLE_UNSPECIFIED, sid) }
        val mutable = sid.copyOf()
        val r = EnvelopeReceiver(PeerRole.PEER_ROLE_IOS_COMPANION, mutable)
        mutable.fill(0)
        assertTrue(r.accept(1, validPing(1)) is EnvelopeVerdict.Accepted, "receiver must not alias the caller's array")
    }
}
