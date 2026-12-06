package com.example.simcompanion.securesession

import com.example.simcompanion.protocol.Handshake
import com.example.simcompanion.protocol.HandshakeResult
import com.example.simcompanion.protocol.LinkFraming
import com.example.simcompanion.protocol.NoiseHandshakeEngine
import com.example.simcompanion.protocol.NoiseKeyring
import com.example.simcompanion.protocol.NoiseLinkAuthenticator
import com.example.simcompanion.protocol.NoiseMode
import com.example.simcompanion.protocol.PairingWindow
import com.example.simcompanion.protocol.ProtocolLimits
import com.example.simcompanion.protocol.v1.PeerRole
import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import java.security.SecureRandom

/**
 * NoiseLinkAuthenticator (:protocol) over the real secure-session library through the Kotlin binding:
 * the LK1 AUTHENTICATE phase between a companion (initiator) and a gateway (responder), with the
 * handshake records passed directly between the two sides.
 */
class NoiseLinkAuthenticatorTest {
    private val psk = ByteArray(32) { (it * 13 + 5).toByte() } // synthetic test PSK
    private val gatewayKeys = generateStaticKeypair()
    private val companionKeys = generateStaticKeypair()

    private fun companion(psk: ByteArray? = this.psk, gatewayPublic: ByteArray = gatewayKeys.publicKey) =
        InMemoryNoiseKeyring(companionKeys.privateKey, gatewayPublic, psk)

    private fun gateway(psk: ByteArray? = this.psk) = InMemoryNoiseKeyring(gatewayKeys.privateKey, psk = psk)

    /** Both sides' results and every record sent, with an optional record filter (tampering). */
    private class Exchange {
        var companion: HandshakeResult? = null
        var gateway: HandshakeResult? = null
        val wire = mutableListOf<Pair<String, ByteArray>>()
    }

    private fun run(
        co: InMemoryNoiseKeyring,
        gw: InMemoryNoiseKeyring,
        channel: LinkFraming.Channel = LinkFraming.Channel.CONTROL,
        tamper: (from: String, index: Int, record: ByteArray) -> ByteArray = { _, _, r -> r },
    ): Exchange {
        val x = Exchange()
        val queue = ArrayDeque<() -> Unit>()
        lateinit var coRun: Handshake
        lateinit var gwRun: Handshake
        fun deliver(from: String, record: ByteArray) {
            val r = tamper(from, x.wire.size, record)
            x.wire += from to r
            queue.addLast { if (from == "co") gwRun.onRecord(channel, r) else coRun.onRecord(channel, r) }
        }
        gwRun = NoiseLinkAuthenticator(gw).start(PeerRole.PEER_ROLE_ANDROID_GATEWAY, { _, r -> deliver("gw", r) }) { x.gateway = it }
        coRun = NoiseLinkAuthenticator(co).start(PeerRole.PEER_ROLE_IOS_COMPANION, { _, r -> deliver("co", r) }) { x.companion = it }
        while (queue.isNotEmpty()) queue.removeFirst().invoke()
        return x
    }

    private fun HandshakeResult?.session() = (this as HandshakeResult.Success).session

    /** A pairing followed by one record each way, so that both sides have confirmed the session and pinned. */
    private fun pair(co: InMemoryNoiseKeyring, gw: InMemoryNoiseKeyring) {
        val x = run(co, gw)
        val cs = x.companion.session()
        val gs = x.gateway.session()
        assertNotNull(gs.open(cs.seal(byteArrayOf(1))!!))
        assertNotNull(cs.open(gs.seal(byteArrayOf(2))!!))
    }

    @Test
    fun pairingThenReconnectGiveAuthenticatedSessionsWithEqualIds() {
        val co = companion()
        val gw = gateway()
        val first = run(co, gw)
        assertEquals(listOf("co", "gw", "co"), first.wire.map { it.first }, "XKpsk3: three messages")
        assertEquals(NoiseMode.PAIRING.wire, first.wire[0].second[0].toInt())
        val cs = first.companion.session()
        val gs = first.gateway.session()
        assertTrue(cs.authenticated && gs.authenticated)
        assertEquals(ProtocolLimits.SESSION_ID_BYTES, cs.sessionId.size)
        assertArrayEquals(cs.sessionId, gs.sessionId)
        assertFalse(cs.sessionId.all { it == 0.toByte() })
        assertArrayEquals(companionKeys.publicKey, gw.pinnedPeer, "the gateway pins the companion's key when message 3 opens")
        assertNull(co.pinnedPeer, "the companion pins only once a record from the gateway opens")
        val msg = "an envelope".toByteArray()
        assertArrayEquals(msg, gs.open(cs.seal(msg)!!))
        assertNull(co.pinnedPeer, "sealing confirms nothing")
        assertArrayEquals(msg, cs.open(gs.seal(msg)!!))
        assertArrayEquals(gatewayKeys.publicKey, co.pinnedPeer)

        val second = run(co, gw)
        assertEquals(listOf("co", "gw"), second.wire.map { it.first }, "KK: two messages")
        assertEquals(NoiseMode.RECONNECT.wire, second.wire[0].second[0].toInt())
        val cs2 = second.companion.session()
        val gs2 = second.gateway.session()
        assertArrayEquals(cs2.sessionId, gs2.sessionId)
        assertFalse(cs2.sessionId.contentEquals(cs.sessionId), "every handshake gives a new session id")
        assertArrayEquals(msg, gs2.open(cs2.seal(msg)!!))
        assertNull(gs.open(cs2.seal(msg)!!), "a record of the new session does not open in the old one")
    }

    @Test
    fun wrongPskFailsAtTheGatewayAndNothingIsPinned() {
        val wrong = psk.copyOf().also { it[31] = (it[31].toInt() xor 0x80).toByte() }
        val gw = gateway()
        val co = companion(psk = wrong)
        val x = run(co, gw)
        assertTrue(x.gateway is HandshakeResult.Failure, "${x.gateway}")
        assertNull(gw.pinnedPeer)
        // XKpsk3: the PSK enters at message 3, which the companion writes, so its own handshake finishes; nothing from
        // the gateway will ever open in that session, so the companion never pins and pairs again next time.
        assertTrue(x.companion is HandshakeResult.Success, "${x.companion}")
        assertNull(co.pinnedPeer)
        assertEquals(NoiseMode.PAIRING, co.initiatorMode())
    }

    @Test
    fun wrongGatewayKeyFromTheQrFails() {
        val other = generateStaticKeypair()
        val x = run(companion(gatewayPublic = other.publicKey), gateway())
        assertTrue(x.gateway is HandshakeResult.Failure, "${x.gateway}")
        assertTrue(x.companion !is HandshakeResult.Success, "${x.companion}")
    }

    @Test
    fun changingTheModeByteFailsTheHandshake() {
        val co = companion()
        val gw = gateway()
        pair(co, gw) // so both sides could also run RECONNECT
        val x = run(co, gw) { from, i, r ->
            if (from == "co" && i == 0) r.copyOf().also { it[0] = NoiseMode.PAIRING.wire.toByte() } else r
        }
        assertTrue(x.gateway is HandshakeResult.Failure, "the mode byte is bound into the prologue: ${x.gateway}")
        assertTrue(x.companion !is HandshakeResult.Success)
    }

    @Test
    fun theGatewayRefusesWhatItCannotRun() {
        val noPsk = run(companion(), gateway(psk = null))
        assertEquals(HandshakeResult.Failure("cannot run PAIRING: no pairing window"), noPsk.gateway)
        val co = companion()
        pair(co, gateway()) // the companion pins; a fresh gateway has no pin
        val notPaired = run(co, gateway())
        assertEquals(HandshakeResult.Failure("cannot run RECONNECT"), notPaired.gateway)
    }

    @Test
    fun handshakeRecordsOnlyOnControl() {
        val x = run(companion(), gateway(), channel = LinkFraming.Channel.BULK)
        assertEquals(HandshakeResult.Failure("handshake record on BULK"), x.gateway)
    }

    @Test
    fun everyBitFlipOfEveryHandshakeRecordFailsTheReceiver() {
        var cases = 0
        for (record in 0 until 3) {
            val len = run(companion(), gateway()).wire[record].second.size
            for (bit in 0 until len * 8) {
                val x = run(companion(), gateway()) { _, i, r ->
                    if (i == record) r.copyOf().also { it[bit / 8] = (it[bit / 8].toInt() xor (1 shl (bit % 8))).toByte() } else r
                }
                val receiver = if (record % 2 == 0) x.gateway else x.companion
                assertTrue(receiver is HandshakeResult.Failure, "record $record bit $bit: $receiver")
                cases++
            }
        }
        // XKpsk3: mode byte + message 1 (e, tag) = 49; message 2 (e, tag) = 48; message 3 (s + tag, tag) = 64
        assertEquals((49 + 48 + 64) * 8, cases)
    }

    @Test
    fun sealedRecordsFailClosed() {
        val x = run(companion(), gateway())
        val cs = x.companion.session()
        val gs = x.gateway.session()
        val r1 = cs.seal("one".toByteArray())!!
        val r2 = cs.seal("two".toByteArray())!!
        assertNull(gs.open(r2), "out of order")
        assertNull(gs.open(r1), "the session ended with the failed record")
        assertNull(cs.seal(ByteArray(maxPayloadLen().toInt() + 1)), "too large to seal: null, not an exception")
        assertNotNull(cs.seal(ByteArray(maxPayloadLen().toInt())))
    }

    /** [inner], recording what the authenticator reports to it: failed handshakes and key confirmations. */
    private class Recording(private val inner: NoiseKeyring) : NoiseKeyring {
        val failed = mutableListOf<String>()
        val confirmed = mutableListOf<String>()
        override fun initiatorMode() = inner.initiatorMode()
        override fun newHandshake(mode: NoiseMode, initiator: Boolean, prologue: ByteArray): NoiseHandshakeEngine? =
            inner.newHandshake(mode, initiator, prologue)
        override fun pairingBinding() = inner.pairingBinding()
        override fun handshakeFailed(mode: NoiseMode?, initiator: Boolean) {
            failed += "$mode ${if (initiator) "initiator" else "responder"}"
            inner.handshakeFailed(mode, initiator)
        }
        override fun sessionConfirmed(mode: NoiseMode, initiator: Boolean) {
            confirmed += "$mode ${if (initiator) "initiator" else "responder"}"
            inner.sessionConfirmed(mode, initiator)
        }
    }

    /** One record into a fresh gateway authenticator over [gw]: every record it sent, and what it reported. */
    private fun intoFreshGateway(gw: NoiseKeyring, record: ByteArray): Pair<List<ByteArray>, HandshakeResult?> {
        val sent = mutableListOf<ByteArray>()
        var result: HandshakeResult? = null
        NoiseLinkAuthenticator(gw).start(PeerRole.PEER_ROLE_ANDROID_GATEWAY, { _, r -> sent += r }) { result = it }
            .onRecord(LinkFraming.Channel.CONTROL, record)
        return sent to result
    }

    /**
     * The refusal contract before a session exists (LINK.md 5.2 "Failure"; ADR-0005 amendment 2026-12-06, decision 1),
     * over the real library and the gateway's own keyring: a gateway paired with another iPhone (another pinned key) and
     * a gateway that lost its pin (reinstalled, or unpaired while the iPhone was away) each refuse the companion's real
     * KK message 1, send nothing in answer, and report one failed RECONNECT as responder, which the pairing window does
     * not count (PairingKeyringTest.aRefusedReconnectDoesNotCountAgainstTheWindow).
     */
    @Test
    fun aRefusedReconnectSendsNothing() {
        val co = companion()
        pair(co, gateway()) // the companion pins the gateway: its next handshake is KK
        assertEquals(NoiseMode.RECONNECT, co.initiatorMode())
        val sent = mutableListOf<ByteArray>()
        NoiseLinkAuthenticator(co).start(PeerRole.PEER_ROLE_IOS_COMPANION, { _, r -> sent += r }) {}
        val message1 = sent.single()
        assertEquals(NoiseMode.RECONNECT.wire, message1[0].toInt())
        val rng = SecureRandom()
        fun window() = PairingWindow(gatewayKeys.publicKey, { 0L }, { n -> ByteArray(n).also(rng::nextBytes) })
        val gatewayKey = { gatewayKeys.privateKey.copyOf() }
        val refusing = listOf(
            "other keys" to GatewayNoiseKeyring(gatewayKey, window(), pinnedPeer = generateStaticKeypair().publicKey),
            "no pin" to GatewayNoiseKeyring(gatewayKey, window()),
        )
        for ((name, keyring) in refusing) {
            val gw = Recording(keyring)
            val (answer, result) = intoFreshGateway(gw, message1)
            assertTrue(result is HandshakeResult.Failure, "$name: $result")
            assertEquals(0, answer.size, "$name: nothing is sent in answer")
            assertEquals(listOf("RECONNECT responder"), gw.failed, name)
            assertEquals(emptyList<String>(), gw.confirmed, name)
        }
        assertEquals(HandshakeResult.Failure("cannot run RECONNECT"), intoFreshGateway(GatewayNoiseKeyring(gatewayKey, window()), message1).second)
        assertTrue((intoFreshGateway(refusing[0].second, message1).second as HandshakeResult.Failure).reason.startsWith("noise "))
    }

    /**
     * Recorded with ADR-0005 item 7 and R23, pre-existing and not changed (ADR-0005 amendment 2026-12-06; LINK.md 6): a
     * recorded real KK message 1, replayed by anyone in range, completes the gateway's KK responder each time (message 2
     * and a session), but nothing opens in such a session, since the replayer has no keys: a record of the recorded
     * session does not open, and no key confirmation happens. If the replayer then sends nothing, the gateway's driver
     * leaves NEGOTIATING at its negotiate timeout for RECONNECTING (LinkDriverTest.silentPeerTimesOutIntoReconnect); a
     * further replayed or forged record fails to open there, a definitive NEGOTIATE failure (the sealed
     * Close(PROTOCOL_ERROR), then the idle pause; LINK.md 6).
     */
    @Test
    fun aReplayedReconnectMessage1CompletesTheResponderButNothingOpens() {
        val co = companion()
        val gw = gateway()
        pair(co, gw)
        val recorded = run(co, gw) // a KK between the paired phones, recorded by a listener in range
        assertEquals(listOf("co", "gw"), recorded.wire.map { it.first })
        val message1 = recorded.wire[0].second
        val record = recorded.companion.session().seal("an envelope".toByteArray())!!
        val replayed = (1..2).map {
            val rec = Recording(gw)
            val (answer, result) = intoFreshGateway(rec, message1)
            assertEquals(1, answer.size, "message 2")
            assertEquals(48, answer.single().size, "KK message 2: e and the tag of an empty payload")
            val s = result.session()
            assertTrue(s.authenticated)
            assertNull(s.open(record), "a record of the recorded session does not open in the replayed one")
            assertEquals(emptyList<String>(), rec.confirmed, "no key confirmation")
            assertEquals(emptyList<String>(), rec.failed)
            s.sessionId
        }
        assertFalse(replayed[0].contentEquals(replayed[1]), "each replay gets a new responder ephemeral")
        assertFalse(replayed.any { it.contentEquals(recorded.gateway.session().sessionId) })
        assertArrayEquals("an envelope".toByteArray(), recorded.gateway.session().open(record), "the record opens in its own session")
    }

    @Test
    fun cancelReleasesTheHandshake() {
        val co = companion()
        var result: HandshakeResult? = null
        val h = NoiseLinkAuthenticator(co).start(PeerRole.PEER_ROLE_IOS_COMPANION, { _, _ -> }) { result = it }
        h.cancel()
        h.onRecord(LinkFraming.Channel.CONTROL, ByteArray(48))
        assertNull(result, "nothing is reported after cancel")
        assertNull(co.pinnedPeer)
    }
}
