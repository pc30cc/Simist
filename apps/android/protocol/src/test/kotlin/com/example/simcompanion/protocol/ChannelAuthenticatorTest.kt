package com.example.simcompanion.protocol

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

/**
 * ChannelAuthenticator's message flow over LS1 with the toy engine (not cryptography; the real KK runs in
 * :securesession ChannelAuthenticatorBindingTest). Like Noise, a different prologue fails message 1.
 */
class ChannelAuthenticatorTest {
    private val sid = ByteArray(16) { (0x10 + it).toByte() }
    private val offer = ByteArray(16) { (0xA0 + it).toByte() }

    private class ToyChannelKeyring(var secret: Int, var pinned: Boolean = true) : ChannelKeyring {
        val prologues = mutableListOf<ByteArray>()
        override fun newChannelHandshake(initiator: Boolean, prologue: ByteArray): NoiseHandshakeEngine? {
            if (!pinned) return null
            prologues += prologue
            return ToyEngine(2, initiator, secret, null, prologue) {}
        }
    }

    /** Both sides over LS1 byte pipes; returns (companion result, gateway result, records seen on the wire). */
    private fun run(
        companion: ToyChannelKeyring,
        gateway: ToyChannelKeyring,
        companionOffer: ByteArray = offer,
        companionSid: ByteArray = sid,
        companionPurpose: Int = 1,
    ): Triple<ChannelHandshakeResult?, ChannelHandshakeResult?, Int> {
        var cRes: ChannelHandshakeResult? = null
        var gRes: ChannelHandshakeResult? = null
        val toGateway = ArrayDeque<ByteArray>()
        val toCompanion = ArrayDeque<ByteArray>()
        var wire = 0
        val cDef = StreamDeframer()
        val gDef = StreamDeframer()
        val g = ChannelAuthenticator(gateway).start(false, sid, offer, 1, { toCompanion += StreamFraming.encode(it, 256); wire++ }) {
            gRes = it
            gDef.handshakeFinished()
        }
        val c = ChannelAuthenticator(companion).start(true, companionSid, companionOffer, companionPurpose, {
            toGateway += StreamFraming.encode(it, 256)
            wire++
        }) {
            cRes = it
            cDef.handshakeFinished()
        }
        while (toGateway.isNotEmpty() || toCompanion.isNotEmpty()) {
            // Byte-at-a-time delivery: LS1 reassembles the handshake records.
            toGateway.removeFirstOrNull()?.forEach { b -> assertNull(gDef.feed(byteArrayOf(b)) { g.onRecord(it) }) }
            toCompanion.removeFirstOrNull()?.forEach { b -> assertNull(cDef.feed(byteArrayOf(b)) { c.onRecord(it) }) }
        }
        return Triple(cRes, gRes, wire)
    }

    @Test
    fun bothSidesFinishWithEqualSessionIdsAndSwitchTheLimit() {
        val companion = ToyChannelKeyring(7)
        val gateway = ToyChannelKeyring(7)
        val (c, g, wire) = run(companion, gateway)
        assertTrue(c is ChannelHandshakeResult.Success, "$c")
        assertTrue(g is ChannelHandshakeResult.Success, "$g")
        c as ChannelHandshakeResult.Success
        g as ChannelHandshakeResult.Success
        assertEquals(2, wire, "KK: two handshake messages")
        assertTrue(c.session.sessionId.contentEquals(g.session.sessionId))
        val expected = (ChannelPrologue.build(sid, offer, 1) as ChannelPrologueResult.Built).prologue
        assertTrue(companion.prologues.single().contentEquals(expected))
        assertTrue(gateway.prologues.single().contentEquals(expected))
        val sealed = c.session.seal(byteArrayOf(42))!!
        assertTrue(g.session.open(sealed)!!.contentEquals(byteArrayOf(42)))
    }

    @Test
    fun aStaleOfferAnotherSessionOrPurposeFailsAtMessageOne() {
        for ((o, s, p) in listOf(
            Triple(ByteArray(16) { 9 }, sid, 1),
            Triple(offer, ByteArray(16), 1),
            Triple(offer, sid, 2),
        )) {
            val (c, g, wire) = run(ToyChannelKeyring(7), ToyChannelKeyring(7), o, s, p)
            assertTrue(g is ChannelHandshakeResult.Failure, "gateway: $g")
            assertNull(c, "the companion learns of it only when the channel closes")
            assertEquals(1, wire)
        }
    }

    @Test
    fun anotherKeyFails() {
        val (_, g, _) = run(ToyChannelKeyring(7), ToyChannelKeyring(8))
        assertTrue(g is ChannelHandshakeResult.Failure)
    }

    @Test
    fun noPinnedKeyOrBadPrologueInputsFailWithoutSending() {
        var r: ChannelHandshakeResult? = null
        var sent = 0
        ChannelAuthenticator(ToyChannelKeyring(1, pinned = false)).start(true, sid, offer, 1, { sent++ }) { r = it }
        assertEquals(ChannelHandshakeResult.Failure("no keys for CHANNEL"), r)
        ChannelAuthenticator(ToyChannelKeyring(1)).start(true, sid.copyOf(15), offer, 1, { sent++ }) { r = it }
        assertEquals(ChannelHandshakeResult.Failure("no channel prologue: BAD_SESSION_ID"), r)
        ChannelAuthenticator(ToyChannelKeyring(1)).start(true, sid, offer, 3, { sent++ }) { r = it }
        assertEquals(ChannelHandshakeResult.Failure("no channel prologue: UNKNOWN_PURPOSE"), r)
        assertEquals(0, sent)
    }

    @Test
    fun aHandshakePayloadFailsAndRecordsAfterTheEndAreIgnored() {
        var r: ChannelHandshakeResult? = null
        val keyring = ToyChannelKeyring(5)
        val h = ChannelAuthenticator(keyring).start(false, sid, offer, 1, {}) { r = it }
        val init = ToyEngine(2, true, 5, null, keyring.let { (ChannelPrologue.build(sid, offer, 1) as ChannelPrologueResult.Built).prologue }) {}
        h.onRecord(init.writeMessage(byteArrayOf(1)))
        assertEquals(ChannelHandshakeResult.Failure("unexpected handshake payload"), r)
        h.onRecord(byteArrayOf(0))
        assertEquals(ChannelHandshakeResult.Failure("unexpected handshake payload"), r, "done is called once")
    }
}
