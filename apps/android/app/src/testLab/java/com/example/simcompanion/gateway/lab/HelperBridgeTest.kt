package com.example.simcompanion.gateway.lab

import android.os.Process
import com.example.simcompanion.lab.helper.Frames
import com.example.simcompanion.lab.helper.HelperAuth
import com.example.simcompanion.lab.helper.StartReport
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.shadows.ShadowLog
import java.io.DataInputStream
import java.io.DataOutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.SecureRandom
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/**
 * The lab bridge against a fake helper on a loopback socket of this host (audio r2 U2): the helper's side of the
 * challenge (HelperAuth), HELLO, and START answered by the real StartReport. BRIDGING only on `started: true`; a START
 * answered `started: false` and a helper that goes away while bridging both reach onFailed. Synthetic frames only; no
 * phone, no call, no audio. Robolectric for android.util.Log and org.json.
 */
@RunWith(RobolectricTestRunner::class)
class HelperBridgeTest {
    private val token = "00112233445566778899aabbccddeeff"
    private val server = ServerSocket().apply { bind(InetSocketAddress(InetAddress.getByName("127.0.0.1"), 0)) }
    private val commands = LinkedBlockingQueue<Int>()
    /** The config of every START the bridge sent. */
    private val starts = LinkedBlockingQueue<JSONObject>()
    @Volatile private var helperOut: DataOutputStream? = null
    @Volatile private var helperSocket: Socket? = null

    /** The fake helper: authenticates, says HELLO, then records every frame type the bridge sends. */
    private val helper = Thread {
        runCatching {
            val s = server.accept()
            helperSocket = s
            val input = DataInputStream(s.getInputStream().buffered())
            val o = DataOutputStream(s.getOutputStream().buffered())
            val proof = HelperAuth.helperVerify(input, o, token, ByteArray(16).also { SecureRandom().nextBytes(it) })!!
            HelperAuth.writeProof(o, proof)
            helperOut = o
            Frames.write(o, Frames.HELLO, JSONObject().put("version", 1).toString().toByteArray())
            while (true) {
                val (type, payload) = Frames.read(input) ?: break
                if (type == Frames.START) starts.put(JSONObject(String(payload)))
                commands.put(type)
            }
        }
    }.apply { isDaemon = true; start() }

    @After
    fun tearDown() {
        runCatching { helperSocket?.close() }
        runCatching { server.close() }
    }

    private fun answer(o: JSONObject) = synchronized(this) { Frames.write(helperOut!!, Frames.INFO, o.toString().toByteArray()) }

    private fun waitFor(what: String, cond: () -> Boolean) {
        val end = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
        while (!cond()) {
            assertTrue("timed out waiting for $what", System.nanoTime() < end)
            Thread.sleep(5)
        }
    }

    private fun connected(trimBacklog: Boolean = false): Pair<HelperBridge, MutableList<String>> {
        val b = HelperBridge(server.localPort, token, trimBacklog = trimBacklog)
        val failures = CopyOnWriteArrayList<String>()
        b.onFailed = { failures += it }
        assertTrue(b.connect())
        waitFor("CONNECTED") { b.state == LabCallAudioPort.State.CONNECTED }
        return b to failures
    }

    @Test
    fun aStartAnsweredWithoutCaptureFailsAndNeverBridges() {
        val (b, failures) = connected()
        b.start()
        assertEquals(Frames.START, commands.poll(5, TimeUnit.SECONDS))
        // Audio r2 U5 review round 1: the helper's backlog guard only measures unless the lab screen asks for trimming.
        assertEquals(false, starts.single().get("trimBacklog"))
        answer(StartReport.build(16000, "intercept", IllegalStateException(), "intercept", null, true))
        waitFor("onFailed") { failures.isNotEmpty() }
        assertEquals(listOf(HelperBridge.REASON_NO_CAPTURE), failures.toList())
        assertEquals(LabCallAudioPort.State.CONNECTED, b.state)
        // An answer nobody waits for (no START pending) fails nothing.
        answer(StartReport.build(16000, "intercept", IllegalStateException(), "intercept", null, true))
        answer(JSONObject().put("probe", JSONObject().put("sdk", 1)))
        Thread.sleep(100)
        assertEquals(1, failures.size)
        b.close()
        assertEquals("closing a bridge that never bridged fails nothing", 1, failures.size)
    }

    @Test
    fun aStartWithCaptureBridgesAndTheHelperGoingAwayFailsOnce() {
        val (b, failures) = connected()
        b.start()
        assertEquals(Frames.START, commands.poll(5, TimeUnit.SECONDS))
        answer(StartReport.build(16000, "intercept", null, "intercept", UnsupportedOperationException(), null))
        waitFor("BRIDGING") { b.state == LabCallAudioPort.State.BRIDGING }
        assertTrue(failures.isEmpty())
        helperSocket!!.close() // the helper process ended (killed, USB gone)
        waitFor("onFailed") { failures.isNotEmpty() }
        assertEquals(listOf(HelperBridge.REASON_CONNECTION_ENDED), failures.toList())
        assertEquals(LabCallAudioPort.State.DISCONNECTED, b.state)
        b.close()
        Thread.sleep(50)
        assertEquals("once", 1, failures.size)
    }

    @Test
    fun theHolderForgetsABridgeWhoseHelperWentAwayButKeepsANewerOne() {
        val (b, _) = connected()
        LabBridgeHolder.set(b)
        val changes = AtomicInteger()
        val watch = LabBridgeHolder.observe { changes.incrementAndGet() }
        try {
            helperSocket!!.close() // the helper process ended: the bridge closes itself
            // The holder is cleared on the bridge's reader thread just before its observers are told, so wait for both.
            waitFor("holder cleared and observers told") { LabBridgeHolder.bridge == null && changes.get() > 0 }
            Thread.sleep(50)
            assertEquals("observers hear the change once (the media glue stops offering MEDIA)", 1, changes.get())
            // A bridge closing after a newer one was set leaves the newer one in the holder.
            val newer = HelperBridge(server.localPort, token)
            LabBridgeHolder.set(newer)
            b.close()
            assertSame(newer, LabBridgeHolder.bridge)
            assertEquals(2, changes.get())
        } finally {
            watch.close()
            LabBridgeHolder.clear(LabBridgeHolder.bridge)
        }
    }

    @Test
    fun aBridgeStoppedBeforeItsHelperGoesAwayFailsNothing() {
        val (b, failures) = connected()
        b.start()
        assertEquals(Frames.START, commands.poll(5, TimeUnit.SECONDS))
        answer(StartReport.build(16000, "intercept", null, "intercept", null, true))
        waitFor("BRIDGING") { b.state == LabCallAudioPort.State.BRIDGING }
        b.stop()
        assertEquals(Frames.STOP, commands.poll(5, TimeUnit.SECONDS))
        assertEquals(LabCallAudioPort.State.CONNECTED, b.state)
        helperSocket!!.close()
        waitFor("DISCONNECTED") { b.state == LabCallAudioPort.State.DISCONNECTED }
        Thread.sleep(50)
        assertFalse(failures.isNotEmpty())
    }

    /**
     * Audio r2 U5: the reader thread, which carries every downlink frame into the media pump (and its Concentus
     * encode), runs at THREAD_PRIORITY_URGENT_AUDIO; the thread that connected keeps its own priority.
     */
    @Test
    fun theReaderThreadDeliversDownlinkAtUrgentAudioPriority() {
        val (b, _) = connected()
        try {
            val seen = LinkedBlockingQueue<Pair<String, Int>>()
            b.onDownlink = { seen.put(Thread.currentThread().name to Process.getThreadPriority(0)) }
            synchronized(this) { Frames.write(helperOut!!, Frames.DOWN, Frames.bytes(ShortArray(320))) }
            assertEquals(HelperBridge.RX_THREAD to Process.THREAD_PRIORITY_URGENT_AUDIO, seen.poll(5, TimeUnit.SECONDS))
            assertEquals(0, Process.getThreadPriority(0))
        } finally {
            b.close()
        }
    }

    /** Audio r2 U5 review round 1: the lab screen's trim switch reaches the helper in the START config. */
    @Test
    fun aBridgeAskedToTrimSaysSoInItsStart() {
        val (b, _) = connected(trimBacklog = true)
        try {
            b.start("voice_downlink", "auto")
            assertEquals(Frames.START, commands.poll(5, TimeUnit.SECONDS))
            val cfg = starts.single()
            assertEquals(true, cfg.get("trimBacklog"))
            assertEquals("voice_downlink", cfg.getString("capture"))
            assertFalse(cfg.has("inject"))
        } finally {
            b.close()
        }
    }

    /**
     * Audio r2 U5 review round 1: the helper's guard counts reach the SC.lab log as numbers only (a string, an object,
     * an array or null in their place is left out; a fraction is logged whole), each line with its START's sequence
     * number; a downlink-stopped INFO is logged, never kept as the last INFO (it can come from an earlier START).
     */
    @Test
    fun theGuardCountsAreLoggedAsNumbersOnlyWithTheirStart() {
        val (b, _) = connected()
        try {
            b.start()
            assertEquals(Frames.START, commands.poll(5, TimeUnit.SECONDS))
            val guard = JSONObject().put("trimming", 0).put("reads", 51).put("unknown", "not a count")
                .put("windows", JSONObject().put("n", 1)).put("trimRequests", JSONArray().put(2)).put("trims", 2.7)
                .put("maxBacklogMs", JSONObject.NULL).put("someOtherKey", 5)
            answer(StartReport.build(16000, "intercept", null, "intercept", null, true).put("startSeq", 3).put("backlogGuard", guard))
            waitFor("BRIDGING") { b.state == LabCallAudioPort.State.BRIDGING }
            answer(JSONObject().put("startSeq", "three").put("downlinkStopped", guard))
            answer(JSONObject().put("startSeq", 2).put("downlinkStopped", JSONObject().put("reads", 7)))
            fun lines() = ShadowLog.getLogsForTag(HelperBridge.TAG).map { it.msg }
            waitFor("both downlink-stopped lines") { lines().count { it.startsWith("helper downlink stopped") } == 2 }
            val start = lines().single { it.startsWith("START answered") }
            assertTrue(start, start.startsWith("START answered start_seq=3 started=true "))
            assertTrue(start, start.endsWith(" backlog_guard trimming=0 reads=51 trims=2"))
            assertEquals(
                listOf(
                    "helper downlink stopped start_seq=-1 backlog_guard trimming=0 reads=51 trims=2",
                    "helper downlink stopped start_seq=2 backlog_guard reads=7",
                ),
                lines().filter { it.startsWith("helper downlink stopped") },
            )
            for (l in lines()) assertFalse(l, l.contains("not a count") || l.contains("{") || l.contains("2.7"))
            assertTrue("the last INFO is still the START answer", b.lastInfo!!.has("started"))
        } finally {
            b.close()
        }
    }
}
