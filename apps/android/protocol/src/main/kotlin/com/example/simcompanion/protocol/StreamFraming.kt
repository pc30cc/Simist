package com.example.simcompanion.protocol

/*
 * LS1 stream framing for L2CAP CoC channels (FRAMING.md section 5; ADR-0008 PROPOSED).
 * Frame = u32 big-endian length || record, 1 <= length <= limit. Mirrors StreamFraming.swift and the Python reference
 * packages/test-vectors/generator/gen_stream_framing_vectors.py.
 */

/** constants.json `l2cap`. ConstantsTest / StreamFramingVectorTest fail if they drift. */
object L2capConstants {
    const val LENGTH_PREFIX_BYTES: Int = 4
    const val MIN_RECORD_BYTES: Int = 1
    const val MAX_CHANNEL_HANDSHAKE_RECORD_BYTES: Int = 256
    const val CHANNEL_MODE: Int = 3
    const val BINDING_MARKER: String = "L2"
    const val OFFER_ID_BYTES: Int = 16
    const val PROLOGUE_BYTES: Int = 61
    const val MAX_TRACKED_OFFERS: Int = 32
}

/** constants.json `l2cap.stream_errors`, in order. */
enum class StreamFramingError { ZERO_LENGTH, TOO_LONG, TRUNCATED_HEADER, TRUNCATED_RECORD, AFTER_END, FAILED }

class StreamFramingException(val error: StreamFramingError) : IllegalArgumentException("LS1 ${error.name}")

object StreamFraming {
    /** One LS1 frame. Throws [StreamFramingException] for an empty record or one longer than [limit]. */
    fun encode(record: ByteArray, limit: Int): ByteArray {
        if (record.size < L2capConstants.MIN_RECORD_BYTES) throw StreamFramingException(StreamFramingError.ZERO_LENGTH)
        if (record.size > limit) throw StreamFramingException(StreamFramingError.TOO_LONG)
        val n = record.size
        val out = ByteArray(L2capConstants.LENGTH_PREFIX_BYTES + n)
        out[0] = (n ushr 24).toByte()
        out[1] = (n ushr 16).toByte()
        out[2] = (n ushr 8).toByte()
        out[3] = n.toByte()
        record.copyInto(out, L2capConstants.LENGTH_PREFIX_BYTES)
        return out
    }
}

/**
 * Incremental LS1 decoder (FRAMING.md 5.3). Records are delivered synchronously from [feed]; the limit is
 * [handshakeLimit] until [handshakeFinished], then [maxRecordBytes], and it is read when a header completes, so a
 * switch made while a record is delivered applies to the next header in the same chunk. A length is checked before
 * its body is reserved; at most 4 + limit bytes are buffered. The first error ends the decoder (fail-closed).
 * Not thread-safe: the platform adapter feeds it from one thread.
 */
class StreamDeframer(
    private val handshakeLimit: Int = L2capConstants.MAX_CHANNEL_HANDSHAKE_RECORD_BYTES,
    private val maxRecordBytes: Int = ProtocolLimits.MAX_RECORD_BYTES,
) {
    private enum class State { OPEN, ENDED, FAILED }

    private var state = State.OPEN
    private var switched = false
    private val header = ByteArray(L2capConstants.LENGTH_PREFIX_BYTES)
    private var headerFill = 0
    private var body: ByteArray? = null
    private var bodyFill = 0

    /** The limit the next header is checked against. */
    val limit: Int get() = if (switched) maxRecordBytes else handshakeLimit

    /** Bytes held for the record in progress (header + reserved body), for tests of the allocation bound. */
    val bufferedCapacity: Int get() = header.size + (body?.size ?: 0)

    /** The channel handshake finished: later headers are checked against [maxRecordBytes]. */
    fun handshakeFinished() {
        switched = true
    }

    /**
     * Consumes [chunk]; calls [onRecord] for each complete record, in order. Returns null, or the error that ended the
     * decoder (records delivered before it stay delivered).
     */
    fun feed(chunk: ByteArray, onRecord: (ByteArray) -> Unit): StreamFramingError? = feed(chunk, 0, chunk.size, onRecord)

    fun feed(chunk: ByteArray, offset: Int, length: Int, onRecord: (ByteArray) -> Unit): StreamFramingError? {
        require(offset >= 0 && length >= 0 && offset + length <= chunk.size) { "bad chunk range" }
        when (state) {
            State.FAILED -> return fail(StreamFramingError.FAILED)
            State.ENDED -> return fail(StreamFramingError.AFTER_END)
            State.OPEN -> Unit
        }
        var i = offset
        val end = offset + length
        while (i < end) {
            var b = body
            if (b == null) {
                val take = minOf(header.size - headerFill, end - i)
                chunk.copyInto(header, headerFill, i, i + take)
                headerFill += take
                i += take
                if (headerFill < header.size) break
                val n = ((header[0].toLong() and 0xff) shl 24) or ((header[1].toLong() and 0xff) shl 16) or
                    ((header[2].toLong() and 0xff) shl 8) or (header[3].toLong() and 0xff)
                if (n < L2capConstants.MIN_RECORD_BYTES) return fail(StreamFramingError.ZERO_LENGTH)
                if (n > limit) return fail(StreamFramingError.TOO_LONG)
                b = ByteArray(n.toInt())
                body = b
                bodyFill = 0
            } else {
                val take = minOf(b.size - bodyFill, end - i)
                chunk.copyInto(b, bodyFill, i, i + take)
                bodyFill += take
                i += take
            }
            if (bodyFill == b.size) {
                body = null
                bodyFill = 0
                headerFill = 0
                onRecord(b)
                if (state != State.OPEN) return StreamFramingError.FAILED // closed from inside onRecord
            }
        }
        return null
    }

    /** The stream ended. Returns null at a frame boundary, else the error. */
    fun end(): StreamFramingError? {
        return when {
            state == State.FAILED -> fail(StreamFramingError.FAILED)
            state == State.ENDED -> fail(StreamFramingError.AFTER_END)
            body != null -> fail(StreamFramingError.TRUNCATED_RECORD)
            headerFill > 0 -> fail(StreamFramingError.TRUNCATED_HEADER)
            else -> {
                state = State.ENDED
                null
            }
        }
    }

    /** Ends the decoder without an error (the channel closed locally); later input answers FAILED. */
    fun close() {
        state = State.FAILED
        body = null
        headerFill = 0
    }

    private fun fail(e: StreamFramingError): StreamFramingError {
        state = State.FAILED
        body = null
        bodyFill = 0
        headerFill = 0
        return e
    }
}
