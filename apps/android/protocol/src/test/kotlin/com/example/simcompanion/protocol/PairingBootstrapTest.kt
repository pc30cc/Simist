package com.example.simcompanion.protocol

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.DynamicTest
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.TestFactory
import org.junit.jupiter.api.assertThrows
import java.io.File

/** PB1 golden vectors (Python reference) and the window and attempt rules of PAIRING.md sections 3–4. */
class PairingBootstrapTest {
    private val root = Json.parseToJsonElement(
        File(System.getProperty("simcompanion.vectorsRoot"), "pairing/pairing-v1.json").readText(),
    ).jsonObject
    private val constants = Json.parseToJsonElement(
        File(System.getProperty("simcompanion.protocolRoot"), "constants.json").readText(),
    ).jsonObject["pairing"]!!.jsonObject

    private fun JsonObject.s(k: String) = this[k]!!.jsonPrimitive.content
    private fun JsonObject.hex(k: String) = s(k).chunked(2).map { it.toInt(16).toByte() }.toByteArray()
    private fun cases(k: String) = root[k]!!.jsonArray.map { it.jsonObject }

    @Test
    fun constantsMatchConstantsJson() {
        assertEquals(constants.s("text_prefix"), PairingConstants.TEXT_PREFIX)
        assertEquals(constants["format"]!!.jsonPrimitive.int, PairingConstants.FORMAT)
        assertEquals(constants["payload_bytes"]!!.jsonPrimitive.int, PairingConstants.PAYLOAD_BYTES)
        assertEquals(constants["attempt_id_bytes"]!!.jsonPrimitive.int, PairingConstants.ATTEMPT_ID_BYTES)
        assertEquals(constants["key_bytes"]!!.jsonPrimitive.int, PairingConstants.KEY_BYTES)
        assertEquals(constants["psk_bytes"]!!.jsonPrimitive.int, PairingConstants.PSK_BYTES)
        assertEquals(constants["max_text_chars"]!!.jsonPrimitive.int, PairingConstants.MAX_TEXT_CHARS)
        assertEquals(constants["window_ms"]!!.jsonPrimitive.int.toLong(), PairingConstants.WINDOW_MS)
        assertEquals(constants["max_failures"]!!.jsonPrimitive.int, PairingConstants.MAX_FAILURES)
        assertEquals(constants.s("prologue_marker"), PairingConstants.PROLOGUE_MARKER)
        assertEquals(constants["confirmation_code_digits"]!!.jsonPrimitive.int, PairingConstants.CONFIRMATION_CODE_DIGITS)
        assertEquals(
            constants["rejections"]!!.jsonArray.map { it.jsonPrimitive.content },
            PairingRejection.entries.map { it.name },
        )
    }

    @TestFactory
    fun encodeVectors() = cases("encode").map { c ->
        DynamicTest.dynamicTest(c.s("id")) {
            val b = PairingBootstrap(c.hex("attempt_id"), c.hex("gateway_static_public"), c.hex("psk"))
            assertEquals(c.s("text"), b.encode())
            assertArrayEquals(c.hex("prologue"), NoiseLinkAuthenticator.prologue(NoiseMode.PAIRING, b.binding()))
        }
    }

    @TestFactory
    fun decodeVectors() = cases("decode").map { c ->
        DynamicTest.dynamicTest(c.s("id")) {
            val e = c["expect"]!!.jsonObject
            val r = PairingBootstrap.decode(c.s("text"))
            if (e.s("result") == "OK") {
                val b = (r as PairingDecodeResult.Ok).bootstrap
                assertArrayEquals(e.hex("attempt_id"), b.attemptId)
                assertArrayEquals(e.hex("gateway_static_public"), b.gatewayStaticPublic)
                assertArrayEquals(e.hex("psk"), b.psk)
                assertArrayEquals(e.hex("prologue"), NoiseLinkAuthenticator.prologue(NoiseMode.PAIRING, b.binding()))
                assertEquals(c.s("text"), b.encode(), "canonical")
            } else {
                assertEquals(PairingDecodeResult.Rejected(PairingRejection.valueOf(e.s("reason"))), r)
            }
        }
    }

    @TestFactory
    fun confirmationCodeVectors() = cases("confirmation_code").map { c ->
        DynamicTest.dynamicTest(c.s("id")) {
            assertEquals(c.s("code"), PairingBootstrap.confirmationCode(c.hex("handshake_hash")))
        }
    }

    @Test
    fun aConfirmationCodeNeedsAFullHandshakeHash() {
        assertThrows<IllegalArgumentException> { PairingBootstrap.confirmationCode(ByteArray(20)) }
    }

    @Test
    fun everyRejectionHasAVector() {
        val reasons = cases("decode").mapNotNull { it["expect"]!!.jsonObject["reason"]?.jsonPrimitive?.content }.toSet()
        assertEquals(PairingRejection.entries.map { it.name }.toSet(), reasons)
    }

    @Test
    fun randomPayloadsRoundTrip() {
        val rnd = java.util.Random(7)
        repeat(500) {
            val attempt = ByteArray(8).also(rnd::nextBytes)
            val key = ByteArray(32).also(rnd::nextBytes).also { it[0] = 1 }
            val psk = ByteArray(32).also(rnd::nextBytes).also { it[31] = 1 }
            val text = PairingBootstrap(attempt, key, psk).encode()
            assertEquals(124, text.length)
            val b = (PairingBootstrap.decode(text) as PairingDecodeResult.Ok).bootstrap
            assertArrayEquals(attempt, b.attemptId)
            assertArrayEquals(key, b.gatewayStaticPublic)
            assertArrayEquals(psk, b.psk)
        }
    }

    @Test
    fun noSingleCharacterChangeOfAValidTextDecodesToTheSamePayload() {
        // Each base32 character carries payload bits, so changing one either changes the payload or is rejected.
        val text = cases("encode")[0].s("text")
        val original = (PairingBootstrap.decode(text) as PairingDecodeResult.Ok).bootstrap.payload()
        for (i in PairingConstants.TEXT_PREFIX.length until text.length) {
            for (c in "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567") {
                if (c == text[i]) continue
                val r = PairingBootstrap.decode(text.substring(0, i) + c + text.substring(i + 1))
                if (r is PairingDecodeResult.Ok) assertFalse(original.contentEquals(r.bootstrap.payload()), "position $i")
            }
        }
    }

    @Test
    fun toStringNeverShowsThePsk() {
        val b = PairingBootstrap(ByteArray(8) { 1 }, ByteArray(32) { 2 }, ByteArray(32) { 0x5a })
        assertFalse("5a" in b.toString().lowercase() || "90" in b.toString(), b.toString())
        assertEquals("PairingBootstrap(format=1)", b.toString())
        assertEquals("Ok(bootstrap=PairingBootstrap(format=1))", PairingDecodeResult.Ok(b).toString())
    }

    @Test
    fun eraseZeroesThePsk() {
        val b = PairingBootstrap(ByteArray(8), ByteArray(32) { 2 }, ByteArray(32) { 3 })
        b.erase()
        assertArrayEquals(ByteArray(32), b.psk)
        assertArrayEquals(ByteArray(32) { 2 }, b.gatewayStaticPublic)
    }

    @Test
    fun theConstructorRefusesBadFields() {
        assertThrows<IllegalArgumentException> { PairingBootstrap(ByteArray(7), ByteArray(32) { 1 }, ByteArray(32) { 1 }) }
        assertThrows<IllegalArgumentException> { PairingBootstrap(ByteArray(8), ByteArray(32), ByteArray(32) { 1 }) }
        assertThrows<IllegalArgumentException> { PairingBootstrap(ByteArray(8), ByteArray(32) { 1 }, ByteArray(32)) }
        assertThrows<IllegalArgumentException> { PairingBootstrap(ByteArray(8), ByteArray(31) { 1 }, ByteArray(32) { 1 }) }
    }

    // ---- Pairing window (gateway) ----

    private class Fake {
        var now = 1_000L
        var next = 1
        val random: (Int) -> ByteArray = { n -> ByteArray(n) { (next++).toByte() } }
    }

    private val gatewayKey = ByteArray(32) { 9 }

    @Test
    fun aWindowGivesItsPayloadUntilItExpires() {
        val f = Fake()
        val w = PairingWindow(gatewayKey, { f.now }, f.random)
        assertEquals(PairingWindow.State.IDLE, w.state)
        assertNull(w.bootstrap())
        val b = w.open()
        assertEquals(PairingWindow.State.OPEN, w.state)
        assertArrayEquals(gatewayKey, b.gatewayStaticPublic)
        assertArrayEquals(ByteArray(8) { (it + 1).toByte() }, b.attemptId)
        assertEquals(PairingConstants.WINDOW_MS, w.remainingMs())
        f.now += PairingConstants.WINDOW_MS - 1
        assertNotNull(w.bootstrap())
        assertEquals(1, w.remainingMs())
        f.now += 1
        assertNull(w.bootstrap(), "expired at window_ms")
        assertEquals(PairingWindow.State.EXPIRED, w.state)
        assertArrayEquals(ByteArray(32), b.psk, "the PSK is erased")
        assertEquals(0, w.remainingMs())
    }

    @Test
    fun aWindowIsSingleUse() {
        val f = Fake()
        val w = PairingWindow(gatewayKey, { f.now }, f.random)
        val b = w.open()
        assertTrue(w.paired(), "the first PAIRING consumes the open window")
        assertEquals(PairingWindow.State.CONSUMED, w.state)
        assertNull(w.bootstrap())
        assertArrayEquals(ByteArray(32), b.psk)
        w.handshakeFailed()
        assertFalse(w.paired(), "a second PAIRING on a consumed window is refused")
        assertEquals(PairingWindow.State.CONSUMED, w.state, "a closed window stays closed")
    }

    @Test
    fun aClosedWindowPairsNothing() {
        // A PAIRING whose message 3 opens after the window closed (expired, cancelled, failures, never opened) is refused.
        val cases = listOf<Pair<String, (PairingWindow, Fake) -> Unit>>(
            "never opened" to { _, _ -> },
            "expired" to { w, f -> w.open(); f.now += PairingConstants.WINDOW_MS },
            "cancelled" to { w, _ -> w.open(); w.cancel() },
            "too many failures" to { w, _ -> w.open(); repeat(PairingConstants.MAX_FAILURES) { w.handshakeFailed() } },
        )
        for ((name, close) in cases) {
            val f = Fake()
            val w = PairingWindow(gatewayKey, { f.now }, f.random)
            close(w, f)
            val before = w.state
            assertFalse(w.paired(), name)
            assertEquals(before, w.state, "$name: the state is unchanged")
        }
    }

    @Test
    fun ofConcurrentPairingsOnOneWindowOnlyOneConsumesIt() {
        val f = Fake()
        val w = PairingWindow(gatewayKey, { f.now }, f.random)
        w.open()
        val threads = 8
        val start = java.util.concurrent.CountDownLatch(1)
        val wins = java.util.concurrent.atomic.AtomicInteger()
        val pool = (1..threads).map { Thread { start.await(); if (w.paired()) wins.incrementAndGet() } }
        pool.forEach { it.start() }
        start.countDown()
        pool.forEach { it.join() }
        assertEquals(1, wins.get())
        assertEquals(PairingWindow.State.CONSUMED, w.state)
    }

    @Test
    fun aWindowClosesAfterMaxFailures() {
        val f = Fake()
        val w = PairingWindow(gatewayKey, { f.now }, f.random)
        w.open()
        repeat(PairingConstants.MAX_FAILURES - 1) { w.handshakeFailed() }
        assertEquals(PairingWindow.State.OPEN, w.state)
        w.handshakeFailed()
        assertEquals(PairingWindow.State.TOO_MANY_FAILURES, w.state)
        assertNull(w.bootstrap())
    }

    @Test
    fun reopeningGivesANewAttemptAndPskAndResetsTheFailures() {
        val f = Fake()
        val w = PairingWindow(gatewayKey, { f.now }, f.random)
        val first = w.open()
        repeat(PairingConstants.MAX_FAILURES - 1) { w.handshakeFailed() }
        val firstAttempt = first.attemptId
        val second = w.open()
        assertArrayEquals(ByteArray(32), first.psk, "the previous window's PSK is erased")
        assertFalse(firstAttempt.contentEquals(second.attemptId))
        w.handshakeFailed()
        assertEquals(PairingWindow.State.OPEN, w.state, "failures counted per window")
        w.cancel()
        assertEquals(PairingWindow.State.CANCELLED, w.state)
    }

    @Test
    fun aWindowZeroesTheRandomBytesItCopiedThePskFrom() {
        // ADR-0005 item 5: the window keeps one copy of the PSK (its bootstrap's), not the random source's array.
        val drawn = mutableListOf<ByteArray>()
        val w = PairingWindow(gatewayKey, { 0L }, { n -> ByteArray(n) { (it + 1).toByte() }.also { drawn += it } })
        val b = w.open()
        assertEquals(listOf(8, 32), drawn.map { it.size }, "attempt id first, then the PSK")
        assertArrayEquals(ByteArray(32), drawn[1], "the PSK source array is zeroed")
        assertArrayEquals(ByteArray(32) { (it + 1).toByte() }, b.psk, "the bootstrap keeps the PSK")
        assertArrayEquals(ByteArray(8) { (it + 1).toByte() }, b.attemptId)
    }

    @Test
    fun thePayloadAndTheQrTextAreUnchangedByTheirZeroing() {
        val b = PairingBootstrap(ByteArray(8) { 1 }, ByteArray(32) { 2 }, ByteArray(32) { 3 })
        assertArrayEquals(byteArrayOf(1, 0) + ByteArray(8) { 1 } + ByteArray(32) { 2 } + ByteArray(32) { 3 }, b.payload())
        val text = b.encode()
        assertArrayEquals(ByteArray(32) { 3 }, b.psk, "encode() zeroes its payload copy, not the PSK")
        val d = PairingBootstrap.decode(text)
        assertTrue(d is PairingDecodeResult.Ok)
        assertArrayEquals(b.payload(), (d as PairingDecodeResult.Ok).bootstrap.payload())
    }

    @Test
    fun aWindowRefusesARandomSourceThatGivesZeros() {
        val w = PairingWindow(gatewayKey, { 0L }, { n -> ByteArray(n) })
        assertThrows<IllegalStateException> { w.open() }
        assertNull(w.bootstrap())
    }

    // ---- Pairing attempt (companion) ----

    @Test
    fun anAttemptHoldsAScannedPayloadForTheWindowLength() {
        val f = Fake()
        val a = PairingAttempt { f.now }
        assertEquals(PairingAttempt.State.EMPTY, a.state)
        val text = cases("encode")[0].s("text")
        assertTrue(a.scan(text) is PairingDecodeResult.Ok)
        assertEquals(PairingAttempt.State.HELD, a.state)
        f.now += PairingConstants.WINDOW_MS - 1
        assertNotNull(a.bootstrap())
        f.now += 1
        assertNull(a.bootstrap())
        assertEquals(PairingAttempt.State.EXPIRED, a.state)
        assertNull(a.confirmed())
    }

    @Test
    fun aRejectedScanHoldsNothingAndKeepsAnEarlierPayload() {
        val f = Fake()
        val a = PairingAttempt { f.now }
        assertEquals(PairingDecodeResult.Rejected(PairingRejection.BAD_PREFIX), a.scan("hello"))
        assertNull(a.bootstrap())
        a.scan(cases("encode")[0].s("text"))
        a.scan("SCPB:")
        assertNotNull(a.bootstrap(), "a bad scan does not drop the payload already held")
    }

    @Test
    fun confirmationErasesThePskAndKeepsTheGatewayKey() {
        val f = Fake()
        val a = PairingAttempt { f.now }
        val c = cases("encode")[0]
        a.scan(c.s("text"))
        val held = a.bootstrap()!!
        assertArrayEquals(c.hex("gateway_static_public"), a.confirmed())
        assertEquals(PairingAttempt.State.CONFIRMED, a.state)
        assertNull(a.bootstrap())
        assertArrayEquals(ByteArray(32), held.psk)
    }

    @Test
    fun cancellingErasesThePayload() {
        val a = PairingAttempt { 0L }
        a.scan(cases("encode")[0].s("text"))
        val held = a.bootstrap()!!
        a.cancel()
        assertEquals(PairingAttempt.State.CANCELLED, a.state)
        assertNull(a.bootstrap())
        assertArrayEquals(ByteArray(32), held.psk)
    }
}
