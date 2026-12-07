package com.example.simcompanion.core.media

/**
 * The sender's bounded, age-limited queue in front of the media channel (FRAMING.md 7.7, `media.send`, PROPOSED).
 * Mirrors Swift's MediaSendQueue.
 *
 * [offer] runs on the audio side (the port's audio thread): it stores the MF1 record with its time and, past
 * [maxQueuedFrames], drops the oldest. [drain] runs on the channel's context (the gateway's link Handler), in order: a
 * record older than [maxAgeMs] is dropped, a record waits while the channel's send backlog is at least
 * [maxBacklogFrames], every other record is handed to `send` (which seals and queues it). A record is never dropped
 * after `send` took it: a sealed record that is lost would break the channel's Noise nonce sequence. A dropped record
 * that carried DISCONTINUITY passes the flag to the next record sent (the MF1 flags byte, ORed before `send`).
 * Thread safe; the clock is injected (monotonic ms). Counts only in [logLine], never payload bytes.
 */
class MediaSendQueue(
    val maxQueuedFrames: Int = MediaConstants.SEND_MAX_QUEUED_FRAMES,
    val maxAgeMs: Long = MediaConstants.SEND_MAX_AGE_MS,
    val maxBacklogFrames: Int = MediaConstants.SEND_MAX_BACKLOG_FRAMES,
) {
    init {
        require(maxQueuedFrames > 0 && maxAgeMs >= 0 && maxBacklogFrames > 0) { "limits must be positive" }
    }

    data class Counts(
        val sent: Long = 0,
        val droppedLate: Long = 0,
        val droppedOverflow: Long = 0,
        /** Drains in which the head record had to wait for the channel's backlog. */
        val waits: Long = 0,
        val carriedDiscontinuity: Long = 0,
        /** Records `send` refused (the channel is closing). */
        val refused: Long = 0,
        val maxBacklogSeen: Int = 0,
    )

    private class Entry(val record: ByteArray, val atMs: Long)

    private val lock = Any()
    private val entries = ArrayDeque<Entry>(maxQueuedFrames + 1)
    private var carry = false
    private var closed = false
    private var counts = Counts()

    /** Queues one MF1 record made at [nowMs]; false after [close]. Past the bound the oldest record is dropped. */
    fun offer(record: ByteArray, nowMs: Long): Boolean = synchronized(lock) {
        if (closed) return false
        if (entries.size >= maxQueuedFrames) {
            val old = entries.removeFirst()
            counts = counts.copy(droppedOverflow = counts.droppedOverflow + 1)
            noteDropped(old.record)
        }
        entries.addLast(Entry(record, nowMs))
        true
    }

    /**
     * On the channel's context: sends what may leave now, in order. [backlog] is read before each record (frames in
     * the channel's own queue, including the one being written); [send] seals and queues one record and returns false
     * when the channel refused it.
     */
    fun drain(nowMs: Long, backlog: () -> Int, send: (ByteArray) -> Boolean) {
        while (true) {
            val b = backlog()
            val record = synchronized(lock) { next(nowMs, b) } ?: return
            val ok = send(record)
            synchronized(lock) {
                counts = if (ok) counts.copy(sent = counts.sent + 1) else counts.copy(refused = counts.refused + 1)
            }
            if (!ok) return
        }
    }

    /** Under the lock: the next record that may leave, after dropping the stale ones; null to stop this drain. */
    private fun next(nowMs: Long, b: Int): ByteArray? {
        if (closed) return null
        if (b > counts.maxBacklogSeen) counts = counts.copy(maxBacklogSeen = b)
        while (entries.isNotEmpty() && nowMs - entries.first().atMs > maxAgeMs) {
            val head = entries.removeFirst()
            counts = counts.copy(droppedLate = counts.droppedLate + 1)
            noteDropped(head.record)
        }
        if (entries.isEmpty()) return null
        if (b >= maxBacklogFrames) {
            counts = counts.copy(waits = counts.waits + 1)
            return null
        }
        var r = entries.removeFirst().record
        if (carry && r.size > 2) {
            r = r.copyOf() // the caller's array stays as it was offered
            r[2] = (r[2].toInt() or MediaConstants.FLAG_DISCONTINUITY).toByte()
            carry = false
            counts = counts.copy(carriedDiscontinuity = counts.carriedDiscontinuity + 1)
        }
        return r
    }

    /** Nothing is queued or sent after this. */
    fun close() = synchronized(lock) {
        closed = true
        entries.clear()
        carry = false
    }

    val queued: Int get() = synchronized(lock) { entries.size }
    val snapshot: Counts get() = synchronized(lock) { counts }

    /** Counts only: never payload bytes. */
    fun logLine(): String {
        val (c, q) = synchronized(lock) { counts to entries.size }
        return "sendq sent=${c.sent} dropped_late=${c.droppedLate} dropped_overflow=${c.droppedOverflow} waits=${c.waits} " +
            "carried_disc=${c.carriedDiscontinuity} refused=${c.refused} max_backlog=${c.maxBacklogSeen} queued=$q"
    }

    /** Under the lock: a dropped record's DISCONTINUITY flag passes to the next record sent (FRAMING.md 7.7 rule 5). */
    private fun noteDropped(record: ByteArray) {
        if (record.size > 2 && (record[2].toInt() and MediaConstants.FLAG_DISCONTINUITY) != 0) carry = true
    }
}
