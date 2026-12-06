package com.example.simcompanion.securesession

import com.example.simcompanion.protocol.Handshake
import com.example.simcompanion.protocol.HandshakeResult
import com.example.simcompanion.protocol.LinkFraming
import com.example.simcompanion.protocol.NoiseKeyring
import com.example.simcompanion.protocol.NoiseLinkAuthenticator
import com.example.simcompanion.protocol.NoiseMode
import com.example.simcompanion.protocol.PairingAttempt
import com.example.simcompanion.protocol.PairingBootstrap
import com.example.simcompanion.protocol.PairingConstants
import com.example.simcompanion.protocol.PairingDecodeResult
import com.example.simcompanion.protocol.PairingWindow
import com.example.simcompanion.protocol.v1.PeerRole
import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import java.security.SecureRandom

/**
 * PB1 pairing (PAIRING.md; ADR-0007 PROPOSED) over the real secure-session library: the gateway's [GatewayNoiseKeyring]
 * with a [PairingWindow], the companion's [CompanionNoiseKeyring] with a [PairingAttempt] that scanned the window's QR
 * text, and NoiseLinkAuthenticator between them.
 */
class PairingKeyringTest {
    private var now = 0L
    private val rng = SecureRandom()
    private val gatewayKeys = generateStaticKeypair()
    private val windowChanges = mutableListOf<PairingWindow.State>()
    private val window = PairingWindow(gatewayKeys.publicKey, { now }, { n -> ByteArray(n).also(rng::nextBytes) })
    private val gateway = GatewayNoiseKeyring(key(gatewayKeys.privateKey), window) { windowChanges += it }

    /** A key source as the apps have one (D19 item 4): a new copy per handshake, which the keyring zeroes. */
    private fun key(k: ByteArray): () -> ByteArray? = { k.copyOf() }

    private fun companion(text: String?): CompanionNoiseKeyring {
        val attempt = PairingAttempt { now }
        if (text != null) assertTrue(attempt.scan(text) is PairingDecodeResult.Ok)
        return CompanionNoiseKeyring(key(generateStaticKeypair().privateKey), attempt)
    }

    private class Exchange(var companion: HandshakeResult? = null, var gateway: HandshakeResult? = null)

    private fun run(co: NoiseKeyring, gw: NoiseKeyring): Exchange {
        val x = Exchange()
        val queue = ArrayDeque<() -> Unit>()
        lateinit var coRun: Handshake
        lateinit var gwRun: Handshake
        gwRun = NoiseLinkAuthenticator(gw).start(PeerRole.PEER_ROLE_ANDROID_GATEWAY, { c, r -> queue.addLast { coRun.onRecord(c, r) } }) {
            x.gateway = it
        }
        coRun = NoiseLinkAuthenticator(co).start(PeerRole.PEER_ROLE_IOS_COMPANION, { c, r -> queue.addLast { gwRun.onRecord(c, r) } }) {
            x.companion = it
        }
        while (queue.isNotEmpty()) queue.removeFirst().invoke()
        return x
    }

    private fun HandshakeResult?.session() = (this as HandshakeResult.Success).session

    /** Runs a handshake and one record each way (key confirmation on both sides). */
    private fun runAndConfirm(co: NoiseKeyring, gw: NoiseKeyring): Exchange {
        val x = run(co, gw)
        val cs = x.companion.session()
        val gs = x.gateway.session()
        assertNotNull(gs.open(cs.seal(byteArrayOf(1))!!))
        assertNotNull(cs.open(gs.seal(byteArrayOf(2))!!))
        return x
    }

    @Test
    fun aScannedQrPairsOnceAndThenReconnectsWithKk() {
        val text = gateway.openWindow().encode()
        val co = companion(text)
        val x = run(co, gateway)
        assertEquals(PairingWindow.State.CONSUMED, window.state, "message 3 opened: the window is used up")
        assertEquals(listOf(PairingWindow.State.OPEN, PairingWindow.State.CONSUMED), windowChanges)
        assertNotNull(gateway.pinnedPeer)
        assertNull(co.pinnedPeer, "the companion waits for the gateway's first record")
        assertNotNull(x.companion.session().open(x.gateway.session().seal(byteArrayOf(5))!!))
        assertArrayEquals(gatewayKeys.publicKey, co.pinnedPeer)
        assertEquals(PairingAttempt.State.CONFIRMED, co.attempt.state)
        assertNull(co.attempt.bootstrap(), "the scanned PSK is erased")
        assertEquals(NoiseMode.RECONNECT, co.initiatorMode())
        val again = runAndConfirm(co, gateway)
        assertTrue(again.gateway is HandshakeResult.Success)
    }

    @Test
    fun theSameQrCannotPairASecondCompanion() {
        val text = gateway.openWindow().encode()
        runAndConfirm(companion(text), gateway)
        val second = run(companion(text), gateway)
        assertEquals(HandshakeResult.Failure("cannot run PAIRING: no pairing window"), second.gateway)
    }

    /**
     * Runs several handshakes at once over one FIFO of records, so their messages interleave (each message 1, then
     * each message 2, then each message 3). [beforeRecord] runs before each delivered record, with its index.
     */
    private fun runInterleaved(pairs: List<Pair<NoiseKeyring, NoiseKeyring>>, beforeRecord: (Int) -> Unit = {}): List<Exchange> {
        val queue = ArrayDeque<() -> Unit>()
        val out = pairs.map { (co, gw) ->
            val x = Exchange()
            lateinit var coRun: Handshake
            lateinit var gwRun: Handshake
            gwRun = NoiseLinkAuthenticator(gw).start(PeerRole.PEER_ROLE_ANDROID_GATEWAY, { c, r -> queue.addLast { coRun.onRecord(c, r) } }) {
                x.gateway = it
            }
            coRun = NoiseLinkAuthenticator(co).start(PeerRole.PEER_ROLE_IOS_COMPANION, { c, r -> queue.addLast { gwRun.onRecord(c, r) } }) {
                x.companion = it
            }
            x
        }
        var i = 0
        while (queue.isNotEmpty()) {
            beforeRecord(i++)
            queue.removeFirst().invoke()
        }
        return out
    }

    @Test
    fun ofTwoConcurrentPairingsWithOneQrOnlyTheFirstPairs() {
        // Two iPhones scanned the same QR and run PAIRING at the same time: both responders start while the window is
        // open, but only the PAIRING whose message 3 opens first consumes it; the other is refused and pins nothing.
        val text = gateway.openWindow().encode()
        val first = companion(text)
        val second = companion(text)
        val (a, b) = runInterleaved(listOf(first to gateway, second to gateway))
        assertTrue(a.gateway is HandshakeResult.Success, "${a.gateway}")
        assertEquals(HandshakeResult.Failure("noise PairingRefused"), b.gateway)
        assertEquals(PairingWindow.State.CONSUMED, window.state)
        assertEquals(listOf(PairingWindow.State.OPEN, PairingWindow.State.CONSUMED), windowChanges)
        // The gateway pinned the first iPhone; the second never sees a gateway record, so it never confirms or pins.
        assertNotNull(a.companion.session().open(a.gateway.session().seal(byteArrayOf(7))!!))
        assertArrayEquals(gatewayKeys.publicKey, first.pinnedPeer)
        assertNull(second.pinnedPeer)
        assertEquals(PairingAttempt.State.HELD, second.attempt.state, "the second iPhone never reached key confirmation")
        // The pin is the first iPhone's: it reconnects, the second cannot.
        assertTrue(runAndConfirm(first, gateway).gateway is HandshakeResult.Success)
    }

    @Test
    fun aMessage3ThatArrivesAfterTheWindowExpiredIsRefused() {
        // The responder started inside the window, but message 3 (record 2 of the run) opens only after it expired.
        val text = gateway.openWindow().encode()
        val co = companion(text)
        val (x) = runInterleaved(listOf(co to gateway)) { i -> if (i == 2) now += PairingConstants.WINDOW_MS }
        assertEquals(HandshakeResult.Failure("noise PairingRefused"), x.gateway)
        assertNull(gateway.pinnedPeer)
        assertNull(co.pinnedPeer)
        assertEquals(PairingWindow.State.EXPIRED, window.state)
    }

    @Test
    fun aMessage3ThatArrivesAfterTheUserCancelledIsRefused() {
        val text = gateway.openWindow().encode()
        val co = companion(text)
        val (x) = runInterleaved(listOf(co to gateway)) { i -> if (i == 2) window.cancel() }
        assertEquals(HandshakeResult.Failure("noise PairingRefused"), x.gateway)
        assertNull(gateway.pinnedPeer)
        assertEquals(PairingWindow.State.CANCELLED, window.state)
    }

    @Test
    fun aQrFromAnotherWindowFailsAndCounts() {
        val stale = gateway.openWindow().encode()
        gateway.openWindow() // the user reopened the window: new attempt id and PSK
        val x = run(companion(stale), gateway)
        assertTrue(x.gateway is HandshakeResult.Failure, "${x.gateway}")
        assertNull(gateway.pinnedPeer)
        assertEquals(PairingWindow.State.OPEN, window.state, "one failure does not close the window")
    }

    @Test
    fun aQrWithAnotherGatewaysKeyFailsAndPinsNothing() {
        // A substituted QR: the right attempt id and PSK, but another device's static key.
        val b = gateway.openWindow()
        val forged = PairingBootstrap(b.attemptId, generateStaticKeypair().publicKey, b.psk)
        val co = companion(forged.encode())
        val x = run(co, gateway)
        assertTrue(x.gateway is HandshakeResult.Failure, "${x.gateway}")
        assertTrue(x.companion !is HandshakeResult.Success)
        assertNull(gateway.pinnedPeer)
        assertNull(co.pinnedPeer)
        assertEquals(PairingWindow.State.OPEN, window.state, "one failure does not close the window")
    }

    @Test
    fun anAttemptIdChangedInTheQrFailsTheHandshake() {
        // Same gateway key and PSK, another attempt id: only the prologue binding differs.
        val b = gateway.openWindow()
        val forged = PairingBootstrap(b.attemptId.also { it[0] = (it[0].toInt() xor 1).toByte() }, b.gatewayStaticPublic, b.psk)
        val x = run(companion(forged.encode()), gateway)
        assertTrue(x.gateway is HandshakeResult.Failure, "${x.gateway}")
        assertTrue(x.companion !is HandshakeResult.Success)
    }

    @Test
    fun anExpiredWindowRefusesPairing() {
        val text = gateway.openWindow().encode()
        val co = companion(text)
        now += PairingConstants.WINDOW_MS
        assertEquals(PairingWindow.State.EXPIRED, window.state)
        // The companion's own copy expired too, so it does not even start a PAIRING.
        val x = run(co, gateway)
        assertEquals(HandshakeResult.Failure("no pairing bootstrap for PAIRING"), x.companion)
        // A companion that scanned later (its own clock) still finds the gateway's window closed.
        val late = run(companion(text), gateway)
        assertEquals(HandshakeResult.Failure("cannot run PAIRING: no pairing window"), late.gateway)
        assertEquals(listOf(PairingWindow.State.OPEN, PairingWindow.State.EXPIRED), windowChanges, "expiry is reported when a PAIRING finds it")
    }

    @Test
    fun maxFailuresCloseTheWindowEvenForTheRightQr() {
        val b = gateway.openWindow()
        val rightText = b.encode() // the window erases its own payload object when it closes
        val wrongPsk = PairingBootstrap(b.attemptId, b.gatewayStaticPublic, b.psk.also { it[0] = (it[0].toInt() xor 1).toByte() })
        repeat(PairingConstants.MAX_FAILURES) {
            val x = run(companion(wrongPsk.encode()), gateway)
            assertTrue(x.gateway is HandshakeResult.Failure, "${x.gateway}")
        }
        assertEquals(PairingWindow.State.TOO_MANY_FAILURES, window.state)
        assertEquals(listOf(PairingWindow.State.OPEN, PairingWindow.State.TOO_MANY_FAILURES), windowChanges)
        assertTrue(PairingBootstrap.decode(b.encode()) is PairingDecodeResult.Rejected, "the window's payload object was erased")
        val right = run(companion(rightText), gateway)
        assertEquals(HandshakeResult.Failure("cannot run PAIRING: no pairing window"), right.gateway)
    }

    @Test
    fun aRefusedReconnectDoesNotCountAgainstTheWindow() {
        val text = gateway.openWindow().encode()
        val co = companion(text)
        runAndConfirm(co, gateway)
        val fresh = GatewayNoiseKeyring(key(gatewayKeys.privateKey), window) // a restarted gateway: no pin
        repeat(PairingConstants.MAX_FAILURES + 1) {
            assertEquals(HandshakeResult.Failure("cannot run RECONNECT"), run(co, fresh).gateway)
        }
        val second = gateway.openWindow()
        assertEquals(PairingWindow.State.OPEN, window.state)
        // While that window is open (the owner pairs again after the gateway lost its pin), the old iPhone's refused
        // RECONNECTs, to a gateway with no pin or with another pinned key, do not count either (LINK.md 5.2, refusals
        // before a session; ADR-0005 amendment 2026-12-06): the window stays open and still pairs.
        val otherPin = GatewayNoiseKeyring(key(gatewayKeys.privateKey), window, generateStaticKeypair().publicKey)
        repeat(PairingConstants.MAX_FAILURES + 1) {
            assertEquals(HandshakeResult.Failure("cannot run RECONNECT"), run(co, fresh).gateway)
            assertTrue(run(co, otherPin).gateway is HandshakeResult.Failure)
        }
        assertEquals(PairingWindow.State.OPEN, window.state)
        runAndConfirm(companion(second.encode()), gateway)
        assertEquals(PairingWindow.State.CONSUMED, window.state)
    }

    @Test
    fun theCompanionDoesNotRunAsResponderNorTheGatewayAsInitiator() {
        val co = companion(gateway.openWindow().encode())
        assertNull(co.newHandshake(NoiseMode.PAIRING, initiator = false, ByteArray(0)))
        assertNull(gateway.newHandshake(NoiseMode.PAIRING, initiator = true, ByteArray(0)))
    }

    @Test
    fun theConfirmationCodeIsEqualOnBothPhones() {
        val text = gateway.openWindow().encode()
        val x = runAndConfirm(companion(text), gateway)
        // Both sides derive it from their own handshake hash.
        val code = x.companion.session().confirmationCode
        assertNotNull(code)
        assertTrue(Regex("[0-9]{6}").matches(code!!), code)
        assertEquals(code, x.gateway.session().confirmationCode)
        assertArrayEquals(x.companion.session().sessionId, x.gateway.session().sessionId)
        val reconnect = run(x.let { companion(null) }, gateway) // no payload, no pin: nothing to run
        assertEquals(HandshakeResult.Failure("no pairing bootstrap for PAIRING"), reconnect.companion)
    }

    @Test
    fun keyringsRestartedFromStoredPinsReconnectWithoutAWindowAndRefuseOtherKeys() {
        val companionKeys = generateStaticKeypair()
        val co = CompanionNoiseKeyring(key(companionKeys.privateKey), PairingAttempt { now }.also { assertTrue(it.scan(gateway.openWindow().encode()) is PairingDecodeResult.Ok) })
        runAndConfirm(co, gateway)
        assertArrayEquals(companionKeys.publicKey, gateway.pinnedPeer)
        assertArrayEquals(gatewayKeys.publicKey, co.pinnedPeer)
        // Both apps restart from their stored trust records: keys and pins only, no window, no scanned QR.
        val gw2 = GatewayNoiseKeyring(key(gatewayKeys.privateKey), PairingWindow(gatewayKeys.publicKey, { now }, { n -> ByteArray(n).also(rng::nextBytes) }), gateway.pinnedPeer)
        val co2 = CompanionNoiseKeyring(key(companionKeys.privateKey), PairingAttempt { now }, co.pinnedPeer)
        assertEquals(NoiseMode.RECONNECT, co2.initiatorMode())
        val x = run(co2, gw2)
        assertTrue(x.companion is HandshakeResult.Success, "${x.companion}")
        assertTrue(x.gateway is HandshakeResult.Success, "${x.gateway}")
        assertNull(x.gateway.session().confirmationCode)
        // A companion with another key, even one that knows the gateway's public key, is refused.
        val stranger = CompanionNoiseKeyring(key(generateStaticKeypair().privateKey), PairingAttempt { now }, gatewayKeys.publicKey)
        assertTrue(run(stranger, gw2).gateway is HandshakeResult.Failure)
        // The gateway unpairs: the stored companion is refused from then on.
        gw2.unpair()
        assertEquals(HandshakeResult.Failure("cannot run RECONNECT"), run(co2, gw2).gateway)
    }

    @Test
    fun eachHandshakeReadsThePrivateKeyOnceAndTheKeyringZeroesThatCopy() {
        // DECISIONS D19 item 4: no keyring holds a static private key between handshakes. Every copy a key source hands
        // out is zeroed once the handshake object exists (the copies inside the binding and snow are RA-001's residual).
        val handedOut = mutableListOf<ByteArray>()
        fun counting(k: ByteArray): () -> ByteArray? = { k.copyOf().also { handedOut += it } }
        val companionKeys = generateStaticKeypair()
        val gw = GatewayNoiseKeyring(counting(gatewayKeys.privateKey), window)
        val co = CompanionNoiseKeyring(counting(companionKeys.privateKey), PairingAttempt { now }.also { assertTrue(it.scan(gw.openWindow().encode()) is PairingDecodeResult.Ok) })
        runAndConfirm(co, gw) // PAIRING
        val x = run(co, gw) // RECONNECT
        assertTrue(x.companion is HandshakeResult.Success && x.gateway is HandshakeResult.Success, "$x")
        assertEquals(4, handedOut.size, "one read per side and handshake")
        assertTrue(handedOut.all { k -> k.all { it.toInt() == 0 } }, "every copy was zeroed")
    }

    @Test
    fun aPrivateKeyThatCannotBeReadRefusesTheHandshake() {
        // The stored trust became unreadable while the app ran: fail closed, never fall back to a key kept in memory.
        val companionKeys = generateStaticKeypair()
        val co = CompanionNoiseKeyring(key(companionKeys.privateKey), PairingAttempt { now }.also { assertTrue(it.scan(gateway.openWindow().encode()) is PairingDecodeResult.Ok) })
        runAndConfirm(co, gateway)
        val unreadable = GatewayNoiseKeyring({ null }, PairingWindow(gatewayKeys.publicKey, { now }, { n -> ByteArray(n).also(rng::nextBytes) }), gateway.pinnedPeer)
        assertEquals(HandshakeResult.Failure("cannot run RECONNECT"), run(co, unreadable).gateway)
        val coUnreadable = CompanionNoiseKeyring({ null }, PairingAttempt { now }, co.pinnedPeer)
        assertEquals(HandshakeResult.Failure("no keys for RECONNECT"), run(coUnreadable, gateway).companion)
    }

    @Test
    fun aReconnectHasNoConfirmationCode() {
        val co = companion(gateway.openWindow().encode())
        runAndConfirm(co, gateway)
        val x = run(co, gateway)
        assertNull(x.companion.session().confirmationCode)
        assertNull(x.gateway.session().confirmationCode)
    }
}
