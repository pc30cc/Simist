package com.example.simcompanion.selfadb

import com.example.simcompanion.selfadb.key.AdbPublicKey
import com.example.simcompanion.selfadb.pair.PairingException
import com.example.simcompanion.selfadb.pair.PairingFailure
import com.example.simcompanion.selfadb.pair.PairingSession
import com.example.simcompanion.selfadb.pair.PeerInfo
import org.junit.jupiter.api.AfterAll
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.BeforeAll
import org.junit.jupiter.api.MethodOrderer
import org.junit.jupiter.api.Order
import org.junit.jupiter.api.Tag
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.TestInstance
import org.junit.jupiter.api.TestMethodOrder
import org.junit.jupiter.api.Timeout
import java.io.File
import java.net.InetAddress
import java.net.ServerSocket
import java.nio.file.Files
import java.security.KeyFactory
import java.security.PublicKey
import java.security.cert.X509Certificate
import java.security.interfaces.RSAPrivateCrtKey
import java.security.interfaces.RSAPublicKey
import java.security.spec.PKCS8EncodedKeySpec
import java.security.spec.RSAPublicKeySpec
import java.util.Base64
import java.util.concurrent.Callable
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * Interop with the real Android platform-tools `adb` (the host side of the same protocol adbd speaks):
 *  - `adb pair` (BoringSSL SPAKE2 client, Alice) against our pairing session in the server role (Bob): proves our SPAKE2
 *    port, exporter label, packet framing, cipher and PeerInfo layout byte-exact, both roles (our client is the mirror);
 *  - adb's own key files against our public-key encoder (known answer);
 *  - `adb connect` + `adb exec-out`/`shell` against FakeAdbd: proves the fake's CNXN/STLS/TLS/OPEN/WRTE/CLSE behaviour
 *    is what a real adb peer expects, so AdbConnectionTest (our client against the fake) means something.
 * Not a device test: adbd itself is only reached in the S7 device run. Run with `./gradlew :selfadb:interopTest`.
 */
@Tag("interop")
@Timeout(120)
@TestInstance(TestInstance.Lifecycle.PER_CLASS)
@TestMethodOrder(MethodOrderer.OrderAnnotation::class)
class SelfAdbInteropTest {
    private lateinit var adb: File
    private lateinit var home: File
    private var serverPort = 0
    private val pool = Executors.newCachedThreadPool()

    @BeforeAll
    fun setUp() {
        val path = System.getProperty("sc.adb")
            ?: error("No adb: set ANDROID_HOME (platform-tools/adb) or SC_ADB. This test never skips.")
        adb = File(path)
        check(adb.canExecute()) { "adb not executable at $path" }
        home = Files.createTempDirectory("sc-adb-home").toFile()
        serverPort = freePort()
        println("adb: " + run("version").second.lineSequence().take(2).joinToString(" | "))
    }

    @AfterAll
    fun tearDown() {
        runCatching { run("kill-server") }
        pool.shutdownNow()
        home.deleteRecursively()
    }

    /** Runs `adb -P <isolated server port> args`, with HOME = a fresh directory (adb keeps its key in HOME/.android). */
    private fun run(vararg args: String, timeoutSeconds: Long = 60): Pair<Int, String> {
        val pb = ProcessBuilder(listOf(adb.path, "-P", serverPort.toString()) + args).redirectErrorStream(true)
        val env = pb.environment()
        env.keys.filter { it.startsWith("ANDROID_") || it.startsWith("ADB_") }.forEach { env.remove(it) }
        env["HOME"] = home.path
        val p = pb.start()
        val out = pool.submit(Callable { p.inputStream.bufferedReader().readText() })
        if (!p.waitFor(timeoutSeconds, TimeUnit.SECONDS)) {
            p.destroyForcibly()
            error("adb ${args.joinToString(" ")} timed out; output so far: ${runCatching { out.get(1, TimeUnit.SECONDS) }.getOrNull()}")
        }
        val text = out.get(5, TimeUnit.SECONDS)
        println("$ adb ${args.joinToString(" ")}\n${text.trimEnd()}\n(exit ${p.exitValue()})")
        return p.exitValue() to text
    }

    private fun freePort() = ServerSocket(0, 1, InetAddress.getLoopbackAddress()).use { it.localPort }

    private data class ServerResult(val peer: PeerInfo?, val error: PairingException?, val clientCert: X509Certificate?)

    /** Our pairing session as the server (adbd's role) for one connection. */
    private fun pairingServer(code: String, guid: String): Pair<Int, java.util.concurrent.Future<ServerResult>> {
        val ss = ServerSocket(0, 1, InetAddress.getLoopbackAddress())
        val identity = AdbIdentity.generate()
        val f = pool.submit(Callable {
            ss.use {
                ss.accept().use { s ->
                    var clientCert: X509Certificate? = null
                    val ch = BcTls.accept(s, identity) { clientCert = it }
                    try {
                        val peer = PairingSession(PairingSession.Role.SERVER, ch)
                            .pair(code.toByteArray(), PeerInfo(PeerInfo.TYPE_DEVICE_GUID, guid.toByteArray()))
                        ServerResult(peer, null, clientCert)
                    } catch (e: PairingException) {
                        ServerResult(null, e, clientCert)
                    }
                }
            }
        })
        return ss.localPort to f
    }

    private fun adbPublicKeyFromFiles(): Pair<PublicKey, String> {
        val dir = File(home, ".android")
        val pem = File(dir, "adbkey").readText()
        val der = Base64.getMimeDecoder().decode(pem.substringAfter("-----BEGIN PRIVATE KEY-----").substringBefore("-----END PRIVATE KEY-----"))
        val priv = KeyFactory.getInstance("RSA").generatePrivate(PKCS8EncodedKeySpec(der)) as RSAPrivateCrtKey
        val pub = KeyFactory.getInstance("RSA").generatePublic(RSAPublicKeySpec(priv.modulus, priv.publicExponent))
        return pub to File(dir, "adbkey.pub").readText()
    }

    @Test
    @Order(1)
    fun `real adb pair succeeds against our pairing protocol and sends its key`() {
        val (port, result) = pairingServer("482913", "adb-SCINTEROP-gw01")
        val (exit, out) = run("pair", "127.0.0.1:$port", "482913")
        val r = result.get(60, TimeUnit.SECONDS)
        assertEquals(null, r.error, "our server: ${r.error}")
        assertEquals(0, exit, out)
        assertTrue(out.contains("Successfully paired to 127.0.0.1:$port [guid=adb-SCINTEROP-gw01]"), out)

        // What adb sent is its adbkey.pub line, and our encoder reproduces it from adb's private key file (known answer).
        val (pub, pubFile) = adbPublicKeyFromFiles()
        val peer = r.peer!!
        assertEquals(PeerInfo.TYPE_RSA_PUB_KEY, peer.type)
        assertEquals(pubFile.trim(), peer.text.trim())
        val label = pubFile.trim().substringAfter(' ')
        assertEquals(pubFile.trim(), AdbPublicKey.line(pub as RSAPublicKey, label))
        assertEquals(pub, AdbPublicKey.parseLine(peer.text))
        // adb presented that same key as its TLS client certificate.
        assertEquals(pub, r.clientCert!!.publicKey)
        println("PAIR-OK guid echoed, adbkey.pub matched (${peer.text.length} chars), client cert key matched")
    }

    @Test
    @Order(2)
    fun `wrong pairing code fails on both sides`() {
        val (port, result) = pairingServer("482913", "adb-SCINTEROP-gw01")
        val (_, out) = run("pair", "127.0.0.1:$port", "111111")
        val r = result.get(60, TimeUnit.SECONDS)
        assertFalse(out.contains("Successfully paired"), out)
        assertTrue(r.error != null, "our server accepted a wrong code")
        assertTrue(r.error!!.failure == PairingFailure.DECRYPT || r.error!!.failure == PairingFailure.TRANSPORT, "${r.error}")
        println("PAIR-WRONG-CODE adb: ${out.trim()} | ours: ${r.error!!.failure}")
    }

    @Test
    @Order(3)
    fun `real adb connects to the fake adbd over STLS and runs exec and shell`() {
        val (pub, _) = adbPublicKeyFromFiles()
        FakeAdbd(AdbIdentity.generate(), listOf(pub)).use { fake ->
            val target = "127.0.0.1:${fake.port}"
            val (_, out) = run("connect", target)
            assertTrue(out.contains("connected to $target"), "$out\nfake adbd events: ${fake.events}")
            val (e1, o1) = run("-s", target, "exec-out", "echo", "sc-interop-ok")
            assertEquals(0, e1, o1)
            assertEquals("sc-interop-ok\n", o1)
            val (e2, o2) = run("-s", target, "shell", "echo", "sc-shell-ok")
            assertEquals(0, e2, o2)
            assertEquals("sc-shell-ok", o2.trim())
            run("disconnect", target)
            println("CONNECT-OK fake adbd events: ${fake.events}")
            assertTrue(fake.events.contains("authorized"), fake.events.toString())
            assertTrue(fake.events.any { it.startsWith("open:exec:echo") }, fake.events.toString())
        }
    }

    @Test
    @Order(4)
    fun `real adb with a key the fake adbd does not know gets no device`() {
        FakeAdbd(AdbIdentity.generate(), listOf(AdbIdentity.generate().keyPair.public)).use { fake ->
            val target = "127.0.0.1:${fake.port}"
            run("connect", target)
            val (e, o) = run("-s", target, "exec-out", "echo", "must-not-run", timeoutSeconds = 30)
            assertFalse(o.contains("must-not-run"), o)
            assertTrue(e != 0, o)
            run("disconnect", target)
            println("CONNECT-REFUSED fake adbd events: ${fake.events}")
            assertTrue(fake.events.contains("unauthorized"), fake.events.toString())
        }
    }
}
