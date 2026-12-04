package com.example.simcompanion.protocol

import com.example.simcompanion.protocol.v1.Hello

/**
 * NV1 Hello / version negotiation (packages/protocol/NEGOTIATION.md).
 *
 * A pure function of the local offer and the peer's offer: both phones compute the same result
 * from the same two Hello messages. Protocol numbers are unsigned 32-bit values on the wire,
 * modelled as [UInt] so that comparisons are never signed.
 */
data class NegotiationOffer(
    /** Wire value of `PeerRole`: 1 = Android gateway, 2 = iOS companion. */
    val role: Int,
    val minProtocolMajor: UInt,
    val maxProtocolMajor: UInt,
    /** Highest minor implemented of [maxProtocolMajor]. */
    val maxProtocolMinor: UInt,
    /** Largest record this side is willing to receive. */
    val maxRecordBytes: UInt,
) {
    companion object {
        const val ROLE_ANDROID_GATEWAY = 1
        const val ROLE_IOS_COMPANION = 2

        /** The offer of this build (constants.json → protocol). */
        fun currentBuild(role: Int, maxRecordBytes: Int = ProtocolLimits.MAX_RECORD_BYTES) = NegotiationOffer(
            role = role,
            minProtocolMajor = ProtocolVersion.MIN_SUPPORTED_MAJOR.toUInt(),
            maxProtocolMajor = ProtocolVersion.MAJOR.toUInt(),
            maxProtocolMinor = ProtocolVersion.MINOR.toUInt(),
            maxRecordBytes = maxRecordBytes.toUInt(),
        )

        /** The negotiation part of a received Hello. `app_version` never affects the outcome. */
        fun from(hello: Hello) = NegotiationOffer(
            role = hello.roleValue,
            minProtocolMajor = hello.minProtocolMajor.toUInt(),
            maxProtocolMajor = hello.maxProtocolMajor.toUInt(),
            maxProtocolMinor = hello.maxProtocolMinor.toUInt(),
            maxRecordBytes = hello.maxRecordBytes.toUInt(),
        )
    }
}

/** Order and names mirror constants.json → negotiation_rejections. */
enum class NegotiationRejection {
    INVALID_LOCAL_OFFER,
    INVALID_PEER_OFFER,
    ROLE_CONFLICT,

    /** The peer's app must be updated. */
    PEER_TOO_OLD,

    /** This app must be updated. */
    LOCAL_TOO_OLD,
}

sealed interface NegotiationOutcome {
    data class Agreed(
        val major: UInt,
        val minor: UInt,
        /** Largest record this side may send (the peer's receive limit). */
        val sendMaxRecordBytes: UInt,
        /** Largest record this side accepts (its own receive limit). */
        val receiveMaxRecordBytes: UInt,
    ) : NegotiationOutcome

    data class Rejected(val reason: NegotiationRejection) : NegotiationOutcome
}

object VersionNegotiation {
    private val recordBounds =
        ProtocolLimits.MIN_PEER_MAX_RECORD_BYTES.toUInt()..ProtocolLimits.MAX_RECORD_BYTES.toUInt()

    private fun NegotiationOffer.isValid(): Boolean =
        (role == NegotiationOffer.ROLE_ANDROID_GATEWAY || role == NegotiationOffer.ROLE_IOS_COMPANION) &&
            minProtocolMajor >= 1u && minProtocolMajor <= maxProtocolMajor &&
            maxRecordBytes in recordBounds

    /** NEGOTIATION.md §4; the steps are applied in order. */
    fun negotiate(local: NegotiationOffer, peer: NegotiationOffer): NegotiationOutcome {
        if (!local.isValid()) return NegotiationOutcome.Rejected(NegotiationRejection.INVALID_LOCAL_OFFER)
        if (!peer.isValid()) return NegotiationOutcome.Rejected(NegotiationRejection.INVALID_PEER_OFFER)
        if (local.role == peer.role) return NegotiationOutcome.Rejected(NegotiationRejection.ROLE_CONFLICT)
        val lo = maxOf(local.minProtocolMajor, peer.minProtocolMajor)
        val hi = minOf(local.maxProtocolMajor, peer.maxProtocolMajor)
        if (lo > hi) {
            val reason = if (peer.maxProtocolMajor < local.minProtocolMajor) {
                NegotiationRejection.PEER_TOO_OLD
            } else {
                NegotiationRejection.LOCAL_TOO_OLD
            }
            return NegotiationOutcome.Rejected(reason)
        }
        // C1: a side whose highest major is above `hi` implements every minor of `hi`.
        val minor = listOf(local, peer).filter { it.maxProtocolMajor == hi }.minOf { it.maxProtocolMinor }
        return NegotiationOutcome.Agreed(
            major = hi,
            minor = minor,
            sendMaxRecordBytes = peer.maxRecordBytes,
            receiveMaxRecordBytes = local.maxRecordBytes,
        )
    }
}
