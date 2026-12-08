package com.example.simcompanion.selfadb

import com.example.simcompanion.selfadb.client.AdbConnection
import com.example.simcompanion.selfadb.client.TlsUpgrade
import com.example.simcompanion.selfadb.helper.AdbStreamChannel
import com.example.simcompanion.selfadb.helper.CaptureMethod
import com.example.simcompanion.selfadb.helper.HelperCallBridge
import com.example.simcompanion.selfadb.helper.HelperLaunch
import com.example.simcompanion.selfadb.helper.HelperLink
import com.example.simcompanion.selfadb.helper.HelperMessage
import com.example.simcompanion.selfadb.helper.HelperSession
import com.example.simcompanion.selfadb.helper.InjectMethod
import com.example.simcompanion.selfadb.helper.Opened
import com.example.simcompanion.selfadb.tls.AdbTls
import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.Timeout
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.Socket
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import javax.net.ssl.SSLSocket

/** The call bridge end to end: app adb client → fake adbd `exec:` → real HelperSession → synthetic audio. */
@Timeout(60)
class HelperCallBridgeTest {
    private val gateway = AdbIdentity.generate()
    private val adbdIdentity = AdbIdentity.generate()
    private val command = HelperLaunch.command("/data/app/~~abc==/com.example.simcompanion-xyz==/base.apk")

    private fun tls() = TlsUpgrade { plain ->
        val raw = (plain as SocketTransport).socket
        val ssl = AdbTls.clientContext(gateway.keyPair.private, gateway.certificate, AdbTls.ServerTrust.Any).socketFactory
            .createSocket(raw, "127.0.0.1", raw.port, true) as SSLSocket
        ssl.enabledProtocols = arrayOf("TLSv1.3")
        ssl.startHandshake()
        SocketTransport(ssl)
    }

    private fun <T> withBridge(audio: SyntheticAudio, frameSamples: Int = 320, body: (HelperCallBridge, AdbConnection, CopyOnWriteArrayList<String>) -> T): T {
        val linkEvents = CopyOnWriteArrayList<String>()
        val adbd = FakeAdbd(
            adbdIdentity, listOf(gateway.keyPair.public),
            execHandlers = mapOf(command to { i: InputStream, o: OutputStream -> HelperSession(i, o, audio, 2000, 77).run() }),
        )
        adbd.use {
            val conn = AdbConnection.connect(SocketTransport(Socket(InetAddress.getLoopbackAddress(), adbd.port)), tls())
            conn.use {
                val link = HelperLink.open(AdbStreamChannel(conn.exec(command)))
                val bridge = HelperCallBridge(link, frameSamples = frameSamples) { fault, error -> linkEvents += "closed:$fault:${error?.javaClass?.simpleName}" }
                return body(bridge, conn, linkEvents)
            }
        }
    }

    private class CallSink(private val uplinkSource: () -> ShortArray) : HelperCallBridge.Sink {
        val down = LinkedBlockingQueue<ShortArray>()
        val routes = LinkedBlockingQueue<HelperMessage.Started>()
        val failures = LinkedBlockingQueue<String>()
        val pulled = AtomicInteger()
        override fun onDownlink(frame: ShortArray) { down.put(frame) }
        override fun nextUplink(): ShortArray { pulled.incrementAndGet(); return uplinkSource() }
        override fun onRoute(started: HelperMessage.Started) { routes.put(started) }
        override fun onFailed(reason: String) { failures.put(reason) }
    }

    @Test
    fun `best route on Android 13+ is interception both ways, frames re-chunked in order, each downlink frame paces one uplink frame`() {
        val audio = SyntheticAudio(captureFrames = 20)
        withBridge(audio, frameSamples = 160) { bridge, _, _ ->
            assertEquals(CaptureMethod.INTERCEPT to InjectMethod.INTERCEPT, bridge.routePlan.first())
            var n = 0
            val sink = CallSink { ShortArray(160) { (n * 1000 + it).toShort() }.also { n++ } }
            assertTrue(bridge.start(sink))
            val route = sink.routes.poll(10, TimeUnit.SECONDS)!!
            assertEquals(Opened.OPEN, route.capture)
            assertEquals(Opened.OPEN, route.inject)
            assertEquals(listOf("capture:INTERCEPT:16000", "inject:INTERCEPT:16000"), audio.opened.toList())
            // 20 helper frames of 320 samples = 40 bridge frames of 160, in capture order.
            var k = 0
            repeat(40) {
                val f = sink.down.poll(10, TimeUnit.SECONDS)!!
                assertEquals(160, f.size)
                for (s in f) assertEquals((k++ % 30000).toShort(), s)
            }
            // One uplink frame per downlink frame, injected in order.
            repeat(40) { i -> assertArrayEquals(ShortArray(160) { (i * 1000 + it).toShort() }, audio.injected.poll(10, TimeUnit.SECONDS)) }
            // The counters move right after each frame's send returns (after adbd's OKAY), so wait for the last one.
            waitUntil { bridge.uplinkFrames == 40L }
            assertEquals(40, sink.pulled.get())
            assertEquals(40L, bridge.downlinkFrames)
            bridge.stop()
            waitUntil { audio.liveCaptures.get() == 0 && audio.liveInjects.get() == 0 }
            assertNull(sink.failures.poll(200, TimeUnit.MILLISECONDS))
        }
    }

    @Test
    fun `a refused route falls back to the next, and a second call after stop starts cleanly`() {
        val audio = SyntheticAudio(captureFrames = 3, captureFailing = setOf(CaptureMethod.INTERCEPT), injectFailing = setOf(InjectMethod.INTERCEPT))
        withBridge(audio) { bridge, _, _ ->
            val sink = CallSink { ShortArray(320) }
            assertTrue(bridge.start(sink))
            val route = sink.routes.poll(10, TimeUnit.SECONDS)!!
            assertEquals(Opened.OPEN, route.capture)
            assertEquals(Opened.OPEN, route.inject)
            // INTERCEPT capture refused with each inject (TELEPHONY_TX opened alone on the 2nd try and was released by the
            // next START), then VOICE_DOWNLINK + INTERCEPT inject refused, then VOICE_DOWNLINK + TELEPHONY_TX.
            assertEquals(
                listOf("inject:TELEPHONY_TX:16000", "capture:VOICE_DOWNLINK:16000", "capture:VOICE_DOWNLINK:16000", "inject:TELEPHONY_TX:16000"),
                audio.opened.toList(),
            )
            assertEquals(1, audio.liveCaptures.get())
            assertEquals(1, audio.liveInjects.get())
            repeat(3) { assertEquals(320, sink.down.poll(10, TimeUnit.SECONDS)!!.size) }
            bridge.stop()
            val second = CallSink { ShortArray(320) }
            assertTrue(bridge.start(second))
            assertEquals(Opened.OPEN, second.routes.poll(10, TimeUnit.SECONDS)!!.inject)
            assertEquals(320, second.down.poll(10, TimeUnit.SECONDS)!!.size)
            // Nothing reached the first call's sink after its stop.
            assertNull(sink.down.poll(200, TimeUnit.MILLISECONDS))
            bridge.stop()
        }
    }

    @Test
    fun `no injection route - the far end still reaches the iPhone, the route says injection is off, nothing is injected`() {
        val audio = SyntheticAudio(captureFrames = 5, injectFailing = setOf(InjectMethod.INTERCEPT, InjectMethod.TELEPHONY_TX))
        withBridge(audio) { bridge, _, _ ->
            val sink = CallSink { ShortArray(320) { 7 } }
            assertTrue(bridge.start(sink))
            val route = sink.routes.poll(10, TimeUnit.SECONDS)!!
            assertEquals(Opened.OPEN, route.capture)
            assertEquals(Opened.NOT_REQUESTED, route.inject)
            assertEquals(CaptureMethod.INTERCEPT.name, audio.opened.last().split(":")[1])
            repeat(5) { assertEquals(320, sink.down.poll(10, TimeUnit.SECONDS)!!.size) }
            waitUntil { sink.pulled.get() == 5 } // still pulled (right after each frame), so the jitter buffer drains
            assertNull(audio.injected.poll(200, TimeUnit.MILLISECONDS))
            assertEquals(0L, bridge.uplinkFrames)
            bridge.stop()
        }
    }

    @Test
    fun `no capture route - the call honestly has no audio`() {
        val audio = SyntheticAudio(captureFailing = CaptureMethod.entries.toSet())
        withBridge(audio) { bridge, _, _ ->
            val sink = CallSink { ShortArray(320) }
            assertTrue(bridge.start(sink))
            assertEquals("no capture route opened", sink.failures.poll(10, TimeUnit.SECONDS))
            assertNull(sink.routes.poll(200, TimeUnit.MILLISECONDS))
            assertNull(sink.down.poll(100, TimeUnit.MILLISECONDS))
            assertEquals(0, audio.liveCaptures.get())
        }
    }

    @Test
    fun `the adb connection dropping mid-call fails the call once and reports the link loss`() {
        val audio = SyntheticAudio(captureFrames = 1)
        withBridge(audio) { bridge, conn, linkEvents ->
            val sink = CallSink { ShortArray(320) }
            assertTrue(bridge.start(sink))
            sink.routes.poll(10, TimeUnit.SECONDS)!!
            sink.down.poll(10, TimeUnit.SECONDS)!!
            conn.close()
            assertEquals("helper link closed", sink.failures.poll(10, TimeUnit.SECONDS))
            assertNull(sink.failures.poll(200, TimeUnit.MILLISECONDS))
            waitUntil { linkEvents.isNotEmpty() }
            assertTrue(linkEvents.first().startsWith("closed:null"))
            // The helper saw its input end and released the audio.
            waitUntil { audio.liveCaptures.get() == 0 && audio.liveInjects.get() == 0 }
            assertFalse(bridge.start(CallSink { ShortArray(320) }))
        }
    }

    @Test
    fun `route plans follow the helper's offer`() {
        fun hello(c: Set<CaptureMethod>, i: Set<InjectMethod>) = HelperMessage.Hello(1, 34, 2000, 1, c, i)
        assertEquals(
            listOf(
                CaptureMethod.VOICE_DOWNLINK to InjectMethod.TELEPHONY_TX,
                CaptureMethod.TELEPHONY_RX to InjectMethod.TELEPHONY_TX,
                CaptureMethod.VOICE_CALL to InjectMethod.TELEPHONY_TX,
            ),
            HelperCallBridge.planFor(hello(setOf(CaptureMethod.VOICE_CALL, CaptureMethod.VOICE_DOWNLINK, CaptureMethod.TELEPHONY_RX), setOf(InjectMethod.TELEPHONY_TX))),
        )
        assertEquals(listOf(CaptureMethod.VOICE_CALL to null), HelperCallBridge.planFor(hello(setOf(CaptureMethod.VOICE_CALL), emptySet())))
        assertEquals(emptyList<Any>(), HelperCallBridge.planFor(hello(emptySet(), setOf(InjectMethod.TELEPHONY_TX))))
    }

    private fun waitUntil(cond: () -> Boolean) {
        val end = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
        while (!cond()) {
            if (System.nanoTime() > end) throw AssertionError("condition not met in 10 s")
            Thread.sleep(20)
        }
    }

    @Suppress("unused")
    private val unusedLatch = CountDownLatch(0)
}
