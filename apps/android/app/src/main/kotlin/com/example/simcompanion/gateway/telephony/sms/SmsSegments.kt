// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/app/src/main/java/app/twotell/data/SmsParts.kt
package com.example.simcompanion.gateway.telephony.sms

/**
 * Combines the platform's per-segment callbacks of one multipart send into results for the whole message (spec §17
 * "Multipart": missing, out-of-order and duplicate segments, partial failure). Immutable: every callback returns the
 * next state, which the SMS executor persists in the journal, so the combination survives a process restart between
 * two segment callbacks (the original kept it in memory).
 *
 * Rules kept from the original:
 * - "sent" needs every distinct segment's sent callback; a duplicate or out-of-range segment is ignored.
 * - The first segment error decides a failure; the whole message is never resent automatically.
 * - Only the final segment needs a delivery report (some radio paths request one only for it); an earlier segment's
 *   delivery error is remembered.
 * - A delivery report that arrives before "sent" is held back: it must not complete a send still in progress, and it
 *   cannot hide a send failure.
 */
data class SmsSegments(
    val count: Int,
    val phase: Phase = Phase.SENDING,
    /** Segments whose sent callback arrived, with their error code (null: OK). */
    val sent: Map<Int, Int?> = emptyMap(),
    /** The first send error, in arrival order. */
    val firstSendError: Int? = null,
    /** An error from a non-final segment's delivery report. */
    val earlierDeliveryError: Int? = null,
    /** The final segment's delivery result, held while the send is not yet complete. */
    val receipt: Result? = null,
) {
    enum class Phase { SENDING, SENT, DONE }

    sealed interface Result {
        data object Sent : Result
        data class SendFailed(val error: Int) : Result
        data object Delivered : Result
        data class DeliveryFailed(val error: Int) : Result
    }

    fun onSent(part: Int, partCount: Int, error: Int?): Pair<SmsSegments, List<Result>> {
        if (phase != Phase.SENDING || partCount != count || part !in 0 until count || part in sent) return this to emptyList()
        val next = copy(sent = sent + (part to error), firstSendError = firstSendError ?: error)
        if (next.sent.size < count) return next to emptyList()
        next.firstSendError?.let { return next.copy(phase = Phase.DONE) to listOf(Result.SendFailed(it)) }
        val held = next.receipt ?: return next.copy(phase = Phase.SENT) to listOf(Result.Sent)
        return next.copy(phase = Phase.DONE) to listOf(Result.Sent, held)
    }

    /** [error] null: delivered; non-null: the report says not delivered (a still-pending status is not a report). */
    fun onDelivery(part: Int, partCount: Int, error: Int?): Pair<SmsSegments, List<Result>> {
        if (phase == Phase.DONE || receipt != null || partCount != count || part !in 0 until count) return this to emptyList()
        if (part != count - 1) return copy(earlierDeliveryError = earlierDeliveryError ?: error) to emptyList()
        val result = (error ?: earlierDeliveryError)?.let { Result.DeliveryFailed(it) } ?: Result.Delivered
        if (phase != Phase.SENT) return copy(receipt = result) to emptyList()
        return copy(phase = Phase.DONE, receipt = result) to listOf(result)
    }

    /** Content-free text form for the journal's payload field. */
    fun encode(): String = buildString {
        append("S1;").append(count).append(';').append(phase.name).append(';')
        append(sent.entries.sortedBy { it.key }.joinToString(",") { "${it.key}:${it.value ?: ""}" }).append(';')
        append(firstSendError ?: "").append(';').append(earlierDeliveryError ?: "").append(';')
        append(when (val r = receipt) {
            null -> ""
            Result.Delivered -> "D"
            is Result.DeliveryFailed -> "F${r.error}"
            Result.Sent, is Result.SendFailed -> ""
        })
    }

    companion object {
        fun decode(s: String?): SmsSegments? = runCatching {
            val f = s!!.split(';')
            require(f.size == 7 && f[0] == "S1")
            SmsSegments(
                count = f[1].toInt(),
                phase = Phase.valueOf(f[2]),
                sent = if (f[3].isEmpty()) emptyMap() else f[3].split(',').associate {
                    val (p, e) = it.split(':', limit = 2)
                    p.toInt() to e.takeIf { x -> x.isNotEmpty() }?.toInt()
                },
                firstSendError = f[4].takeIf { it.isNotEmpty() }?.toInt(),
                earlierDeliveryError = f[5].takeIf { it.isNotEmpty() }?.toInt(),
                receipt = when {
                    f[6].isEmpty() -> null
                    f[6] == "D" -> Result.Delivered
                    f[6].startsWith("F") -> Result.DeliveryFailed(f[6].drop(1).toInt())
                    else -> error("bad receipt")
                },
            )
        }.getOrNull()
    }
}
