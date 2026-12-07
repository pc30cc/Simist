package com.example.simcompanion.gateway.lab

import android.os.Process
import com.example.simcompanion.lab.helper.HelperMain
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

/**
 * The lab helper's downlink capture thread (audio r2 U5 review round 1), here because the helper module's own host
 * tests have no Robolectric for android.os.Process: the thread a START reads the capture on runs at
 * THREAD_PRIORITY_URGENT_AUDIO, as the app's bridge reader does; the thread that started it keeps its own priority.
 * No helper process, no AudioRecord, no audio.
 */
@RunWith(RobolectricTestRunner::class)
class HelperAudioThreadTest {
    @Test
    fun theHelpersDownlinkThreadRunsAtUrgentAudioPriority() {
        val seen = LinkedBlockingQueue<Triple<String, Int, Boolean>>()
        val t = HelperMain.startAudioThread(HelperMain.DOWNLINK_THREAD) {
            seen.put(Triple(Thread.currentThread().name, Process.getThreadPriority(0), Thread.currentThread().isDaemon))
        }
        assertEquals(
            Triple(HelperMain.DOWNLINK_THREAD, Process.THREAD_PRIORITY_URGENT_AUDIO, true),
            seen.poll(5, TimeUnit.SECONDS),
        )
        t.join(5000)
        assertTrue(!t.isAlive)
        assertEquals(0, Process.getThreadPriority(0))
    }
}
