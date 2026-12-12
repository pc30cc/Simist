package com.example.simcompanion.selfadb

import com.example.simcompanion.selfadb.client.AdbMessage
import java.io.Closeable
import java.io.IOException
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.PublicKey
import java.security.cert.X509Certificate
import java.util.concurrent.CopyOnWriteArrayList
import javax.net.ssl.SSLSocket

/**
 * A test stand-in for adbd's Wireless-debugging connect port, shaped on AOSP adbd: answers CNXN with A_STLS, runs the
 * TLS 1.3 server side requiring a client certificate, closes the session when that certificate's key is not one of
 * [authorizedKeys], then sends its CNXN banner and serves `exec:` streams: `exec:echo <text>` writes "<text>\n" and
 * closes; `exec:cat` echoes what it receives until the client closes; anything else is refused with CLSE.
 * Its fidelity is checked against the real platform-tools adb in SelfAdbInteropTest.
 */
class FakeAdbd(
    private val identity: AdbIdentity,
    private val authorizedKeys: List<PublicKey>,
    private val answerWithAuth: Boolean = false,
    /** `exec:<command>` services run as a "process": stdin = the host's writes, stdout = data back; end = CLSE. */
    private val execHandlers: Map<String, (java.io.InputStream, java.io.OutputStream) -> Unit> = emptyMap(),
) : Closeable {
    private val outLock = Any()
    private fun send(out: java.io.OutputStream, m: AdbMessage) = synchronized(outLock) { AdbMessage.write(out, m) }
    private val server = ServerSocket(0, 4, InetAddress.getLoopbackAddress())
    val port: Int get() = server.localPort
    val events = CopyOnWriteArrayList<String>()
    private val thread = Thread(::acceptLoop, "fake-adbd").apply { isDaemon = true; start() }

    private fun acceptLoop() {
        while (!server.isClosed) {
            val s = try { server.accept() } catch (e: IOException) { return }
            Thread({ serve(s) }, "fake-adbd-conn").apply { isDaemon = true; start() }
        }
    }

    private fun serve(plain: Socket) {
        plain.use {
            try {
                val cnxn = AdbMessage.read(plain.inputStream, AdbMessage.MAX_PAYLOAD)
                events += "cnxn:" + String(cnxn.payload).substringBefore("::")
                if (cnxn.command != AdbMessage.A_CNXN) return
                if (answerWithAuth) {
                    AdbMessage.write(plain.outputStream, AdbMessage(AdbMessage.A_AUTH, 1, 0, ByteArray(20)))
                    return
                }
                AdbMessage.write(plain.outputStream, AdbMessage(AdbMessage.A_STLS, AdbMessage.A_STLS_VERSION, 0))
                val stls = AdbMessage.read(plain.inputStream, AdbMessage.MAX_PAYLOAD)
                if (stls.command != AdbMessage.A_STLS) return
                var clientCert: X509Certificate? = null
                val ctx = TestTls.serverContext(identity, null) { clientCert = it }
                val tls = ctx.socketFactory.createSocket(plain, null, plain.port, true) as SSLSocket
                tls.useClientMode = false
                tls.needClientAuth = true
                tls.enabledProtocols = arrayOf("TLSv1.3")
                tls.startHandshake()
                val key = clientCert?.publicKey
                if (key == null || authorizedKeys.none { it == key }) {
                    events += "unauthorized"
                    tls.close()
                    return
                }
                events += "authorized"
                serveStreams(tls)
            } catch (e: IOException) {
                // With the message: a CI run once ended here with an AdbProtocolException after CNXN, which only the
                // message can explain (bad magic, unknown command or payload size; TR #300).
                events += "closed:" + e.javaClass.simpleName + (e.message?.let { ":$it" } ?: "")
            }
        }
    }

    private fun serveStreams(tls: SSLSocket) {
        val out = tls.outputStream
        val input = tls.inputStream
        AdbMessage.write(
            out,
            AdbMessage(
                AdbMessage.A_CNXN, AdbMessage.A_VERSION, AdbMessage.MAX_PAYLOAD,
                "device::ro.product.name=sc_fake;ro.product.model=sc_fake;ro.product.device=sc_fake;features=cmd".toByteArray(),
            ),
        )
        var nextId = 100
        val closeAfterAck = HashSet<Int>()
        val catStreams = HashMap<Int, Int>() // our id -> host id
        val procStdin = HashMap<Int, java.io.PipedOutputStream>() // our id -> the process's stdin (write end)
        val procAcks = java.util.concurrent.ConcurrentHashMap<Int, java.util.concurrent.Semaphore>()
        while (true) {
            val m = AdbMessage.read(input, AdbMessage.MAX_PAYLOAD)
            when (m.command) {
                AdbMessage.A_OPEN -> {
                    val dest = String(m.payload).trimEnd('\u0000')
                    events += "open:$dest"
                    val hostId = m.arg0
                    val ourId = nextId++
                    when {
                        dest.startsWith("exec:echo ") || dest.startsWith("shell:echo ") -> {
                            send(out, AdbMessage(AdbMessage.A_OKAY, ourId, hostId))
                            // adb quotes each argument for the device shell ('word'); undo the simple form like sh would.
                            val text = dest.substringAfter("echo ").split(' ').joinToString(" ") { it.removeSurrounding("'") }
                            send(out, AdbMessage(AdbMessage.A_WRTE, ourId, hostId, (text + "\n").toByteArray()))
                            closeAfterAck += ourId
                        }
                        dest.startsWith("exec:") && execHandlers.containsKey(dest.removePrefix("exec:")) -> {
                            send(out, AdbMessage(AdbMessage.A_OKAY, ourId, hostId))
                            val stdin = java.io.PipedInputStream(1 shl 20)
                            procStdin[ourId] = java.io.PipedOutputStream(stdin)
                            val acks = java.util.concurrent.Semaphore(0).also { procAcks[ourId] = it }
                            val stdout = object : java.io.OutputStream() {
                                @Volatile var closed = false
                                override fun write(b: Int) = write(byteArrayOf(b.toByte()), 0, 1)
                                override fun write(b: ByteArray, off: Int, len: Int) {
                                    if (len == 0) return
                                    if (closed) throw IOException("stream closed")
                                    // adbd waits for the host's OKAY before the next WRTE (no delayed ack).
                                    send(out, AdbMessage(AdbMessage.A_WRTE, ourId, hostId, b.copyOfRange(off, off + len)))
                                    if (!acks.tryAcquire(10, java.util.concurrent.TimeUnit.SECONDS) || procAcks[ourId] == null) {
                                        closed = true
                                        throw IOException("host did not acknowledge")
                                    }
                                }
                            }
                            val handler = execHandlers.getValue(dest.removePrefix("exec:"))
                            Thread({
                                try {
                                    handler(stdin, stdout)
                                } catch (_: Exception) {
                                } finally {
                                    if (procAcks.remove(ourId) != null) runCatching { send(out, AdbMessage(AdbMessage.A_CLSE, ourId, hostId)) }
                                    events += "exit:$ourId"
                                }
                            }, "fake-proc").apply { isDaemon = true; start() }
                        }
                        dest == "exec:cat" -> {
                            send(out, AdbMessage(AdbMessage.A_OKAY, ourId, hostId))
                            catStreams[ourId] = hostId
                        }
                        else -> send(out, AdbMessage(AdbMessage.A_CLSE, 0, hostId))
                    }
                }
                AdbMessage.A_OKAY -> {
                    val ourId = m.arg1
                    procAcks[ourId]?.release()
                    if (closeAfterAck.remove(ourId)) send(out, AdbMessage(AdbMessage.A_CLSE, ourId, m.arg0))
                }
                AdbMessage.A_WRTE -> {
                    val ourId = m.arg1
                    send(out, AdbMessage(AdbMessage.A_OKAY, ourId, m.arg0))
                    procStdin[ourId]?.let { runCatching { it.write(m.payload); it.flush() } }
                    catStreams[ourId]?.let { hostId -> send(out, AdbMessage(AdbMessage.A_WRTE, ourId, hostId, m.payload)) }
                }
                AdbMessage.A_CLSE -> {
                    val ourId = m.arg1
                    events += "clse:$ourId"
                    // The host closed: the process's stdin ends (and its stdout is refused from now on).
                    procStdin.remove(ourId)?.let { runCatching { it.close() } }
                    procAcks.remove(ourId)?.release(Int.MAX_VALUE / 2)
                    catStreams.remove(ourId)?.let { hostId -> send(out, AdbMessage(AdbMessage.A_CLSE, ourId, hostId)) }
                }
                else -> events += "other:" + AdbMessage.commandName(m.command)
            }
        }
    }

    override fun close() {
        server.close()
    }
}
