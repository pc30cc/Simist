package com.example.simcompanion.core.media

import java.util.concurrent.Executor
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.PI
import kotlin.math.sin

/**
 * The Opus codec warm-up (audio r2 U5): once per process, [frames] 20 ms frames of a generated sweep are encoded and
 * decoded with the media profile's Concentus encoder and decoder, so the code paths are compiled before a call's first
 * frames need them. Never call audio: the input is [sweep], a tone that glides from 100 Hz to 4 kHz.
 *
 * [request] hands the work to the injected [Executor] and never runs it on the calling thread; only the first request
 * of an instance does anything. The app's controller uses [process], the one instance of the process, with a background
 * thread at background priority (never the link Handler). Logs carry counts and times only.
 */
class MediaWarmup(
    val frames: Int = FRAMES,
    private val work: (Int) -> Result = ::concentusRoundTrip,
) {
    /** What one warm-up did: counts and its time only. */
    data class Result(val encoded: Int, val decoded: Int, val elapsedMs: Long)

    private val requested = AtomicBoolean(false)

    /** The warm-up's result once it finished; null before (or when it failed). */
    @Volatile var result: Result? = null
        private set

    /**
     * Asks for the warm-up. The first request hands it to [executor] and returns true; every later one returns false
     * and does nothing. [log] gets one line of counts and milliseconds, on the executor's thread.
     *
     * Nothing it does can end the process or the caller's work (U5 review round 1): a failure of the warm-up, an Error
     * included, is caught on the executor's thread and logged with its class only; an executor that refuses the task
     * (or cannot start a thread) is logged the same way, and the request is undone (returns false), so a later request
     * can try again.
     */
    fun request(executor: Executor, log: (String) -> Unit = {}): Boolean {
        if (!requested.compareAndSet(false, true)) return false
        val task = Runnable {
            try {
                val r = work(frames)
                result = r
                log("media: codec warm-up done encoded=${r.encoded} decoded=${r.decoded} ms=${r.elapsedMs}")
            } catch (t: Throwable) { // an Error too: the warm-up never ends the process
                log("media: codec warm-up failed (${t.javaClass.simpleName})")
            }
        }
        try {
            executor.execute(task)
        } catch (t: Throwable) {
            requested.set(false) // not started: a later request may try again
            log("media: codec warm-up not started (${t.javaClass.simpleName})")
            return false
        }
        return true
    }

    companion object {
        /** 300 frames: 6 s of audio. */
        const val FRAMES = 300

        /** The process's one warm-up. */
        val process = MediaWarmup()

        private const val SWEEP_FROM_HZ = 100.0
        private const val SWEEP_TO_HZ = 4000.0
        private const val SWEEP_AMPLITUDE = 8000.0

        /**
         * Frame [index] of the generated sweep over [total] frames: a linear chirp from 100 Hz to 4 kHz at about
         * −12 dBFS, 16 kHz mono. Deterministic test-style data, never call audio.
         */
        fun sweep(index: Int, total: Int = FRAMES): ShortArray {
            val rate = MediaConstants.SAMPLE_RATE_HZ.toDouble()
            val seconds = maxOf(total, 1) * MediaConstants.FRAME_SAMPLES / rate
            val k = (SWEEP_TO_HZ - SWEEP_FROM_HZ) / seconds
            return ShortArray(MediaConstants.FRAME_SAMPLES) { i ->
                val t = (index * MediaConstants.FRAME_SAMPLES + i) / rate
                (SWEEP_AMPLITUDE * sin(2 * PI * (SWEEP_FROM_HZ * t + k * t * t / 2))).toInt().toShort()
            }
        }

        /** Encodes and decodes [frames] frames of [sweep] with the media profile's Concentus codec. */
        fun concentusRoundTrip(frames: Int): Result {
            val start = System.nanoTime()
            val encoder = ConcentusOpusEncoder()
            val decoder = ConcentusOpusDecoder()
            var encoded = 0
            var decoded = 0
            try {
                for (i in 0 until frames) {
                    val packet = encoder.encode(sweep(i, frames)) ?: continue
                    encoded++
                    if (decoder.decode(packet) != null) decoded++
                }
            } finally {
                encoder.release()
                decoder.release()
            }
            return Result(encoded, decoded, (System.nanoTime() - start) / 1_000_000)
        }
    }
}
