package com.example.simcompanion.selfadb

import com.example.simcompanion.selfadb.client.AdbConnection
import com.example.simcompanion.selfadb.client.TlsUpgrade
import com.example.simcompanion.selfadb.helper.AdbStreamChannel
import com.example.simcompanion.selfadb.helper.CaptureMethod
import com.example.simcompanion.selfadb.helper.ErrorKind
import com.example.simcompanion.selfadb.helper.FaultCode
import com.example.simcompanion.selfadb.helper.HelperAudio
import com.example.simcompanion.selfadb.helper.HelperLaunch
import com.example.simcompanion.selfadb.helper.HelperLink
import com.example.simcompanion.selfadb.helper.HelperMessage
import com.example.simcompanion.selfadb.helper.HelperProtocolException
import com.example.simcompanion.selfadb.helper.HelperRefusedException
import com.example.simcompanion.selfadb.helper.HelperSession
import com.example.simcompanion.selfadb.helper.HelperWire
import com.example.simcompanion.selfadb.helper.InjectMethod
import com.example.simcompanion.selfadb.helper.Opened
import com.example.simcompanion.selfadb.helper.StopReason
import com.example.simcompanion.selfadb.tls.AdbTls
import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.Timeout
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.io.PipedInputStream
import java.io.PipedOutputStream
import java.net.InetAddress
import java.net.Socket
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import javax.net.ssl.SSLSocket

/**
 * A synthetic call-audio engine: capture yields a counting ramp (sample k of the stream = k mod 30000) for
 * [captureFrames] frames, then blocks until stopped; injection records what it receives. No real audio anywhere.
 */
class SyntheticAudio(
    override val sdk: Int = 34,
    private val captureFrames: Int = 10,
    private val failCapture: Throwable? = null,
    private val failInject: Throwable? = null,
    private val captureFailing: Set<CaptureMethod> = emptySet(),
    private val injectFailing: Set<InjectMethod> = emptySet(),
) : HelperAudio {
    override val captureMethods = setOf(CaptureMethod.INTERCEPT, CaptureMethod.VOICE_DOWNLINK)
    override val injectMethods = setOf(InjectMethod.INTERCEPT, InjectMethod.TELEPHONY_TX)
    val injected = LinkedBlockingQueue<ShortArray>()
    val opened = CopyOnWriteArrayList<String>()
    val stopped = CopyOnWriteArrayList<String>()
    val liveCaptures = AtomicInteger()
    val liveInjects = AtomicInteger()

    override fun openCapture(method: CaptureMethod, rate: Int): HelperAudio.Capture {
        failCapture?.let { throw it }
        if (method in captureFailing) throw java.lang.reflect.InvocationTargetException(SecurityException("synthetic refusal"))
        opened += "capture:$method:$rate"
        liveCaptures.incrementAndGet()
        return object : HelperAudio.Capture {
            var k = 0
            var frames = 0
            val done = CountDownLatch(1)
            override fun read(buf: ShortArray): Int {
                if (frames >= captureFrames) {
                    done.await(30, TimeUnit.SECONDS)
                    return -1
                }
                if (done.count == 0L) return -1
                for (i in buf.indices) buf[i] = ((k++) % 30000).toShort()
                frames++
                return buf.size
            }
            override fun stop() {
                if (done.count > 0) {
                    stopped += "capture"
                    liveCaptures.decrementAndGet()
                }
                done.countDown()
            }
        }
    }

    override fun openInject(method: InjectMethod, rate: Int): HelperAudio.Inject {
        failInject?.let { throw it }
        if (method in injectFailing) throw IllegalStateException("synthetic refusal")
        opened += "inject:$method:$rate"
        liveInjects.incrementAndGet()
        return object : HelperAudio.Inject {
            var live = true
            override fun write(buf: ShortArray, n: Int) { injected.put(buf.copyOf(n)) }
            override fun routedToCall(): Boolean = true
            override fun stop() {
                if (live) {
                    live = false
                    stopped += "inject"
                    liveInjects.decrementAndGet()
                }
            }
        }
    }
}

@Timeout(60)
class HelperLinkTest {
    private val gateway = AdbIdentity.generate()
    private val adbdIdentity = AdbIdentity.generate()
    private val apk = "/data/app/~~abc==/com.example.simcompanion-xyz==/base.apk"
    private val command = HelperLaunch.command(apk)

    private fun tls() = TlsUpgrade { plain ->
        val raw = (plain as SocketTransport).socket
        val ssl = AdbTls.clientContext(gateway.keyPair.private, gateway.certificate, AdbTls.ServerTrust.Any).socketFactory
            .createSocket(raw, "127.0.0.1", raw.port, true) as SSLSocket
        ssl.enabledProtocols = arrayOf("TLSv1.3")
        ssl.startHandshake()
        SocketTransport(ssl)
    }

    /** A fake adbd whose `exec:<launch command>` runs a real [HelperSession] over the stream (as adbd would run the helper). */
    private fun adbdWithHelper(audio: HelperAudio, uid: Int = 2000, exitCodes: MutableList<Int> = CopyOnWriteArrayList()): FakeAdbd =
        FakeAdbd(
            adbdIdentity, listOf(gateway.keyPair.public),
            execHandlers = mapOf(command to { stdin: InputStream, stdout: OutputStream -> exitCodes += HelperSession(stdin, stdout, audio, uid, 4321).run() }),
        )

    private fun connect(adbd: FakeAdbd): AdbConnection =
        AdbConnection.connect(SocketTransport(Socket(InetAddress.getLoopbackAddress(), adbd.port)), tls())

    private class Collector : HelperLink.Listener {
        val started = LinkedBlockingQueue<HelperMessage.Started>()
        val down = LinkedBlockingQueue<ShortArray>()
        val stoppedMsgs = LinkedBlockingQueue<HelperMessage.Stopped>()
        val pongs = LinkedBlockingQueue<Int>()
        val closed = CountDownLatch(1)
        @Volatile var fault: FaultCode? = null
        @Volatile var error: IOException? = null
        override fun onStarted(started: HelperMessage.Started) { this.started.put(started) }
        override fun onDownlink(pcm: ShortArray) { down.put(pcm) }
        override fun onStopped(stopped: HelperMessage.Stopped) { stoppedMsgs.put(stopped) }
        override fun onPong(nonce: Int) { pongs.put(nonce) }
        override fun onClosed(fault: FaultCode?, error: IOException?) { this.fault = fault; this.error = error; closed.countDown() }
    }

    @Test
    fun `app starts the helper over its own adb connection, gets honest START answers, audio both ways, and the helper exits with the stream`() {
        val audio = SyntheticAudio(captureFrames = 25)
        val exits = CopyOnWriteArrayList<Int>()
        adbdWithHelper(audio, exitCodes = exits).use { adbd ->
            connect(adbd).use { conn ->
                val link = HelperLink.open(AdbStreamChannel(conn.exec(command)))
                assertEquals(HelperWire.PROTOCOL_VERSION, link.hello.version)
                assertEquals(2000, link.hello.uid)
                assertEquals(setOf(CaptureMethod.INTERCEPT, CaptureMethod.VOICE_DOWNLINK), link.hello.captureMethods)
                val c = Collector()
                link.listen(c)

                link.start(HelperMessage.Start(16000, CaptureMethod.INTERCEPT, InjectMethod.INTERCEPT))
                val started = c.started.poll(10, TimeUnit.SECONDS)!!
                assertEquals(Opened.OPEN, started.capture)
                assertEquals(Opened.OPEN, started.inject)
                assertEquals(true, started.routedToCall)
                assertTrue(started.audioFlows)
                // 25 frames of 20 ms at 16 kHz, in order, nothing lost or reordered on the way.
                var k = 0
                repeat(25) {
                    val f = c.down.poll(10, TimeUnit.SECONDS)!!
                    assertEquals(320, f.size)
                    for (s in f) assertEquals((k++ % 30000).toShort(), s)
                }
                // Uplink frames reach the injection track as sent.
                val up = ShortArray(320) { (it * 3 - 400).toShort() }
                repeat(5) { link.sendUplink(up) }
                repeat(5) { assertArrayEquals(up, audio.injected.poll(10, TimeUnit.SECONDS)) }
                link.ping(99)
                assertEquals(99, c.pongs.poll(10, TimeUnit.SECONDS))
                link.stop()
                assertEquals(HelperMessage.Stopped(started.seq, StopReason.REQUESTED), c.stoppedMsgs.poll(10, TimeUnit.SECONDS))
                assertEquals(0, audio.liveCaptures.get())
                assertEquals(0, audio.liveInjects.get())

                // A second START, then the app closes the link with audio running: the helper ends and releases it.
                link.start(HelperMessage.Start(8000, CaptureMethod.VOICE_DOWNLINK, null))
                val second = c.started.poll(10, TimeUnit.SECONDS)!!
                assertEquals(started.seq + 1, second.seq)
                assertEquals(Opened.NOT_REQUESTED, second.inject)
                assertEquals(160, c.down.poll(10, TimeUnit.SECONDS)!!.size)
                link.close()
                assertTrue(c.closed.await(10, TimeUnit.SECONDS))
                assertNull(c.fault)
                waitUntil { exits.isNotEmpty() }
                assertEquals(listOf(HelperSession.EXIT_OK), exits)
                assertEquals(0, audio.liveCaptures.get())
            }
        }
    }

    @Test
    fun `a failed capture is reported as such with its kind, and no audio flows`() {
        val audio = SyntheticAudio(failCapture = java.lang.reflect.InvocationTargetException(SecurityException("denied")))
        adbdWithHelper(audio).use { adbd ->
            connect(adbd).use { conn ->
                val link = HelperLink.open(AdbStreamChannel(conn.exec(command)))
                val c = Collector()
                link.listen(c)
                link.start(HelperMessage.Start(16000, CaptureMethod.INTERCEPT, InjectMethod.TELEPHONY_TX))
                val s = c.started.poll(10, TimeUnit.SECONDS)!!
                assertEquals(Opened.FAILED, s.capture)
                assertEquals(ErrorKind.SECURITY, s.captureError)
                assertEquals(Opened.OPEN, s.inject)
                assertFalse(s.audioFlows)
                assertNull(c.down.poll(300, TimeUnit.MILLISECONDS))
                link.close()
            }
        }
    }

    @Test
    fun `the app refuses anything that is not our helper as shell, and reports an unsupported phone`() {
        // Not shell uid.
        adbdWithHelper(SyntheticAudio(), uid = 10123).use { adbd ->
            connect(adbd).use { conn ->
                assertThrows(HelperProtocolException::class.java) { HelperLink.open(AdbStreamChannel(conn.exec(command))) }
            }
        }
        // Below Android 11 the helper says so and exits; the app gets a clear "unsupported".
        val exits = CopyOnWriteArrayList<Int>()
        adbdWithHelper(SyntheticAudio(sdk = 29), exitCodes = exits).use { adbd ->
            connect(adbd).use { conn ->
                val e = assertThrows(HelperRefusedException::class.java) { HelperLink.open(AdbStreamChannel(conn.exec(command))) }
                assertEquals(FaultCode.UNSUPPORTED_SDK, e.code)
                waitUntil { exits.isNotEmpty() }
                assertEquals(listOf(HelperSession.EXIT_UNSUPPORTED), exits)
            }
        }
        // Something else answering on the stream (e.g. a shell printing text) is not a helper.
        FakeAdbd(adbdIdentity, listOf(gateway.keyPair.public)).use { adbd ->
            connect(adbd).use { conn ->
                assertThrows(HelperProtocolException::class.java) { HelperLink.open(AdbStreamChannel(conn.exec("echo SCAH-but-not-a-frame-stream"))) }
            }
        }
    }

    @Test
    fun `helper session alone - protocol error faults and exits, end of input releases audio, no frame before HELLO`() {
        // Garbage from the app: FAULT PROTOCOL, exit 3, audio released.
        run {
            val audio = SyntheticAudio()
            val (toHelper, helperIn) = pipe()
            val (helperOut, fromHelper) = pipe()
            val exit = LinkedBlockingQueue<Int>()
            Thread { exit.put(HelperSession(helperIn, helperOut, audio, 2000, 1).run()); helperOut.close() }.start()
            assertTrue(HelperWire.read(fromHelper) is HelperMessage.Hello)
            HelperWire.write(toHelper, HelperMessage.Start(16000, CaptureMethod.INTERCEPT, InjectMethod.INTERCEPT))
            assertTrue(HelperWire.read(fromHelper) is HelperMessage.Started)
            toHelper.write(byteArrayOf(0x63, 0, 0, 0, 0)); toHelper.flush()
            var m = HelperWire.read(fromHelper)
            while (m is HelperMessage.Down) m = HelperWire.read(fromHelper)
            assertEquals(HelperMessage.Fault(FaultCode.PROTOCOL), m)
            assertEquals(HelperSession.EXIT_PROTOCOL, exit.poll(10, TimeUnit.SECONDS))
            assertEquals(0, audio.liveCaptures.get())
            assertEquals(0, audio.liveInjects.get())
        }
        // A helper-to-app frame type sent to the helper is a protocol error too.
        run {
            val (toHelper, helperIn) = pipe()
            val (helperOut, fromHelper) = pipe()
            val exit = LinkedBlockingQueue<Int>()
            Thread { exit.put(HelperSession(helperIn, helperOut, SyntheticAudio(), 2000, 1).run()) }.start()
            assertTrue(HelperWire.read(fromHelper) is HelperMessage.Hello)
            HelperWire.write(toHelper, HelperMessage.Pong(1))
            assertEquals(HelperMessage.Fault(FaultCode.PROTOCOL), HelperWire.read(fromHelper))
            assertEquals(HelperSession.EXIT_PROTOCOL, exit.poll(10, TimeUnit.SECONDS))
        }
        // End of input mid-call: exit 0, both directions released, no STOPPED sent to nobody.
        run {
            val audio = SyntheticAudio(captureFrames = 1)
            val (toHelper, helperIn) = pipe()
            val (helperOut, fromHelper) = pipe()
            val exit = LinkedBlockingQueue<Int>()
            Thread { exit.put(HelperSession(helperIn, helperOut, audio, 2000, 1).run()) }.start()
            assertTrue(HelperWire.read(fromHelper) is HelperMessage.Hello)
            HelperWire.write(toHelper, HelperMessage.Start(16000, CaptureMethod.VOICE_DOWNLINK, InjectMethod.TELEPHONY_TX))
            assertTrue(HelperWire.read(fromHelper) is HelperMessage.Started)
            assertTrue(HelperWire.read(fromHelper) is HelperMessage.Down)
            toHelper.close()
            assertEquals(HelperSession.EXIT_OK, exit.poll(10, TimeUnit.SECONDS))
            assertEquals(listOf("capture", "inject"), audio.stopped.sorted())
        }
    }

    private fun pipe(): Pair<OutputStream, InputStream> {
        val i = PipedInputStream(1 shl 20)
        return PipedOutputStream(i) to i
    }

    private fun waitUntil(cond: () -> Boolean) {
        val end = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
        while (!cond()) {
            if (System.nanoTime() > end) throw AssertionError("condition not met in 10 s")
            Thread.sleep(20)
        }
    }
}
