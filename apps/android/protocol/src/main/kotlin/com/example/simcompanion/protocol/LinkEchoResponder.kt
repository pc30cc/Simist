package com.example.simcompanion.protocol

/**
 * The peer side of the LT1 link probe (packages/protocol/LINK.md section 8): echoes every record
 * back unchanged on the channel it arrived on.
 *
 * DIAGNOSTICS ONLY. It runs over a link without the ADR-0005 handshake, carries only the prober's
 * synthetic bytes, interprets nothing, and must never be enabled in a store build. It counts what
 * it echoed so the gateway's test screen can show progress. Not thread-safe; call from the
 * connection owner's thread.
 */
class LinkEchoResponder(private val link: RecordLink) {
    var recordsEchoed: Long = 0
        private set
    var bytesEchoed: Long = 0
        private set

    /** The last LF1 error or send failure; once set, the link must be torn down. */
    var failure: String? = null
        private set

    var onEchoed: ((LinkFraming.Channel, Int) -> Unit)? = null
    var onFailure: ((String) -> Unit)? = null

    init {
        link.onRecord = { channel, bytes -> echo(channel, bytes) }
        link.onError = { code -> fail("LF1 ${code.name}") }
    }

    private fun echo(channel: LinkFraming.Channel, bytes: ByteArray) {
        if (failure != null) return
        try {
            link.send(channel, bytes)
        } catch (e: TransportOverflowException) {
            return fail("overflow: ${e.message}")
        } catch (e: IllegalArgumentException) {
            return fail("send rejected: ${e.message}")
        }
        recordsEchoed++
        bytesEchoed += bytes.size
        onEchoed?.invoke(channel, bytes.size)
    }

    private fun fail(reason: String) {
        if (failure != null) return
        failure = reason
        onFailure?.invoke(reason)
    }
}
