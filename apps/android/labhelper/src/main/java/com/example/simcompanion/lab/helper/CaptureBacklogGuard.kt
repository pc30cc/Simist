// Adapted from Tether 1.3.3 (MIT, d1f97d3; same code as 2tell-old b5998b5): android/helper/src/main/java/app/twotell/helper/HelperMain.kt lines 380-382 and 514-539, android/helper/src/main/java/app/twotell/helper/CallAudio.kt lines 149-151 and 155-170
package com.example.simcompanion.lab.helper

import org.json.JSONObject
import kotlin.math.abs

/**
 * The downlink capture's standing-delay guard (audio r2 U5), pure so that it is host-tested; [CaptureReader] gives it
 * the backlog from the AudioRecord's timestamps and does the reads.
 *
 * The smallest backlog over a window of [windowReads] reads (50, one second of 20 ms reads) is delay that never drains:
 * a slow start, a pause. When it is over one frame (20 ms), a drain down to half a frame (10 ms) is asked for. The
 * window's minimum, not the instant value: some capture paths deliver in bursts of 100 ms or more, and right after a
 * burst the backlog is high without any lasting delay, so trimming then would throw away far-end voice. Only audio
 * already buffered is discarded (non-blocking reads, [drain]), since the estimate comes from timestamps and can be
 * wrong; a negative (unknown) estimate is ignored.
 *
 * Measure only unless [trimming] (U5 review round 1): the timestamp gives the frame position at the microphone, so the
 * estimate also counts frames still on their way (HAL, DSP, kernel) that no read can drain. On a path with a fixed
 * input delay over one frame the guard asks for a trim every second, and a trim discards whatever the AudioRecord holds
 * at that moment, which can be far-end speech. So by default it only counts what it would ask for ([trimRequests],
 * [trimAsked]) and never drains; the START config's `trimBacklog: true` ([trimmingFrom]) turns the drain on, so a run
 * with it and a run without it can be compared. [trims] counts only drains that removed something.
 *
 * Not thread safe: one downlink thread owns an instance. Its counts (samples, reported in ms) go into the helper's INFO
 * and its downlink stop line; never audio.
 */
class CaptureBacklogGuard(val rate: Int, val trimming: Boolean = false, val windowReads: Int = WINDOW_READS) {
    init {
        require(rate > 0 && windowReads > 0) { "rate and window must be positive" }
    }

    /** One frame (20 ms) and half a frame (10 ms) in samples. */
    val frameSamples = rate / 50
    val halfFrameSamples = rate / 100

    private var windowMin = Int.MAX_VALUE
    private var inWindow = 0

    var reads = 0L; private set
    /** Reads without a usable backlog estimate (no timestamp, a stale or implausible one, a negative estimate). */
    var unknown = 0L; private set
    var windows = 0L; private set
    /** Windows whose minimum was over one frame: a trim was (or, measuring only, would have been) asked for. */
    var trimRequests = 0L; private set
    var trimAsked = 0L; private set
    /** Drains that removed something (trimming only). */
    var trims = 0L; private set
    var trimmed = 0L; private set
    var maxBacklog = 0; private set
    /** Stale capture drained when the capture opened (up to [openDrainMax]). */
    var openDrained = 0L; private set

    /** At most this much is drained when the capture opens: one second. */
    val openDrainMax: Int get() = rate

    /**
     * One read's backlog estimate in samples (negative: unknown). Returns how many samples to drain now with
     * non-blocking reads (0: none, and always 0 when measuring only); report what was drained with [noteTrimmed].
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
        trimRequests++
        trimAsked += ask
        return if (trimming) ask else 0 // measure only: count it, drain nothing
    }

    fun noteTrimmed(samples: Int) {
        if (samples <= 0) return // nothing was buffered: no trim
        trims++
        trimmed += samples
    }

    fun noteOpenDrained(samples: Int) { openDrained += maxOf(samples, 0) }

    private fun ms(samples: Long): Long = samples * 1000 / rate

    /** Counts only, in ms; `trimming` is 1 when drains were on, 0 when measuring only: for the INFO frames. */
    fun toJson(): JSONObject = JSONObject()
        .put("trimming", if (trimming) 1 else 0)
        .put("openDrainedMs", ms(openDrained))
        .put("reads", reads)
        .put("unknown", unknown)
        .put("windows", windows)
        .put("trimRequests", trimRequests)
        .put("trimAskedMs", ms(trimAsked))
        .put("trims", trims)
        .put("trimmedMs", ms(trimmed))
        .put("maxBacklogMs", ms(maxBacklog.toLong()))

    /** Counts only, in ms: for the downlink stop line (the keys of [toJson], snake case). */
    fun line(): String =
        "backlog_guard trimming=${if (trimming) 1 else 0} open_drained_ms=${ms(openDrained)} reads=$reads " +
            "unknown=$unknown windows=$windows trim_requests=$trimRequests trim_asked_ms=${ms(trimAsked)} trims=$trims " +
            "trimmed_ms=${ms(trimmed)} max_backlog_ms=${ms(maxBacklog.toLong())}"

    companion object {
        const val WINDOW_READS = 50
        /** No usable backlog estimate. */
        const val UNKNOWN = -1
        /** A timestamp further than this from now, either way, is stale or wrong. */
        const val MAX_TIMESTAMP_AGE_NANOS = 1_000_000_000L
        /** An estimate above this many AudioRecord buffers cannot be buffered audio. */
        const val MAX_BUFFERS = 2
        /** The START config key that turns the drain on (default: measure only). */
        const val START_KEY_TRIM = "trimBacklog"

        /** Whether a START config asks for trimming: only an explicit `trimBacklog: true`. */
        fun trimmingFrom(cfg: JSONObject): Boolean = cfg.optBoolean(START_KEY_TRIM, false)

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
         * ([readSamples]). Negative when the estimate is off; [onRead] ignores that. [UNKNOWN] for a timestamp that is
         * zero or negative, more than a second from now ([MAX_TIMESTAMP_AGE_NANOS]), or that gives an estimate above
         * [MAX_BUFFERS] times the AudioRecord's buffer ([bufferFrames]; not checked when 0 or less). No overflow for
         * any input.
         */
        fun backlog(framePosition: Long, timestampNanos: Long, nowNanos: Long, rate: Int, readSamples: Long, bufferFrames: Int): Int {
            if (rate <= 0 || framePosition < 0 || readSamples < 0 || timestampNanos <= 0 || nowNanos <= 0) return UNKNOWN
            // Both positive, so the difference cannot overflow.
            val age = nowNanos - timestampNanos
            if (abs(age) > MAX_TIMESTAMP_AGE_NANOS) return UNKNOWN // stale, or from the future
            // |age| is at most 1e9 and rate at most Int.MAX_VALUE: the product stays below Long.MAX_VALUE.
            val since = age * rate / 1_000_000_000L
            // Both non-negative, so the difference cannot overflow; beyond the Int range it is no buffered audio.
            val unread = framePosition - readSamples
            if (unread > Int.MAX_VALUE || unread < Int.MIN_VALUE) return UNKNOWN
            val estimate = unread + since
            if (bufferFrames > 0 && estimate > MAX_BUFFERS.toLong() * bufferFrames) return UNKNOWN
            return estimate.coerceIn(Int.MIN_VALUE.toLong(), Int.MAX_VALUE.toLong()).toInt()
        }
    }
}

/**
 * The downlink capture over an AudioRecord's calls, which [CallAudio] passes in (audio r2 U5; pure, so that it is
 * host-tested): [readBlocking] (buffer → samples read), [readNonBlocking] (buffer, count → samples read), [timestamp]
 * (fills the frame position and its monotonic time; false when there is none) and [nanoTime]. Every sample read, by a
 * blocking read or by a drain, counts in [readSamples], so a drain lowers the next backlog estimate by what it
 * discarded.
 */
class CaptureReader(
    override val name: String,
    private val rate: Int,
    private val bufferFrames: Int,
    private val readBlocking: (ShortArray) -> Int,
    private val readNonBlocking: (ShortArray, Int) -> Int,
    private val timestamp: (LongArray) -> Boolean,
    private val nanoTime: () -> Long = System::nanoTime,
    private val onStop: () -> Unit = {},
) : CallAudio.Capture {
    /** Every sample read so far, blocking or drained: the backlog is what was captured beyond it. */
    var readSamples = 0L
        private set
    private val ts = LongArray(2)

    override fun read(buf: ShortArray): Int = readBlocking(buf).also { if (it > 0) readSamples += it }

    override fun backlogFrames(): Int {
        if (!timestamp(ts)) return CaptureBacklogGuard.UNKNOWN
        return CaptureBacklogGuard.backlog(ts[0], ts[1], nanoTime(), rate, readSamples, bufferFrames)
    }

    override fun drain(max: Int): Int =
        CaptureBacklogGuard.drain(max) { b, n -> readNonBlocking(b, n).also { if (it > 0) readSamples += it } }

    override fun stop() = onStop()
}
