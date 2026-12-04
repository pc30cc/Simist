package com.example.simcompanion.protocol

/**
 * The data-plane carrier of bounded LF1 units (packages/protocol/LINK.md section 6).
 *
 * One [UnitTransport.send] call carries one unit: a single GATT write / notification, or one
 * L2CAP CoC segment. The platform implements this once a link is open; it owns no framing or
 * trust logic. [maxUnitBytes] is the effective MTU the peer accepts now — [RecordLink] fragments
 * records to fit it. Flow control (readiness / backpressure) and the connection lifecycle live
 * elsewhere: the lifecycle is [LinkStateMachine]; a real adapter adds backpressure when its
 * platform needs it. The in-memory loopback used for host tests needs neither.
 */
interface UnitTransport {
    val maxUnitBytes: Int

    /** Deliver one bounded unit (<= [maxUnitBytes]) toward the peer, in order. */
    fun send(unit: ByteArray)

    /** Register the handler invoked for each unit arriving from the peer. */
    fun onReceive(handler: (ByteArray) -> Unit)

    /** Release transport resources. */
    fun close()
}

/**
 * Composes LF1 framing with a [UnitTransport]: fragments outgoing records into units sized to the
 * transport's MTU, and reassembles incoming units into whole records. One instance per open link;
 * record sequence numbers are per channel and wrap at 0xFFFF, matching [LinkReassembler].
 *
 * This is pure glue — no clock, no trust, no I/O of its own. It is used only after the link
 * reaches READY (see LINK.md); it does not drive the lifecycle. Not thread-safe: like
 * [LinkReassembler], the connection owner serializes all calls and discards the instance when the
 * link session ends (a new session gets a new RecordLink, so sequence numbers restart at 0).
 */
class RecordLink(
    private val transport: UnitTransport,
    maxRecordBytes: Int = ProtocolLimits.MAX_RECORD_BYTES,
    maxReassemblyBytes: Int = ProtocolLimits.MAX_REASSEMBLY_BYTES_PER_PEER,
    maxConcurrentIncomplete: Int = ProtocolLimits.MAX_CONCURRENT_INCOMPLETE_RECORDS,
) {
    private val reassembler = LinkReassembler(maxRecordBytes, maxReassemblyBytes, maxConcurrentIncomplete)
    private val nextSeq = IntArray(4) // indexed by channel wire value 1..3

    /** A whole record arrived and passed LF1 reassembly. */
    var onRecord: ((LinkFraming.Channel, ByteArray) -> Unit)? = null

    /** An incoming unit violated LF1; the link is now failed and must be torn down. */
    var onError: ((LinkFramingError) -> Unit)? = null

    init {
        transport.onReceive { unit ->
            when (val e = reassembler.accept(unit)) {
                is ReassemblyEvent.Record -> onRecord?.invoke(e.channel, e.bytes)
                is ReassemblyEvent.Pending -> {}
                is ReassemblyEvent.Error -> onError?.invoke(e.code)
            }
        }
    }

    /**
     * Fragment [record] into LF1 units for [channel] and send them in order. Encoding happens
     * before the sequence number advances, so a rejected record (empty or too large; throws
     * [IllegalArgumentException]) sends nothing and does not desynchronize the receiver.
     */
    fun send(channel: LinkFraming.Channel, record: ByteArray) {
        val seq = nextSeq[channel.wire]
        val units = LinkFraming.encode(channel, seq, record, transport.maxUnitBytes)
        nextSeq[channel.wire] = (seq + 1) and 0xFFFF
        for (unit in units) transport.send(unit)
    }
}
