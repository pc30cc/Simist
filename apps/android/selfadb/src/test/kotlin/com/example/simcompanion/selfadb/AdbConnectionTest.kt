package com.example.simcompanion.selfadb

import com.example.simcompanion.selfadb.client.AdbConnection
import com.example.simcompanion.selfadb.client.AdbMessage
import com.example.simcompanion.selfadb.client.AdbNotAuthorizedException
import com.example.simcompanion.selfadb.client.AdbProtocolException
import com.example.simcompanion.selfadb.client.AdbStream
import com.example.simcompanion.selfadb.client.TlsUpgrade
import com.example.simcompanion.selfadb.tls.AdbTls
import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.Timeout
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.InetAddress
import java.net.Socket
import javax.net.ssl.SSLException
import javax.net.ssl.SSLSocket

@Timeout(60)
class AdbConnectionTest {
    private val gateway = AdbIdentity.generate()
    private val adbdIdentity = AdbIdentity.generate()

    private fun tls(trust: AdbTls.ServerTrust = AdbTls.ServerTrust.Any) = TlsUpgrade { plain ->
        val s = (plain as SocketTransport)
        val raw = s.socket
        val ssl = AdbTls.clientContext(gateway.keyPair.private, gateway.certificate, trust).socketFactory
            .createSocket(raw, "127.0.0.1", raw.port, true) as SSLSocket
        ssl.enabledProtocols = arrayOf("TLSv1.3")
        ssl.startHandshake()
        SocketTransport(ssl)
    }

    private fun connect(adbd: FakeAdbd, trust: AdbTls.ServerTrust = AdbTls.ServerTrust.Any): AdbConnection =
        AdbConnection.connect(SocketTransport(Socket(InetAddress.getLoopbackAddress(), adbd.port)), tls(trust))

    @Test
    fun `message codec round-trips and rejects a bad magic, unknown command or oversize payload`() {
        val m = AdbMessage(AdbMessage.A_WRTE, 7, 9, "abc".toByteArray())
        val enc = m.encode()
        assertEquals(24 + 3, enc.size)
        assertEquals("57525445" + "07000000" + "09000000" + "03000000" + "26010000" + "a8adabba", enc.copyOfRange(0, 24).toHex())
        val back = AdbMessage.read(ByteArrayInputStream(enc), 1024)
        assertEquals(AdbMessage.A_WRTE, back.command); assertEquals(7, back.arg0); assertEquals(9, back.arg1)
        assertArrayEquals("abc".toByteArray(), back.payload)
        assertEquals(0x61 + 0x62 + 0x63, AdbMessage.checksum("abc".toByteArray()))
        val badMagic = enc.copyOf().also { it[20] = (it[20] + 1).toByte() }
        assertThrows(AdbProtocolException::class.java) { AdbMessage.read(ByteArrayInputStream(badMagic), 1024) }
        val unknown = AdbMessage(0x11223344, 0, 0).encode()
        assertThrows(AdbProtocolException::class.java) { AdbMessage.read(ByteArrayInputStream(unknown), 1024) }
        assertThrows(AdbProtocolException::class.java) { AdbMessage.read(ByteArrayInputStream(enc), 2) }
    }

    @Test
    fun `header layout is six little-endian words with magic = command xor ffffffff`() {
        val enc = AdbMessage(AdbMessage.A_CNXN, AdbMessage.A_VERSION, AdbMessage.MAX_PAYLOAD, "host::".toByteArray()).encode()
        assertEquals("434e584e" + "01000001" + "00001000" + "06000000", enc.copyOfRange(0, 16).toHex())
        assertEquals("bcb1a7b1", enc.copyOfRange(20, 24).toHex())
    }

    @Test
    fun `paired key connects over TLS, reads the banner and runs exec streams`() {
        FakeAdbd(adbdIdentity, listOf(gateway.keyPair.public)).use { adbd ->
            connect(adbd).use { c ->
                assertTrue(c.deviceBanner.startsWith("device::"), c.deviceBanner)
                assertEquals("hello from sc\n", String(c.exec("echo hello from sc").readAll(10_000)))
                // Several streams on one connection, and writes with flow control.
                val cat = c.exec("cat")
                val payload = ByteArray(300_000) { (it % 251).toByte() }
                val got = ByteArrayOutputStream()
                val reader = Thread { while (got.size() < payload.size) got.write(cat.read(10_000) ?: break) }.apply { start() }
                cat.write(payload)
                reader.join(20_000)
                assertArrayEquals(payload, got.toByteArray())
                cat.close()
                assertEquals("again\n", String(c.exec("echo again").readAll(10_000)))
                assertThrows(AdbProtocolException::class.java) { c.exec("unknown-service") }
                assertTrue(c.isAlive)
            }
            assertTrue(adbd.events.contains("authorized"))
        }
    }

    @Test
    fun `a stream that opened and ended before the opener looked still counts as opened, with its output`() {
        // The race CI hit (exec:echo: OKAY, WRTE and CLSE all read before open() woke up): decided by adbd's OKAY.
        FakeAdbd(adbdIdentity, listOf(gateway.keyPair.public)).use { adbd ->
            connect(adbd).use { c ->
                val quick = AdbStream(c, 9_001)
                quick.onOkay(77)
                quick.onData("done\n".toByteArray())
                quick.onClose()
                assertTrue(quick.awaitOpened(0))
                assertEquals("done\n", String(quick.readAll(1_000)))
                // A refusal is a CLSE without an OKAY.
                val refused = AdbStream(c, 9_002)
                refused.onClose()
                assertFalse(refused.awaitOpened(0))
            }
        }
    }

    @Test
    fun `a key adbd does not know is refused after TLS`() {
        FakeAdbd(adbdIdentity, listOf(AdbIdentity.generate().keyPair.public)).use { adbd ->
            assertThrows(IOException::class.java) { connect(adbd) }.also {
                assertTrue(it is AdbNotAuthorizedException || it is SSLException, it.toString())
            }
        }
    }

    @Test
    fun `legacy AUTH is refused, never answered`() {
        FakeAdbd(adbdIdentity, emptyList(), answerWithAuth = true).use { adbd ->
            assertThrows(AdbNotAuthorizedException::class.java) { connect(adbd) }
        }
    }

    @Test
    fun `pinned adbd certificate is accepted only when it matches`() {
        FakeAdbd(adbdIdentity, listOf(gateway.keyPair.public)).use { adbd ->
            connect(adbd, AdbTls.ServerTrust.Pinned(AdbTls.spkiSha256(adbdIdentity.certificate))).use {
                assertEquals("ok\n", String(it.exec("echo ok").readAll(10_000)))
            }
            val other = AdbTls.ServerTrust.Pinned(AdbTls.spkiSha256(AdbIdentity.generate().certificate))
            assertThrows(SSLException::class.java) { connect(adbd, other) }
        }
    }
}
