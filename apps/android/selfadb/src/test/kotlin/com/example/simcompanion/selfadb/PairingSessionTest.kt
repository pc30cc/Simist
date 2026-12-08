package com.example.simcompanion.selfadb

import com.example.simcompanion.selfadb.key.AdbPublicKey
import com.example.simcompanion.selfadb.pair.PairingException
import com.example.simcompanion.selfadb.pair.PairingFailure
import com.example.simcompanion.selfadb.pair.PairingSession
import com.example.simcompanion.selfadb.pair.PeerInfo
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.Timeout
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.interfaces.RSAPublicKey
import java.util.concurrent.Callable
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/** Our pairing client against our pairing server over real TLS 1.3 (Bouncy Castle, with exporters) on loopback. */
@Timeout(60)
class PairingSessionTest {
    private val clientId = AdbIdentity.generate()
    private val serverId = AdbIdentity.generate()
    private val clientLine = AdbPublicKey.line(clientId.keyPair.public as RSAPublicKey, "gateway@sc")
    private val guid = PeerInfo(PeerInfo.TYPE_DEVICE_GUID, "adb-SCTEST01-a1b2c3".toByteArray())

    private data class Outcome(val result: PeerInfo?, val error: PairingException?)

    private fun run(serverCode: String, clientCode: String): Pair<Outcome, Outcome> {
        val pool = Executors.newFixedThreadPool(2)
        val ss = ServerSocket(0, 1, InetAddress.getLoopbackAddress())
        try {
            val server = pool.submit(Callable {
                ss.accept().use { s ->
                    val ch = BcTls.accept(s, serverId)
                    outcome { PairingSession(PairingSession.Role.SERVER, ch).pair(serverCode.toByteArray(), guid) }
                }
            })
            val client = try {
                Socket(InetAddress.getLoopbackAddress(), ss.localPort).use { s ->
                    val ch = BcTls.connect(s, clientId)
                    outcome { PairingSession(PairingSession.Role.CLIENT, ch).pair(clientCode.toByteArray(), PeerInfo.rsaPublicKey(clientLine)) }
                }
            } catch (e: Exception) {
                runCatching { server.get(5, TimeUnit.SECONDS) }.exceptionOrNull()?.let { e.addSuppressed(it) }
                throw e
            }
            return client to server.get(30, TimeUnit.SECONDS)
        } finally {
            ss.close()
            pool.shutdownNow()
        }
    }

    private fun outcome(block: () -> PeerInfo): Outcome = try {
        Outcome(block(), null)
    } catch (e: PairingException) {
        Outcome(null, e)
    }

    @Test
    fun `right code pairs and each side gets the other's peer info`() {
        val (client, server) = run("482913", "482913")
        assertEquals(guid, client.result, "client error: ${client.error}")
        assertNotNull(server.result, "server error: ${server.error}")
        val got = server.result!!
        assertEquals(PeerInfo.TYPE_RSA_PUB_KEY, got.type)
        assertEquals(clientLine, got.text)
        assertEquals(clientId.keyPair.public, AdbPublicKey.parseLine(got.text))
    }

    @Test
    fun `wrong code fails on both sides as DECRYPT`() {
        val (client, server) = run("482913", "482914")
        assertEquals(PairingFailure.DECRYPT, client.error?.failure, "client: $client")
        assertTrue(server.error?.failure == PairingFailure.DECRYPT || server.error?.failure == PairingFailure.TRANSPORT, "server: $server")
    }
}

/**
 * The gateway's own path: AdbTls.clientContext over a JSSE SSLSocket + SslSocketPairingChannel. The JDK has no
 * exporter, so the server here is Bouncy Castle and the client's exporter is taken from the server's value — this
 * checks the JSSE client wiring (TLS 1.3, our certificate presented, the label handed over as ISO-8859-1), not the
 * exporter itself (that is checked against the real adb in SelfAdbInteropTest and on the device in S7).
 */
@Timeout(60)
class JssePairingClientTest {
    @Test
    fun `jsse client with AdbTls context pairs with the BC server`() {
        val clientId = AdbIdentity.generate()
        val serverId = AdbIdentity.generate()
        val pool = Executors.newFixedThreadPool(1)
        val ss = ServerSocket(0, 1, InetAddress.getLoopbackAddress())
        try {
            var serverExporter: ByteArray? = null
            val labels = java.util.concurrent.CopyOnWriteArrayList<String>()
            val ready = java.util.concurrent.CountDownLatch(1)
            var seenClientCert: java.security.cert.X509Certificate? = null
            val server = pool.submit(Callable {
                ss.accept().use { s ->
                    val ch = BcTls.accept(s, serverId) { seenClientCert = it }
                    serverExporter = ch.exportKeyingMaterial(PairingSession.EXPORTED_KEY_LABEL, 64)
                    ready.countDown()
                    PairingSession(PairingSession.Role.SERVER, ch).pair("777777".toByteArray(), PeerInfo(PeerInfo.TYPE_DEVICE_GUID, "adb-J".toByteArray()))
                }
            })
            val ctx = com.example.simcompanion.selfadb.tls.AdbTls.clientContext(
                clientId.keyPair.private, clientId.certificate, com.example.simcompanion.selfadb.tls.AdbTls.ServerTrust.Any,
                org.bouncycastle.jsse.provider.BouncyCastleJsseProvider(org.bouncycastle.jce.provider.BouncyCastleProvider()),
            )
            (ctx.socketFactory.createSocket(InetAddress.getLoopbackAddress(), ss.localPort) as javax.net.ssl.SSLSocket).use { s ->
                s.enabledProtocols = arrayOf("TLSv1.3")
                s.startHandshake()
                val ch = com.example.simcompanion.selfadb.tls.SslSocketPairingChannel(s) { _, label, len ->
                    labels += label
                    ready.await(10, TimeUnit.SECONDS)
                    serverExporter!!.copyOf(len)
                }
                val got = PairingSession(PairingSession.Role.CLIENT, ch).pair("777777".toByteArray(), PeerInfo.rsaPublicKey("QUJD x@y"))
                assertEquals("adb-J", got.text)
            }
            assertEquals("QUJD x@y", server.get(30, TimeUnit.SECONDS).text)
            assertEquals(listOf("adb-label\u0000"), labels.toList())
            assertEquals(clientId.keyPair.public, seenClientCert!!.publicKey)
        } finally {
            ss.close()
            pool.shutdownNow()
        }
    }
}
