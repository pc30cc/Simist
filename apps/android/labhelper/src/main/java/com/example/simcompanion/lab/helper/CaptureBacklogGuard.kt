// Adapted from Tether 1.3.3 (MIT, d1f97d3; same code as 2tell-old b5998b5): android/helper/src/main/java/app/twotell/helper/HelperMain.kt lines 380-382 and 514-539, android/helper/src/main/java/app/twotell/helper/CallAudio.kt lines 158-170
package com.example.simcompanion.lab.helper

import org.json.JSONObject

/**
 * The downlink capture's standing-delay guard (audio r2 U5), pure so that it is host-tested; [CallAudio] reads the
 * backlog from the AudioRecord's timestamps and does the reads.
 *
 * The smallest backlog over a window of [windowReads] reads (50, one second of 20 ms reads) is delay that never drains:
 * a slow start, a pause. When it is over one frame (20 ms), the capture is drained down to half a frame (10 ms). The
 * window's minimum, not the instant value: some capture paths deliver in bursts of 100 ms or more, and right after a
 * burst the backlog is high without any lasting delay, so trimming then would throw away far-end voice. Only audio
 * already buffered is discarded (non-blocking reads, [drain]), since the estimate comes from timestamps and can be
 * wrong; a negative (unknown) estimate is ignored.
 *
 * Not thread safe: one downlink thread owns an instance. Its counts (samples, reported in ms) go into the helper's INFO
 * and its downlink stop line; never audio.
 */
class CaptureBacklogGuard(val rate: Int, val windowReads: Int = WINDOW_READS) {
    init {
        require(rate > 0 && windowReads > 0) { "rate and window must be positive" }
    }

    /** One frame (20 ms) and half a frame (10 ms) in samples. */
    val frameSamples = rate / 50
    val halfFrameSamples = rate / 100

    private var windowMin = Int.MAX_VALUE
    private var inWindow = 0

    var reads = 0L; private set
    /** Reads whose backlog estimate was negative (no timestamp): ignored. */
    var unknown = 0L; private set
    var windows = 0L; private set
    var trims = 0L; private set
    var trimAsked = 0L; private set
    var trimmed = 0L; private set
    var maxBacklog = 0; private set
    /** Stale capture drained when the capture opened (up to [openDrainMax]). */
    var openDrained = 0L; private set

    /** At most this much is drained when the capture opens: one second. */
    val openDrainMax: Int get() = rate

    /**
     * One read's backlog estimate in samples (negative: unknown). Returns how many samples to drain now with
     * non-blocking reads (0: none); report what was drained with [noteTrimmed].
     */
    fun onRead(backlog: Int): Int {
        reads++
        if (backlog < 0) {
            unknown++
            return 0
        }
        if (backlog > maxBacklog) maxBacklog = backlog
        windowMin = minOf(windowMin, backlog)
        if (++inWindow < windowReads) return 0
        val min = windowMin
        windowMin = Int.MAX_VALUE
        inWindow = 0
        windows++
        if (min <= frameSamples) return 0
        val ask = min - halfFrameSamples
        trims++
        trimAsked += ask
        return ask
    }

    fun noteTrimmed(samples: Int) { trimmed += maxOf(samples, 0) }

    fun noteOpenDrained(samples: Int) { openDrained += maxOf(samples, 0) }

    private fun ms(samples: Long): Long = samples * 1000 / rate

    /** Counts only, in ms: for the INFO frames. */
    fun toJson(): JSONObject = JSONObject()
        .put("openDrainedMs", ms(openDrained))
        .put("reads", reads)
        .put("unknown", unknown)
        .put("windows", windows)
        .put("trims", trims)
        .put("trimAskedMs", ms(trimAsked))
        .put("trimmedMs", ms(trimmed))
        .put("maxBacklogMs", ms(maxBacklog.toLong()))

    /** Counts only, in ms: for the downlink stop line. */
    fun line(): String =
        "backlog_guard open_drained_ms=${ms(openDrained)} reads=$reads unknown=$unknown windows=$windows trims=$trims " +
            "trim_asked_ms=${ms(trimAsked)} trimmed_ms=${ms(trimmed)} max_backlog_ms=${ms(maxBacklog.toLong())}"

    companion object {
        const val WINDOW_READS = 50

        /**
         * Reads and discards up to [max] samples, at most 1024 per call of [readNonBlocking] (buffer, count → samples
         * read; 0 or less when nothing more is buffered). Returns how many were discarded.
         */
        fun drain(max: Int, readNonBlocking: (ShortArray, Int) -> Int): Int {
            if (max <= 0) return 0
            val buf = ShortArray(minOf(max, 1024))
            var left = max
            while (left > 0) {
                val n = readNonBlocking(buf, minOf(left, buf.size))
                if (n <= 0) break
                left -= n
            }
            return max - left
        }

        /**
         * The capture backlog in samples from an AudioRecord timestamp: the frames captured by [nowNanos] (the
         * timestamp's [framePosition] plus the time since its [timestampNanos], at [rate]) less the frames read so far
         * ([readSamples]). Negative when the estimate is off; [onRead] ignores that.
         */
        fun backlog(framePosition: Long, timestampNanos: Long, nowNanos: Long, rate: Int, readSamples: Long): Int {
            val captured = framePosition + (nowNanos - timestampNanos) * rate / 1_000_000_000L
            return (captured - readSamples).coerceIn(Int.MIN_VALUE.toLong(), Int.MAX_VALUE.toLong()).toInt()
        }
    }
}
