package com.example.simcompanion.selfadb

import com.example.simcompanion.selfadb.client.AdbConnection
import com.example.simcompanion.selfadb.client.AdbConnectProof
import com.example.simcompanion.selfadb.client.TlsUpgrade
import com.example.simcompanion.selfadb.tls.AdbTls
import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.Timeout
import java.net.InetAddress
import java.net.Socket
import java.security.cert.X509Certificate
import java.util.concurrent.atomic.AtomicReference
import javax.net.ssl.SSLException
import javax.net.ssl.SSLSocket

/**
 * The "adb proof" policy (AdbConnectProof): trust-on-first-use for the connect-port certificate, then pin it. Mirrors
 * the S7 device finding (EV-SELFADB-PROBE-1) that adbd presents a different certificate on the connect port than on
 * the pairing port, so the proof must pin the connect-port cert recorded on the first connect — never the pairing one.
 */
@Timeout(60)
class AdbConnectProofTest {
    private val gateway = AdbIdentity.generate()
    private val adbdConnect = AdbIdentity.generate() // what adbd shows on the CONNECT port
    private val adbdPairing = AdbIdentity.generate() // a DIFFERENT cert, as adbd showed on the pairing port on-device

    /** A TlsUpgrade that records the connect-port leaf certificate it actually saw, like the app's real adapter. */
    private fun tls(trust: AdbTls.ServerTrust, seen: AtomicReference<X509Certificate>? = null) = TlsUpgrade { plain ->
        val raw = (plain as SocketTransport).socket
        val ssl = AdbTls.clientContext(gateway.keyPair.private, gateway.certificate, trust).socketFactory
            .createSocket(raw, "127.0.0.1", raw.port, true) as SSLSocket
        ssl.enabledProtocols = arrayOf("TLSv1.3")
        ssl.startHandshake()
        seen?.set(ssl.session.peerCertificates.first() as X509Certificate)
        SocketTransport(ssl)
    }

    private fun connect(adbd: FakeAdbd, trust: AdbTls.ServerTrust, seen: AtomicReference<X509Certificate>? = null) =
        AdbConnection.connect(SocketTransport(Socket(InetAddress.getLoopbackAddress(), adbd.port)), tls(trust, seen))

    @Test
    fun `first connect accepts any and records the pin, later connects pin it`() {
        val proof = AdbConnectProof(AdbConnectProof.MemoryStore())
        assertFalse(proof.hasPin())
        assertTrue(proof.trust() is AdbTls.ServerTrust.Any, "first connect must accept any")

        FakeAdbd(adbdConnect, listOf(gateway.keyPair.public)).use { adbd ->
            // First connect: accept-any, then record what we actually saw on the socket.
            val seen = AtomicReference<X509Certificate>()
            connect(adbd, proof.trust(), seen).use {
                assertEquals("ok\n", String(it.exec("echo ok").readAll(10_000)))
            }
            assertEquals(AdbConnectProof.Outcome.RECORDED, proof.recordOrConfirm(seen.get()))
            assertTrue(proof.hasPin())
            // The pin is the connect-port cert, not some pairing cert.
            assertArrayEquals(AdbTls.spkiSha256(adbdConnect.certificate), (proof.trust() as AdbTls.ServerTrust.Pinned).spkiSha256)

            // Second connect: now pinned; the same adbd cert handshakes and confirms.
            val seen2 = AtomicReference<X509Certificate>()
            connect(adbd, proof.trust(), seen2).use {
                assertEquals("ok\n", String(it.exec("echo ok").readAll(10_000)))
            }
            assertEquals(AdbConnectProof.Outcome.CONFIRMED, proof.recordOrConfirm(seen2.get()))
        }
    }

    @Test
    fun `a connect port that changes its certificate is refused once pinned`() {
        // Pin the first adbd's connect cert.
        val proof = AdbConnectProof(AdbConnectProof.MemoryStore())
        FakeAdbd(adbdConnect, listOf(gateway.keyPair.public)).use { adbd ->
            val seen = AtomicReference<X509Certificate>()
            connect(adbd, proof.trust(), seen).use { it.exec("echo ok").readAll(10_000) }
            proof.recordOrConfirm(seen.get())
        }
        // A different adbd identity on the connect port (e.g. a re-pair or something else taking the port): the TLS
        // handshake itself rejects it, because proof.trust() is now Pinned to the first cert.
        FakeAdbd(adbdPairing, listOf(gateway.keyPair.public)).use { adbd ->
            assertTrue(proof.trust() is AdbTls.ServerTrust.Pinned)
            assertThrows(SSLException::class.java) { connect(adbd, proof.trust()) }
        }
    }

    @Test
    fun `pinning the pairing-port certificate would have been wrong`() {
        // The device showed adbd's pairing cert != connect cert. If we had (wrongly) pinned the pairing cert, the real
        // connect port would be refused. This asserts that mistake would fail, which is why the proof pins the connect cert.
        val wrongPin = AdbTls.ServerTrust.Pinned(AdbTls.spkiSha256(adbdPairing.certificate))
        FakeAdbd(adbdConnect, listOf(gateway.keyPair.public)).use { adbd ->
            assertThrows(SSLException::class.java) { connect(adbd, wrongPin) }
        }
    }

    @Test
    fun `mismatch is reported without changing the pin, and forget clears it`() {
        val proof = AdbConnectProof(AdbConnectProof.MemoryStore())
        proof.recordOrConfirm(adbdConnect.certificate) // RECORDED
        val pinBefore = (proof.trust() as AdbTls.ServerTrust.Pinned).spkiSha256

        // Defence in depth: if a caller somehow observed a different cert while pinned, it is MISMATCH and the stored
        // pin is left untouched (the caller must drop the connection and re-pair).
        assertEquals(AdbConnectProof.Outcome.MISMATCH, proof.recordOrConfirm(adbdPairing.certificate))
        assertArrayEquals(pinBefore, (proof.trust() as AdbTls.ServerTrust.Pinned).spkiSha256)

        proof.forget()
        assertFalse(proof.hasPin())
        assertTrue(proof.trust() is AdbTls.ServerTrust.Any)
    }

    @Test
    fun `MemoryStore copies in and out so callers cannot mutate the stored pin`() {
        val initial = ByteArray(32) { 1 }
        val store = AdbConnectProof.MemoryStore(initial)
        initial[0] = 9 // must not affect the stored copy
        val loaded = store.loadConnectPin()!!
        assertEquals(1.toByte(), loaded[0])
        loaded[0] = 9 // must not affect the stored copy
        assertEquals(1.toByte(), store.loadConnectPin()!![0])
    }
}
