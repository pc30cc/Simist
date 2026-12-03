package com.example.simcompanion.protocol

/**
 * LF1 link framing — see packages/protocol/FRAMING.md (normative).
 *
 * Splits an opaque (already protected) record into bounded link units and reassembles them
 * with fail-closed, budget-limited state. Bytes handled here are untrusted; nothing in this
 * file may trigger any side effect beyond bounded buffering.
 */
object LinkFraming {
    const val VERSION: Int = 1
    const val FIRST_HEADER_BYTES: Int = 10
    const val CONTINUATION_HEADER_BYTES: Int = 6
    const val MIN_UNIT_BYTES: Int = 11
    const val FLAG_FIRST: Int = 0x1
    const val FLAG_LAST: Int = 0x2
    const val RESERVED_FLAG_MASK: Int = 0xC
    const val MAX_FRAGMENT_INDEX: Int = 0xFFFF

    /** Valid LF1 channel bytes. Values mirror proto `Channel` enum numbers. */
    enum class Channel(val wire: Int) {
        CONTROL(1), BULK(2), MEDIA(3);

        companion object {
            fun fromWire(value: Int): Channel? = entries.firstOrNull { it.wire == value }
        }
    }

    /**
     * Encodes [record] into link units no larger than [maxUnitSize].
     * @throws IllegalArgumentException for caller errors (these are local bugs, not peer input).
     */
    fun encode(
        channel: Channel,
        recordSeq: Int,
        record: ByteArray,
        maxUnitSize: Int,
        maxRecordBytes: Int = ProtocolLimits.MAX_RECORD_BYTES,
    ): List<ByteArray> {
        require(recordSeq in 0..0xFFFF) { "recordSeq out of range" }
        require(maxUnitSize >= MIN_UNIT_BYTES) { "maxUnitSize below $MIN_UNIT_BYTES" }
        require(record.isNotEmpty() && record.size <= maxRecordBytes) { "record length out of range" }

        val units = ArrayList<ByteArray>()
        var pos = 0
        var index = 0
        while (pos < record.size) {
            val first = index == 0
            val header = if (first) FIRST_HEADER_BYTES else CONTINUATION_HEADER_BYTES
            val take = minOf(maxUnitSize - header, record.size - pos)
            require(index <= MAX_FRAGMENT_INDEX) { "record needs more than ${MAX_FRAGMENT_INDEX + 1} units" }
            val last = pos + take == record.size
            val flags = (if (first) FLAG_FIRST else 0) or (if (last) FLAG_LAST else 0)
            val unit = ByteArray(header + take)
            unit[0] = ((VERSION shl 4) or flags).toByte()
            unit[1] = channel.wire.toByte()
            putU16(unit, 2, recordSeq)
            putU16(unit, 4, index)
            if (first) putU32(unit, 6, record.size.toLong())
            System.arraycopy(record, pos, unit, header, take)
            units += unit
            pos += take
            index++
        }
        return units
    }

    private fun putU16(b: ByteArray, off: Int, v: Int) {
        b[off] = (v ushr 8).toByte()
        b[off + 1] = v.toByte()
    }

    private fun putU32(b: ByteArray, off: Int, v: Long) {
        b[off] = (v ushr 24).toByte()
        b[off + 1] = (v ushr 16).toByte()
        b[off + 2] = (v ushr 8).toByte()
        b[off + 3] = v.toByte()
    }

    internal fun u16(b: ByteArray, off: Int): Int =
        ((b[off].toInt() and 0xFF) shl 8) or (b[off + 1].toInt() and 0xFF)

    /** Unsigned 32-bit read returned as Long so 0xFFFFFFFF is not misread as -1. */
    internal fun u32(b: ByteArray, off: Int): Long =
        ((b[off].toLong() and 0xFF) shl 24) or ((b[off + 1].toLong() and 0xFF) shl 16) or
            ((b[off + 2].toLong() and 0xFF) shl 8) or (b[off + 3].toLong() and 0xFF)
}

enum class LinkFramingError {
    TRUNCATED_HEADER,
    UNSUPPORTED_VERSION,
    RESERVED_FLAGS,
    UNKNOWN_CHANNEL,
    BAD_FRAGMENT_INDEX,
    EMPTY_RECORD,
    RECORD_TOO_LARGE,
    EMPTY_FRAGMENT,
    LENGTH_OVERFLOW,
    LENGTH_MISMATCH,
    ORPHAN_CONTINUATION,
    UNEXPECTED_RECORD_SEQ,
    INTERLEAVED_FIRST,
    TOO_MANY_INCOMPLETE,
    REASSEMBLY_BUDGET,
    FAILED,
}

sealed interface ReassemblyEvent {
    data class Record(val channel: LinkFraming.Channel, val recordSeq: Int, val bytes: ByteArray) : ReassemblyEvent {
        override fun equals(other: Any?): Boolean =
            other is Record && other.channel == channel && other.recordSeq == recordSeq && other.bytes.contentEquals(bytes)

        override fun hashCode(): Int = (channel.hashCode() * 31 + recordSeq) * 31 + bytes.contentHashCode()
    }

    data object Pending : ReassemblyEvent

    data class Error(val code: LinkFramingError) : ReassemblyEvent
}

/**
 * Fail-closed LF1 receiver for ONE link session. Not thread-safe: the connection owner
 * serializes calls. Discard the instance when the link session ends.
 */
class LinkReassembler(
    private val maxRecordBytes: Int = ProtocolLimits.MAX_RECORD_BYTES,
    private val maxReassemblyBytes: Int = ProtocolLimits.MAX_REASSEMBLY_BYTES_PER_PEER,
    private val maxConcurrentIncomplete: Int = ProtocolLimits.MAX_CONCURRENT_INCOMPLETE_RECORDS,
) {
    private class Partial(val seq: Int, val length: Int, var lastIndex: Int, val buffer: ByteArray, var filled: Int)

    private val expectedSeq = IntArray(4) // indexed by channel wire value 1..3
    private val partials = HashMap<LinkFraming.Channel, Partial>()
    private var reservedBytes = 0

    var failed: Boolean = false
        private set

    val incompleteCount: Int get() = partials.size
    val reservedByteCount: Int get() = reservedBytes

    private class Fail(val code: LinkFramingError) : Exception(null, null, false, false)

    fun accept(unit: ByteArray): ReassemblyEvent =
        try {
            acceptOrThrow(unit)
        } catch (f: Fail) {
            failed = true
            partials.clear()
            reservedBytes = 0
            ReassemblyEvent.Error(f.code)
        }

    private fun fail(code: LinkFramingError): Nothing = throw Fail(code)

    private fun acceptOrThrow(u: ByteArray): ReassemblyEvent {
        if (failed) fail(LinkFramingError.FAILED)
        if (u.size < LinkFraming.CONTINUATION_HEADER_BYTES) fail(LinkFramingError.TRUNCATED_HEADER)
        val vf = u[0].toInt() and 0xFF
        if (vf ushr 4 != LinkFraming.VERSION) fail(LinkFramingError.UNSUPPORTED_VERSION)
        val flags = vf and 0x0F
        if (flags and LinkFraming.RESERVED_FLAG_MASK != 0) fail(LinkFramingError.RESERVED_FLAGS)
        val channel = LinkFraming.Channel.fromWire(u[1].toInt() and 0xFF) ?: fail(LinkFramingError.UNKNOWN_CHANNEL)
        val seq = LinkFraming.u16(u, 2)
        val index = LinkFraming.u16(u, 4)
        val first = flags and LinkFraming.FLAG_FIRST != 0
        val last = flags and LinkFraming.FLAG_LAST != 0

        if (first) {
            if (u.size < LinkFraming.FIRST_HEADER_BYTES) fail(LinkFramingError.TRUNCATED_HEADER)
            if (index != 0) fail(LinkFramingError.BAD_FRAGMENT_INDEX)
            if (partials.containsKey(channel)) fail(LinkFramingError.INTERLEAVED_FIRST)
            if (seq != expectedSeq[channel.wire]) fail(LinkFramingError.UNEXPECTED_RECORD_SEQ)
            val declared = LinkFraming.u32(u, 6)
            if (declared == 0L) fail(LinkFramingError.EMPTY_RECORD)
            if (declared > maxRecordBytes) fail(LinkFramingError.RECORD_TOO_LARGE)
            val length = declared.toInt()
            val dataLen = u.size - LinkFraming.FIRST_HEADER_BYTES
            if (dataLen == 0) fail(LinkFramingError.EMPTY_FRAGMENT)
            if (dataLen > length) fail(LinkFramingError.LENGTH_OVERFLOW)
            if (!last) {
                if (partials.size >= maxConcurrentIncomplete) fail(LinkFramingError.TOO_MANY_INCOMPLETE)
                if (reservedBytes.toLong() + length > maxReassemblyBytes) fail(LinkFramingError.REASSEMBLY_BUDGET)
            }
            if (last != (dataLen == length)) fail(LinkFramingError.LENGTH_MISMATCH)
            if (last) {
                expectedSeq[channel.wire] = (seq + 1) and 0xFFFF
                return ReassemblyEvent.Record(channel, seq, u.copyOfRange(LinkFraming.FIRST_HEADER_BYTES, u.size))
            }
            // Allocation is bounded by maxRecordBytes and the reassembly budget checked above.
            val buffer = ByteArray(length)
            System.arraycopy(u, LinkFraming.FIRST_HEADER_BYTES, buffer, 0, dataLen)
            partials[channel] = Partial(seq, length, 0, buffer, dataLen)
            reservedBytes += length
            return ReassemblyEvent.Pending
        }

        val p = partials[channel] ?: fail(LinkFramingError.ORPHAN_CONTINUATION)
        if (seq != p.seq) fail(LinkFramingError.UNEXPECTED_RECORD_SEQ)
        if (index != p.lastIndex + 1) fail(LinkFramingError.BAD_FRAGMENT_INDEX)
        val dataLen = u.size - LinkFraming.CONTINUATION_HEADER_BYTES
        if (dataLen == 0) fail(LinkFramingError.EMPTY_FRAGMENT)
        if (p.filled + dataLen > p.length) fail(LinkFramingError.LENGTH_OVERFLOW)
        System.arraycopy(u, LinkFraming.CONTINUATION_HEADER_BYTES, p.buffer, p.filled, dataLen)
        p.filled += dataLen
        p.lastIndex = index
        val complete = p.filled == p.length
        if (last != complete) fail(LinkFramingError.LENGTH_MISMATCH)
        if (!last) return ReassemblyEvent.Pending
        partials.remove(channel)
        reservedBytes -= p.length
        expectedSeq[channel.wire] = (seq + 1) and 0xFFFF
        return ReassemblyEvent.Record(channel, seq, p.buffer)
    }
}
