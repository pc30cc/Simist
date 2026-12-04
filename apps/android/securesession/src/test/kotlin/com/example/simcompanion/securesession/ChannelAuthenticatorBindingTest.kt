package com.example.simcompanion.securesession

import com.example.simcompanion.protocol.ChannelAuthenticator
import com.example.simcompanion.protocol.ChannelHandshakeResult
import com.example.simcompanion.protocol.ChannelPrologue
import com.example.simcompanion.protocol.ChannelPrologueResult
import com.example.simcompanion.protocol.NoiseLinkAuthenticator
import com.example.simcompanion.protocol.NoiseMode
import com.example.simcompanion.protocol.StreamDeframer
import com.example.simcompanion.protocol.StreamFraming
import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

/**
 * ChannelAuthenticator (:protocol) over the real secure-session library (KK through the UniFFI binding), with every
 * handshake record carried as an LS1 frame (LINK.md 5.3; ADR-0008 PROPOSED). Synthetic per-run keys and ids.
 */
class ChannelAuthenticatorBindingTest {
    private val gatewayKeys = generateStaticKeypair()
    private val companionKeys = generateStaticKeypair()
    private val controlSessionId = ByteArray(16) { (0x10 + it).toByte() }
    private val offerId = ByteArray(16) { (0xA0 + it).toByte() }

    private fun companion(peer: ByteArray? = gatewayKeys.publicKey) = PinnedChannelKeyring({ companionKeys.privateKey.copyOf() }) { peer }
    private fun gateway(peer: ByteArray? = companionKeys.publicKey) = PinnedChannelKeyring({ gatewayKeys.privateKey.copyOf() }) { peer }

    private class Result(var companion: ChannelHandshakeResult? = null, var gateway: ChannelHandshakeResult? = null, val wire: MutableList<ByteArray> = mutableListOf())

    private fun run(
        co: PinnedChannelKeyring,
        gw: PinnedChannelKeyring,
        coSession: ByteArray = controlSessionId,
        coOffer: ByteArray = offerId,
        coPurpose: Int = 1,
    ): Result {
        val r = Result()
        val toGw = ArrayDeque<ByteArray>()
        val toCo = ArrayDeque<ByteArray>()
        val gwDef = StreamDeframer()
        val coDef = StreamDeframer()
        val g = ChannelAuthenticator(gw).start(false, controlSessionId, offerId, 1, { toCo += StreamFraming.encode(it, 256); r.wire += it }) {
            r.gateway = it
            gwDef.handshakeFinished()
        }
        val c = ChannelAuthenticator(co).start(true, coSession, coOffer, coPurpose, { toGw += StreamFraming.encode(it, 256); r.wire += it }) {
            r.companion = it
            coDef.handshakeFinished()
        }
        while (toGw.isNotEmpty() || toCo.isNotEmpty()) {
            toGw.removeFirstOrNull()?.let { assertNull(gwDef.feed(it) { rec -> g.onRecord(rec) }) }
            toCo.removeFirstOrNull()?.let { assertNull(coDef.feed(it) { rec -> c.onRecord(rec) }) }
        }
        return r
    }

    @Test
    fun kkChannelHandshakeOverLs1() {
        val r = run(companion(), gateway())
        val c = r.companion as ChannelHandshakeResult.Success
        val g = r.gateway as ChannelHandshakeResult.Success
        assertEquals(2, r.wire.size, "KK: two messages")
        assertEquals(48, r.wire[0].size, "message 1: e (32) + empty payload tag (16)")
        assertEquals(48, r.wire[1].size)
        assertTrue(r.wire.all { it.size <= 256 }, "within the LS1 handshake limit")
        assertArrayEquals(c.session.sessionId, g.session.sessionId)
        assertFalse(c.session.sessionId.contentEquals(controlSessionId))
        // Each direction in order, through the channel's own cipher state.
        val big = ByteArray(65_000) { it.toByte() }
        assertArrayEquals(big, g.session.open(c.session.seal(big)!!))
        assertArrayEquals(byteArrayOf(7), c.session.open(g.session.seal(byteArrayOf(7))!!))
        // A replayed record fails (implicit nonces).
        val once = c.session.seal(byteArrayOf(1))!!
        assertArrayEquals(byteArrayOf(1), g.session.open(once))
        assertNull(g.session.open(once))
        c.session.close()
        g.session.close()
    }

    @Test
    fun staleOfferOtherSessionOrPurposeFailAtMessageOne() {
        for ((s, o, p) in listOf(
            Triple(controlSessionId, ByteArray(16) { 9 }, 1),
            Triple(ByteArray(16), offerId, 1),
            Triple(controlSessionId, offerId, 2),
        )) {
            val r = run(companion(), gateway(), s, o, p)
            assertTrue(r.gateway is ChannelHandshakeResult.Failure, "${r.gateway}")
            assertNull(r.companion)
            assertEquals(1, r.wire.size, "the gateway answers nothing")
        }
    }

    @Test
    fun anotherKeyOrNoPinFails() {
        val stranger = generateStaticKeypair()
        val r = run(PinnedChannelKeyring({ stranger.privateKey.copyOf() }) { gatewayKeys.publicKey }, gateway())
        assertTrue(r.gateway is ChannelHandshakeResult.Failure, "${r.gateway}")
        val unpaired = run(companion(peer = null), gateway())
        assertEquals(ChannelHandshakeResult.Failure("no keys for CHANNEL"), unpaired.companion)
        assertNull(unpaired.gateway)
    }

    @Test
    fun aControlReconnectMessageOneIsNotAChannelMessageOne() {
        // The LK1 RECONNECT prologue differs from every channel prologue (mode byte 2 vs 3 and the binding).
        val rc = NoiseLinkAuthenticator.prologue(NoiseMode.RECONNECT)
        val ch = (ChannelPrologue.build(controlSessionId, offerId, 1) as ChannelPrologueResult.Built).prologue
        assertFalse(ch.copyOf(rc.size).contentEquals(rc))
        val m1 = NoiseHandshake.reconnect(true, companionKeys.privateKey, gatewayKeys.publicKey, rc).writeMessage(ByteArray(0))
        var res: ChannelHandshakeResult? = null
        ChannelAuthenticator(gateway()).start(false, controlSessionId, offerId, 1, {}) { res = it }.onRecord(m1)
        assertTrue(res is ChannelHandshakeResult.Failure, "$res")
    }

    @Test
    fun eachHandshakeReadsThePrivateKeyOnceAndTheKeyringZeroesThatCopy() {
        // DECISIONS D19 item 4: one copy per channel handshake, zeroed once the handshake object exists (our copy only;
        // the copies inside the binding and snow are RA-001's residual).
        val handedOut = mutableListOf<ByteArray>()
        fun counting(k: ByteArray): () -> ByteArray? = { k.copyOf().also { handedOut += it } }
        val co = PinnedChannelKeyring(counting(companionKeys.privateKey)) { gatewayKeys.publicKey }
        val gw = PinnedChannelKeyring(counting(gatewayKeys.privateKey)) { companionKeys.publicKey }
        repeat(2) {
            val r = run(co, gw)
            assertTrue(r.companion is ChannelHandshakeResult.Success && r.gateway is ChannelHandshakeResult.Success, "${r.companion} ${r.gateway}")
        }
        assertEquals(4, handedOut.size, "one read per side and channel handshake")
        assertTrue(handedOut.all { k -> k.all { it.toInt() == 0 } }, "every copy was zeroed")
    }

    @Test
    fun aPrivateKeyThatCannotBeReadRefusesTheChannel() {
        val r = run(PinnedChannelKeyring({ null }) { gatewayKeys.publicKey }, gateway())
        assertEquals(ChannelHandshakeResult.Failure("no keys for CHANNEL"), r.companion)
        assertNull(r.gateway)
        var res: ChannelHandshakeResult? = null
        val m1 = NoiseHandshake.reconnect(true, companionKeys.privateKey, gatewayKeys.publicKey,
            (ChannelPrologue.build(controlSessionId, offerId, 1) as ChannelPrologueResult.Built).prologue).writeMessage(ByteArray(0))
        ChannelAuthenticator(PinnedChannelKeyring({ null }) { companionKeys.publicKey }).start(false, controlSessionId, offerId, 1, {}) { res = it }
            .onRecord(m1)
        assertEquals(ChannelHandshakeResult.Failure("no keys for CHANNEL"), res)
    }
}
