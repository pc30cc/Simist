package com.example.simcompanion.gateway.media

import android.os.Process
import com.example.simcompanion.gateway.telephony.calls.CallDirection
import com.example.simcompanion.gateway.telephony.calls.CallSnapshot
import com.example.simcompanion.gateway.telephony.calls.CallState
import com.example.simcompanion.protocol.LinkClock
import com.example.simcompanion.protocol.LinkTimer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

/**
 * The codec warm-up's thread and the controller's default warm-up (audio r2 U5 review round 1: every controller test
 * injects its own warm-up, so these are the only tests of the real ones). Robolectric for android.os.Process. The
 * warm-up encodes a generated sweep; no call audio, no phone.
 */
@RunWith(RobolectricTestRunner::class)
class MediaWarmupThreadTest {
    private data class Seen(val thread: Thread, val name: String, val priority: Int, val daemon: Boolean)

    private fun seenHere() = Thread.currentThread().let { Seen(it, it.name, Process.getThreadPriority(0), it.isDaemon) }

    @Test
    fun aTaskRunsOnItsOwnDaemonThreadAtBackgroundPriorityNeverOnTheCaller() {
        val seen = LinkedBlockingQueue<Seen>()
        MediaWarmupThread.execute { seen.put(seenHere()) }
        val s = seen.poll(5, TimeUnit.SECONDS)!!
        assertNotSame(Thread.currentThread(), s.thread)
        assertEquals(MediaWarmupThread.NAME, s.name)
        assertEquals(Process.THREAD_PRIORITY_BACKGROUND, s.priority)
        assertTrue(s.daemon)
        assertEquals("the caller keeps its priority", 0, Process.getThreadPriority(0))
    }

    /**
     * The controller's default warm-up, the one the app runs: at the first ringing call with a port, the process's
     * Concentus warm-up runs on the media-warmup thread at background priority and logs counts and milliseconds only;
     * the link context goes on at once.
     */
    @Test
    fun theControllersDefaultWarmUpRunsTheRealOneOnThatThread() {
        val lines = LinkedBlockingQueue<Pair<String, Seen>>()
        val clock = object : LinkClock {
            override fun nowMs() = 0L
            override fun schedule(delayMs: Long, task: () -> Unit) = LinkTimer {}
        }
        val port = object : CallAudioPort {
            override fun start(sink: CallAudioPort.Sink) = true
            override fun stop() {}
        }
        val c = CallMediaController({ port }, clock, { it() }, log = { lines.put(it to seenHere()) })
        c.onCall(
            CallSnapshot(
                callId = "c1", revision = 1, direction = CallDirection.INCOMING, state = CallState.RINGING_IN,
                subscriptionId = 1, number = null, supportedActions = emptySet(), connectedAtWallMillis = null,
                endCause = null, endTone = null, originatingOperationId = null,
            ),
        )
        val (line, s) = lines.poll(60, TimeUnit.SECONDS)!!
        assertTrue(line, Regex("media: codec warm-up done encoded=300 decoded=300 ms=\\d+").matches(line))
        assertNotSame(Thread.currentThread(), s.thread)
        assertEquals(MediaWarmupThread.NAME, s.name)
        assertEquals(Process.THREAD_PRIORITY_BACKGROUND, s.priority)
    }
}
