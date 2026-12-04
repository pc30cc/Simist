package com.example.simcompanion.securesession

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.assertThrows
import java.io.File

/**
 * The Rust secure-session core through its Kotlin binding (UniFFI + JNA), on the JVM with the host
 * library built with `vector-testing` (ADR-0005 checklist items 5 and 7; spike, PROPOSED).
 */
class SecureSessionBindingTest {
    private fun hex(s: String): ByteArray = ByteArray(s.length / 2) { s.substring(2 * it, 2 * it + 2).toInt(16).toByte() }
    private fun ByteArray.hex(): String = joinToString("") { "%02x".format(it) }

    private val vectors: JsonArray by lazy {
        val path = System.getProperty("simcompanion.secureVectors") ?: error("simcompanion.secureVectors not set")
        Json.parseToJsonElement(File(path).readText()).jsonObject["vectors"]!!.jsonArray
    }

    private fun JsonObject.str(k: String) = this[k]!!.jsonPrimitive.content
    private fun JsonObject.bytes(k: String) = hex(str(k))
    private fun JsonObject.optBytes(k: String) = this[k]?.let { hex(it.jsonPrimitive.content) }
    private fun JsonObject.psk(k: String) = this[k]?.jsonArray?.single()?.jsonPrimitive?.content?.let(::hex)

    @Test
    fun libraryIsTheVectorTestingHostBuild() {
        assertTrue(vectorTestingEnabled(), "the JVM tests need the host library built with vector-testing")
        assertEquals("Noise_XKpsk3_25519_ChaChaPoly_SHA256", pairingPattern())
        assertEquals("Noise_KK_25519_ChaChaPoly_SHA256", reconnectPattern())
        assertEquals(65_535u - 16u, maxPayloadLen())
    }

    @Test
    fun publishedVectorsReplayThroughTheKotlinBinding() {
        var messages = 0
        val names = mutableListOf<String>()
        for (element in vectors) {
            val v = element.jsonObject
            val name = v.str("protocol_name")
            names += name
            val init = vectorTestingHandshake(name, true, v.bytes("init_static"), v.optBytes("init_remote_static"),
                v.psk("init_psks"), v.bytes("init_prologue"), v.bytes("init_ephemeral"))
            val resp = vectorTestingHandshake(name, false, v.bytes("resp_static"), v.optBytes("resp_remote_static"),
                v.psk("resp_psks"), v.bytes("resp_prologue"), v.bytes("resp_ephemeral"))
            val msgs = v["messages"]!!.jsonArray.map { it.jsonObject }
            var i = 0
            while (!init.isFinished()) {
                val (s, r) = if (i % 2 == 0) init to resp else resp to init
                val wire = s.writeMessage(msgs[i].bytes("payload"))
                assertEquals(msgs[i].str("ciphertext"), wire.hex(), "$name handshake message $i")
                assertArrayEquals(msgs[i].bytes("payload"), r.readMessage(wire))
                i++
            }
            assertEquals(v.str("handshake_hash"), init.handshakeHash()!!.hex(), "$name handshake hash")
            assertArrayEquals(init.handshakeHash(), resp.handshakeHash())
            val (si, sr) = init.intoSession() to resp.intoSession()
            for (j in i until msgs.size) {
                val (s, r) = if (j % 2 == 0) si to sr else sr to si
                val wire = s.seal(msgs[j].bytes("payload"))
                assertEquals(msgs[j].str("ciphertext"), wire.hex(), "$name transport message $j")
                assertArrayEquals(msgs[j].bytes("payload"), r.open(wire))
            }
            messages += msgs.size
            listOf(init, resp, si, sr).forEach { it.close() }
        }
        assertEquals(listOf("Noise_KK_25519_ChaChaPoly_SHA256", "Noise_XKpsk3_25519_ChaChaPoly_SHA256"), names.sorted())
        assertEquals(12, messages)
    }

    private val psk = ByteArray(32) { (it * 37 + 11).toByte() } // synthetic test PSK
    private val prologue = "simcompanion test prologue v0".toByteArray()

    private class Paired(val c: NoiseHandshake, val g: NoiseHandshake, val gateway: StaticKeypair, val companion: StaticKeypair)

    private fun pair(): Paired {
        val gateway = generateStaticKeypair()
        val companion = generateStaticKeypair()
        val c = NoiseHandshake.pairingInitiator(companion.privateKey, gateway.publicKey, psk, prologue)
        val g = NoiseHandshake.pairingResponder(gateway.privateKey, psk, prologue)
        g.readMessage(c.writeMessage(ByteArray(0)))
        c.readMessage(g.writeMessage(ByteArray(0)))
        assertArrayEquals("hello gateway".toByteArray(), g.readMessage(c.writeMessage("hello gateway".toByteArray())))
        return Paired(c, g, gateway, companion)
    }

    @Test
    fun pairingThenReconnectThroughTheBinding() {
        val p = pair()
        assertTrue(p.c.isFinished() && p.g.isFinished())
        assertArrayEquals(p.companion.publicKey, p.g.peerStatic(), "the gateway learns the companion's key")
        val cs = p.c.intoSession()
        val gs = p.g.intoSession()
        repeat(20) { n ->
            val rec = ByteArray(n * 100 + 1) { (it xor n).toByte() }
            assertArrayEquals(rec, gs.open(cs.seal(rec)))
            assertArrayEquals(rec, cs.open(gs.seal(rec)))
        }
        val c2 = NoiseHandshake.reconnect(true, p.companion.privateKey, p.gateway.publicKey, prologue)
        val g2 = NoiseHandshake.reconnect(false, p.gateway.privateKey, p.companion.publicKey, prologue)
        g2.readMessage(c2.writeMessage(ByteArray(0)))
        c2.readMessage(g2.writeMessage(ByteArray(0)))
        assertArrayEquals("after reconnect".toByteArray(), g2.intoSession().open(c2.intoSession().seal("after reconnect".toByteArray())))
    }

    @Test
    fun errorsArriveAsSecureExceptionsAndPoisonTheObject() {
        val gateway = generateStaticKeypair()
        val companion = generateStaticKeypair()
        val wrongPsk = psk.copyOf().also { it[0] = (it[0].toInt() xor 1).toByte() }
        val c = NoiseHandshake.pairingInitiator(companion.privateKey, gateway.publicKey, wrongPsk, prologue)
        val g = NoiseHandshake.pairingResponder(gateway.privateKey, psk, prologue)
        g.readMessage(c.writeMessage(ByteArray(0)))
        c.readMessage(g.writeMessage(ByteArray(0)))
        val m3 = c.writeMessage(ByteArray(0))
        assertThrows<SecureException.Rejected> { g.readMessage(m3) }
        assertTrue(g.isPoisoned())
        assertThrows<SecureException.Poisoned> { g.readMessage(m3) }
        assertThrows<SecureException.Poisoned> { g.intoSession() }

        assertThrows<SecureException.InvalidKey> { NoiseHandshake.pairingResponder(ByteArray(31), psk, prologue) }
        assertThrows<SecureException.InvalidKey> { NoiseHandshake.pairingResponder(gateway.privateKey, ByteArray(16), prologue) }
        val early = NoiseHandshake.pairingResponder(gateway.privateKey, psk, prologue)
        assertThrows<SecureException.OutOfTurn> { early.writeMessage(ByteArray(0)) }
    }

    @Test
    fun recordsAreFailClosedAndUseAfterCloseIsRefused() {
        val p = pair()
        val cs = p.c.intoSession()
        val gs = p.g.intoSession()
        assertTrue(p.c.isPoisoned(), "the handshake object is spent after intoSession")
        assertThrows<SecureException.Poisoned> { p.c.writeMessage(ByteArray(0)) }
        val r1 = cs.seal("record 1".toByteArray())
        val r2 = cs.seal("record 2".toByteArray())
        assertThrows<SecureException.Rejected> { gs.open(r2) } // out of order
        assertTrue(gs.isPoisoned())
        assertThrows<SecureException.Poisoned> { gs.open(r1) }
        assertThrows<SecureException.TooLarge> { cs.seal(ByteArray(maxPayloadLen().toInt() + 1)) }
        assertFalse(cs.isPoisoned(), "an oversized record is refused without using a nonce")
        cs.close()
        // UniFFI refuses calls on a destroyed object instead of touching freed memory.
        assertThrows<IllegalStateException> { cs.seal(ByteArray(1)) }
    }

    @Test
    fun everyBitFlipOfMessage3IsRejectedThroughTheBinding() {
        val gateway = generateStaticKeypair()
        val companion = generateStaticKeypair()
        val ce = ByteArray(32) { 7 }
        val ge = ByteArray(32) { 9 }
        fun fresh() = vectorTestingHandshake(pairingPattern(), true, companion.privateKey, gateway.publicKey, psk, prologue, ce) to
            vectorTestingHandshake(pairingPattern(), false, gateway.privateKey, null, psk, prologue, ge)
        val (c0, g0) = fresh()
        val m1 = c0.writeMessage(ByteArray(0)); g0.readMessage(m1)
        val m2 = g0.writeMessage(ByteArray(0)); c0.readMessage(m2)
        val m3 = c0.writeMessage("payload".toByteArray())
        var checked = 0
        for (byte in m3.indices) for (bit in 0 until 8) {
            val (c, g) = fresh()
            assertArrayEquals(m1, c.writeMessage(ByteArray(0))); g.readMessage(m1)
            assertArrayEquals(m2, g.writeMessage(ByteArray(0))); c.readMessage(m2)
            val bad = m3.copyOf().also { it[byte] = (it[byte].toInt() xor (1 shl bit)).toByte() }
            assertThrows<SecureException> { g.readMessage(bad) }
            assertTrue(g.isPoisoned())
            checked++
            c.close(); g.close()
        }
        // XKpsk3 message 3: encrypted static key (32 + 16 tag) + payload (7 + 16 tag).
        assertEquals((32 + 16 + 7 + 16) * 8, checked)
        assertArrayEquals("payload".toByteArray(), g0.readMessage(m3), "the unmodified message still completes")
        assertTrue(g0.isFinished())
    }
}
