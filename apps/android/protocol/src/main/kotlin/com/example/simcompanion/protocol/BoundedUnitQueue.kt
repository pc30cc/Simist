package com.example.simcompanion.protocol

/**
 * Readiness / backpressure for device transports (packages/protocol/LINK.md section 5).
 *
 * A FIFO of outgoing LF1 units with hard limits on count and bytes. A platform adapter enqueues
 * units from [RecordLink] and drains them only when its link is ready (GATT server: after the
 * previous notification was sent). When a limit would be exceeded, [offer] throws
 * [TransportOverflowException] and enqueues nothing, so memory stays bounded and the caller fails
 * the link instead of buffering without limit. Pure and deterministic; not thread-safe (the
 * connection owner serializes calls). Mirrors the Swift `BoundedUnitQueue`.
 */
class BoundedUnitQueue(val maxUnits: Int, val maxBytes: Int) {
    init {
        require(maxUnits > 0 && maxBytes > 0) { "limits must be positive" }
    }

    private val units = ArrayDeque<ByteArray>()

    var queuedBytes: Int = 0
        private set

    val size: Int get() = units.size
    val isEmpty: Boolean get() = units.isEmpty()

    /** Append [unit], or throw without changing the queue if a limit would be exceeded. */
    fun offer(unit: ByteArray) {
        if (units.size + 1 > maxUnits) throw TransportOverflowException("more than $maxUnits queued units")
        if (queuedBytes + unit.size > maxBytes) throw TransportOverflowException("more than $maxBytes queued bytes")
        units.addLast(unit)
        queuedBytes += unit.size
    }

    /** The oldest unit, without removing it (an adapter retries it if the platform was busy). */
    fun peek(): ByteArray? = units.firstOrNull()

    /** Remove and return the oldest unit. */
    fun poll(): ByteArray? {
        val unit = units.removeFirstOrNull() ?: return null
        queuedBytes -= unit.size
        return unit
    }

    fun clear() {
        units.clear()
        queuedBytes = 0
    }
}

/** A device transport's bounded send queue is full; the link must be failed, not grown. */
class TransportOverflowException(message: String) : IllegalStateException(message)
