package com.example.simcompanion.core.media

import java.util.TreeMap

/** `media.jitter` (PROPOSED defaults; counts are 20 ms frames, pulls are playout ticks). */
data class JitterConfig(
    val initialTargetFrames: Int = 3,
    val minTargetFrames: Int = 2,
    val maxTargetFrames: Int = 10,
    val capacityFrames: Int = 50,
    val maxConcealFrames: Int = 5,
    val driftSlackFrames: Int = 2,
    val driftWindowPulls: Int = 50,
    val shrinkAfterPulls: Int = 500,
) {
    init {
        require(minTargetFrames in 1..initialTargetFrames && initialTargetFrames <= maxTargetFrames)
        require(maxTargetFrames < capacityFrames && maxConcealFrames >= 1 && driftWindowPulls >= 1 && shrinkAfterPulls >= 1)
    }
}

/** `media.push_results`. */
enum class PushResult { ACCEPTED, RESET, LATE, DUPLICATE }

/** `media.pull_actions`. */
enum class PullAction { BUFFERING, PLAY, FEC, PLC, STRETCH }

/**
 * What to play for one 20 ms tick. PLAY: decode [frame]. FEC: rebuild [sequence] from [frame]'s in-band FEC (frame is
 * the next one, which stays queued). PLC / STRETCH: the decoder's loss concealment. BUFFERING: silence.
 */
data class PullDecision<T>(val action: PullAction, val sequence: Int? = null, val frame: T? = null)

/** Counters of a jitter buffer: numbers only, safe to log. */
data class JitterStats(
    val received: Long, val accepted: Long, val late: Long, val duplicate: Long, val overflow: Long, val resets: Long,
    val played: Long, val fec: Long, val plc: Long, val lost: Long, val skipped: Long, val driftDrops: Long,
    val stretched: Long, val underruns: Long, val buffering: Long, val depth: Int, val target: Int, val started: Boolean,
    val jitterQ4: Long,
) {
    /** Frames not played in time, as a percentage of frames due (played + lost). */
    val lossPercent: Double get() = if (played + lost == 0L) 0.0 else 100.0 * lost / (played + lost)
    val latePercent: Double get() = if (received == 0L) 0.0 else 100.0 * late / received
    /** RFC 3550 interarrival jitter in milliseconds (48 kHz ticks × 16 → ms). */
    val jitterMs: Double get() = jitterQ4 / 16.0 / (MediaConstants.TIMESTAMP_HZ / 1000)

    fun logLine(): String = "recv=$received played=$played fec=$fec plc=$plc lost=$lost (${"%.1f".format(lossPercent)}%) " +
        "late=$late (${"%.1f".format(latePercent)}%) dup=$duplicate ovf=$overflow drift_drop=$driftDrops stretch=$stretched " +
        "underruns=$underruns resets=$resets depth=$depth target=$target jitter_ms=${"%.1f".format(jitterMs)}"
}

/**
 * The receiver's jitter buffer (FRAMING.md 7.5). Not thread safe: the owner serialises push and pull. Deterministic:
 * the clock is the `nowMs` argument (monotonic milliseconds, injected), nothing else is read. Generic over the frame
 * payload so the vectors can use tags.
 */
class JitterBuffer<T : Any>(private val config: JitterConfig = JitterConfig()) {
    private val buf = TreeMap<Long, T>()
    private var started = false
    private var next: Long? = null
    private var highest: Long? = null
    private var concealRun = 0
    private var overDepthRun = 0
    private var underDepthRun = 0
    private var cleanPulls = 0
    private var prevArrivalMs = 0L
    private var prevTs = 0L
    private var hasPrevArrival = false
    private var jitterQ4 = 0L
    var target = config.initialTargetFrames
        private set

    private var received = 0L; private var accepted = 0L; private var late = 0L; private var duplicate = 0L
    private var overflow = 0L; private var resets = 0L; private var played = 0L; private var fec = 0L; private var plc = 0L
    private var lost = 0L; private var skipped = 0L; private var driftDrops = 0L; private var stretched = 0L
    private var underruns = 0L; private var buffering = 0L

    val depth: Int get() = buf.size

    fun stats() = JitterStats(
        received, accepted, late, duplicate, overflow, resets, played, fec, plc, lost, skipped, driftDrops, stretched,
        underruns, buffering, buf.size, target, started, jitterQ4,
    )

    private fun unwrap(seq: Int): Long {
        val h = highest ?: return seq.toLong()
        var delta = (seq - (h and 0xFFFFL).toInt()) and 0xFFFF
        if (delta >= 0x8000) delta -= 0x10000
        return h + delta
    }

    private fun forget() {
        buf.clear(); started = false; next = null; highest = null
        concealRun = 0; overDepthRun = 0; underDepthRun = 0; cleanPulls = 0; hasPrevArrival = false
    }

    private fun noteArrival(ts: Long, nowMs: Long) {
        if (hasPrevArrival) {
            var tsDelta = (ts - prevTs) and 0xFFFF_FFFFL
            if (tsDelta >= 0x8000_0000L) tsDelta -= 0x1_0000_0000L
            val d = Math.abs((nowMs - prevArrivalMs) * (MediaConstants.TIMESTAMP_HZ / 1000) - tsDelta)
            jitterQ4 += d - ((jitterQ4 + 8) shr 4)
        }
        prevArrivalMs = nowMs; prevTs = ts; hasPrevArrival = true
    }

    /** One valid MF1 frame of the expected stream ([sequence] 0..65535, [timestamp] 0..2^32-1). */
    fun push(sequence: Int, timestamp: Long, flags: Int, frame: T, nowMs: Long): PushResult {
        received++
        var result = PushResult.ACCEPTED
        if (flags and MediaConstants.FLAG_DISCONTINUITY != 0 && highest != null) {
            forget(); resets++; result = PushResult.RESET
        }
        val ext = unwrap(sequence)
        val n = next
        if (n != null && ext < n) {
            late++
            target = minOf(config.maxTargetFrames, target + 1)
            cleanPulls = 0
            noteArrival(timestamp, nowMs)
            return PushResult.LATE
        }
        if (buf.containsKey(ext)) {
            duplicate++
            return PushResult.DUPLICATE
        }
        if (n != null && ext >= n + config.capacityFrames) {
            forget(); resets++; result = PushResult.RESET
        }
        noteArrival(timestamp, nowMs)
        buf[ext] = frame
        highest = highest?.let { maxOf(it, ext) } ?: ext
        accepted++
        if (buf.size > config.capacityFrames) {
            buf.pollFirstEntry()
            overflow++
        }
        return result
    }

    /** One playout tick (20 ms). */
    fun pull(@Suppress("UNUSED_PARAMETER") nowMs: Long): PullDecision<T> {
        if (!started) {
            if (buf.isNotEmpty() && buf.size >= target) {
                started = true
                next = buf.firstKey()
                concealRun = 0; overDepthRun = 0; underDepthRun = 0
            } else {
                buffering++
                return PullDecision(PullAction.BUFFERING)
            }
        }
        var n = next!!
        val depth = buf.size
        overDepthRun = if (depth > target + config.driftSlackFrames) overDepthRun + 1 else 0
        underDepthRun = if (depth < target) underDepthRun + 1 else 0
        if (overDepthRun >= config.driftWindowPulls) {
            overDepthRun = 0
            buf.remove(n)
            driftDrops++
            n += 1
        } else if (underDepthRun >= config.driftWindowPulls && concealRun == 0) {
            underDepthRun = 0
            stretched++
            next = n
            return PullDecision(PullAction.STRETCH, (n and 0xFFFFL).toInt())
        }
        if (!buf.containsKey(n) && !buf.containsKey(n + 1) && concealRun >= config.maxConcealFrames) {
            if (buf.isEmpty()) {
                // Underrun: the concealed frames may still come (a paused sender); give their numbers back.
                next = n - concealRun
                started = false
                underruns++
                target = minOf(config.maxTargetFrames, target + 1)
                concealRun = 0
                cleanPulls = 0
                buffering++
                return PullDecision(PullAction.BUFFERING)
            }
            val first = buf.firstKey()
            skipped += first - n
            lost += first - n
            n = first
        }
        val seq = n
        val frame = buf.remove(seq)
        if (frame != null) {
            next = n + 1
            concealRun = 0
            played++
            cleanPulls++
            if (cleanPulls >= config.shrinkAfterPulls) {
                cleanPulls = 0
                if (target > config.minTargetFrames) target--
            }
            return PullDecision(PullAction.PLAY, (seq and 0xFFFFL).toInt(), frame)
        }
        next = n + 1
        lost++
        cleanPulls = 0
        val following = buf[seq + 1]
        if (following != null) {
            fec++
            return PullDecision(PullAction.FEC, (seq and 0xFFFFL).toInt(), following)
        }
        concealRun++
        plc++
        return PullDecision(PullAction.PLC, (seq and 0xFFFFL).toInt())
    }

    /** Forgets everything (end of a call); counters stay for the final log line. */
    fun clear() = forget()
}
