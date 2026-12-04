package com.example.simcompanion.protocol

/*
 * The Noise prologue of an L2CAP channel session (LINK.md 5.3; ADR-0008 PROPOSED):
 *   "SimCompanion LK1 Noise v0" || 0x03 || "L2" || control_session_id (16) || offer_id (16) || purpose (1)
 * Mirrors ChannelPrologue.swift and gen_stream_framing_vectors.py.
 */

/** A channel's purpose (constants.json `l2cap.purposes` = proto `L2capPurpose`) and the LF1 channel of its records. */
enum class ChannelPurpose(val wire: Int, val channel: LinkFraming.Channel) {
    BULK(1, LinkFraming.Channel.BULK),
    MEDIA(2, LinkFraming.Channel.MEDIA),
    ;

    companion object {
        fun fromWire(value: Int): ChannelPurpose? = entries.firstOrNull { it.wire == value }
    }
}

/** constants.json `l2cap.prologue_rejections`, in order. */
enum class ChannelPrologueError { BAD_SESSION_ID, BAD_OFFER_ID, UNKNOWN_PURPOSE }

sealed interface ChannelPrologueResult {
    class Built(val prologue: ByteArray) : ChannelPrologueResult
    data class Rejected(val error: ChannelPrologueError) : ChannelPrologueResult
}

object ChannelPrologue {
    private val MARKER = L2capConstants.BINDING_MARKER.toByteArray(Charsets.US_ASCII)

    /** The 61-byte prologue, or the first rule it breaks (lengths, then purpose). */
    fun build(controlSessionId: ByteArray, offerId: ByteArray, purpose: Int): ChannelPrologueResult {
        if (controlSessionId.size != ProtocolLimits.SESSION_ID_BYTES) {
            return ChannelPrologueResult.Rejected(ChannelPrologueError.BAD_SESSION_ID)
        }
        if (offerId.size != L2capConstants.OFFER_ID_BYTES) return ChannelPrologueResult.Rejected(ChannelPrologueError.BAD_OFFER_ID)
        if (ChannelPurpose.fromWire(purpose) == null) return ChannelPrologueResult.Rejected(ChannelPrologueError.UNKNOWN_PURPOSE)
        val p = NoiseLinkAuthenticator.PROLOGUE + byteArrayOf(L2capConstants.CHANNEL_MODE.toByte()) + MARKER +
            controlSessionId + offerId + byteArrayOf(purpose.toByte())
        check(p.size == L2capConstants.PROLOGUE_BYTES)
        return ChannelPrologueResult.Built(p)
    }
}
