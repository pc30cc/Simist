package com.example.simcompanion.core.media

import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotEquals
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertSame
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/**
 * The codec warm-up (audio r2 U5): once per instance (the app uses the process's one instance), on the injected
 * executor and never on the calling thread. Generated sweep only; no call audio.
 */
class MediaWarmupTest {
    /** An executor that only queues: a task runs when the test runs it, on a thread of the test's choosing. */
    private class QueueExecutor : Executor {
        val tasks = Collections.synchronizedList(mutableListOf<Runnable>())
        override fun execute(command: Runnable) { tasks += command }
        fun runOnNewThread(name: String) {
            val t = Thread({ tasks.toList().forEach { it.run() } }, name)
            t.start()
            t.join(5_000)
        }
    }

    @Test
    fun runsOnceOnTheInjectedExecutorNeverOnTheCallingThread() {
        val threads = Collections.synchronizedList(mutableListOf<String>())
        val warmup = MediaWarmup(frames = 3) { n ->
            threads += Thread.currentThread().name
            MediaWarmup.Result(n, n, 7)
        }
        val executor = QueueExecutor()
        val logs = Collections.synchronizedList(mutableListOf<String>())
        assertTrue(warmup.request(executor) { logs += it })
        assertTrue(threads.isEmpty(), "nothing runs on the calling thread")
        assertNull(warmup.result)
        // Later requests, from this or another caller, add nothing.
        assertFalse(warmup.request(executor) { logs += it })
        assertFalse(warmup.request(Executor { it.run() }) { logs += it })
        assertEquals(1, executor.tasks.size)
        executor.runOnNewThread("warmup-test-worker")
        assertEquals(listOf("warmup-test-worker"), threads.toList())
        assertNotEquals(Thread.currentThread().name, threads.single())
        assertEquals(MediaWarmup.Result(3, 3, 7), warmup.result)
        assertEquals(listOf("media: codec warm-up done encoded=3 decoded=3 ms=7"), logs.toList())
    }

    @Test
    fun concurrentRequestsHandOverOneTask() {
        val runs = AtomicInteger()
        val warmup = MediaWarmup(frames = 1) { runs.incrementAndGet(); MediaWarmup.Result(1, 1, 0) }
        val executor = QueueExecutor()
        val go = CountDownLatch(1)
        val accepted = AtomicInteger()
        val callers = (1..8).map {
            Thread { go.await(); if (warmup.request(executor)) accepted.incrementAndGet() }.apply { start() }
        }
        go.countDown()
        callers.forEach { it.join(5_000) }
        assertEquals(1, accepted.get())
        assertEquals(1, executor.tasks.size)
        executor.runOnNewThread("warmup-test-worker")
        assertEquals(1, runs.get())
    }

    @Test
    fun aFailedWarmUpLogsTheClassOnly() {
        val warmup = MediaWarmup(frames = 1) { throw IllegalStateException("synthetic detail that must not be logged") }
        val logs = mutableListOf<String>()
        val done = CountDownLatch(1)
        warmup.request({ task -> Thread { task.run(); done.countDown() }.start() }) { logs += it }
        assertTrue(done.await(5, TimeUnit.SECONDS))
        assertEquals(listOf("media: codec warm-up failed (IllegalStateException)"), logs)
        assertNull(warmup.result)
    }

    /** U5 review round 1: an Error in the warm-up is caught on its thread too; it would otherwise end the process. */
    @Test
    fun anErrorInTheWarmUpIsLoggedByClassAndGoesNoFurther() {
        val warmup = MediaWarmup(frames = 1) { throw AssertionError("synthetic detail that must not be logged") }
        val executor = QueueExecutor()
        val logs = mutableListOf<String>()
        assertTrue(warmup.request(executor) { logs += it })
        // Run here on purpose: an Error that escaped the task would fail this test.
        executor.tasks.single().run()
        assertEquals(listOf("media: codec warm-up failed (AssertionError)"), logs)
        assertNull(warmup.result)
    }

    /**
     * U5 review round 1: an executor that refuses the task (or cannot start a thread) neither throws at the caller nor
     * uses up the request: it is logged by class, the request returns false, and a later request runs the warm-up.
     */
    @Test
    fun aRefusedTaskIsLoggedAndALaterRequestMayTryAgain() {
        val warmup = MediaWarmup(frames = 2) { n -> MediaWarmup.Result(n, n, 1) }
        val logs = mutableListOf<String>()
        val refusing = Executor { throw java.util.concurrent.RejectedExecutionException("synthetic detail") }
        assertFalse(warmup.request(refusing) { logs += it })
        assertFalse(warmup.request(Executor { throw OutOfMemoryError("synthetic detail") }) { logs += it })
        assertEquals(
            listOf("media: codec warm-up not started (RejectedExecutionException)", "media: codec warm-up not started (OutOfMemoryError)"),
            logs,
        )
        val executor = QueueExecutor()
        assertTrue(warmup.request(executor) { logs += it })
        executor.runOnNewThread("warmup-test-worker")
        assertEquals(MediaWarmup.Result(2, 2, 1), warmup.result)
    }

    @Test
    fun theProcessHasOneWarmUpOfThreeHundredFrames() {
        assertSame(MediaWarmup.process, MediaWarmup.process)
        assertEquals(300, MediaWarmup.FRAMES)
        assertEquals(MediaWarmup.FRAMES, MediaWarmup.process.frames)
    }

    @Test
    fun theRealRoundTripEncodesAndDecodesEveryFrameOfTheSweep() {
        val r = MediaWarmup.concentusRoundTrip(MediaWarmup.FRAMES)
        assertEquals(300, r.encoded)
        assertEquals(300, r.decoded)
        assertTrue(r.elapsedMs >= 0)
    }

    @Test
    fun theSweepIsGeneratedDeterministicAndNeitherSilentNorClipped() {
        val a = MediaWarmup.sweep(10)
        assertEquals(MediaConstants.FRAME_SAMPLES, a.size)
        assertArrayEquals(a, MediaWarmup.sweep(10))
        val peak = (0 until MediaWarmup.FRAMES).maxOf { i -> MediaWarmup.sweep(i).maxOf { kotlin.math.abs(it.toInt()) } }
        assertTrue(peak in 7000..8000, "peak $peak")
        // The frequency rises: the last frame crosses zero far more often than the first.
        fun crossings(f: ShortArray) = (1 until f.size).count { (f[it - 1] < 0) != (f[it] < 0) }
        assertTrue(crossings(MediaWarmup.sweep(MediaWarmup.FRAMES - 1)) > 10 * maxOf(1, crossings(MediaWarmup.sweep(0))))
    }
}
