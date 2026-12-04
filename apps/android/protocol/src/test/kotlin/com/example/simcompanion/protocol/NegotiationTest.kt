package com.example.simcompanion.protocol

import com.example.simcompanion.protocol.v1.Hello
import com.example.simcompanion.protocol.v1.PeerRole
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.DynamicTest
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.TestFactory
import java.io.File
import kotlin.random.Random

/** NV1 golden vectors (Python reference) and properties from NEGOTIATION.md §5. */
class NegotiationTest {
    private val root = Json.parseToJsonElement(
        File(System.getProperty("simcompanion.vectorsRoot"), "negotiation/negotiation-v1.json").readText(),
    ).jsonObject

    private fun JsonObject.u(k: String): UInt = this[k]!!.jsonPrimitive.long.toUInt()

    private fun offer(o: JsonObject) = NegotiationOffer(
        role = o["role"]!!.jsonPrimitive.long.toInt(),
        minProtocolMajor = o.u("min_protocol_major"),
        maxProtocolMajor = o.u("max_protocol_major"),
        maxProtocolMinor = o.u("max_protocol_minor"),
        maxRecordBytes = o.u("max_record_bytes"),
    )

    private fun expected(e: JsonObject): NegotiationOutcome = when (e["result"]!!.jsonPrimitive.content) {
        "AGREED" -> NegotiationOutcome.Agreed(
            e.u("major"), e.u("minor"), e.u("send_max_record_bytes"), e.u("receive_max_record_bytes"),
        )
        "REJECTED" -> NegotiationOutcome.Rejected(NegotiationRejection.valueOf(e["reason"]!!.jsonPrimitive.content))
        else -> error("unknown result $e")
    }

    @TestFactory
    fun vectors(): List<DynamicTest> {
        val cases = root["cases"]!!.jsonArray.map { it.jsonObject }
        assertTrue(cases.size >= 25, "expected the full vector set")
        return cases.map { c ->
            DynamicTest.dynamicTest(c["id"]!!.jsonPrimitive.content) {
                val local = offer(c["local"]!!.jsonObject)
                val peer = offer(c["peer"]!!.jsonObject)
                assertEquals(expected(c["expect"]!!.jsonObject), VersionNegotiation.negotiate(local, peer))
                assertEquals(expected(c["expect_swapped"]!!.jsonObject), VersionNegotiation.negotiate(peer, local))
            }
        }
    }

    @Test
    fun everyRejectionHasAVector() {
        val seen = root["cases"]!!.jsonArray.flatMap { c ->
            listOf("expect", "expect_swapped").mapNotNull { c.jsonObject[it]!!.jsonObject["reason"]?.jsonPrimitive?.content }
        }.toSet()
        assertEquals(NegotiationRejection.entries.map { it.name }.toSet(), seen)
    }

    @Test
    fun currentBuildPairAgreesOnTheBuildVersion() {
        val out = VersionNegotiation.negotiate(
            NegotiationOffer.currentBuild(NegotiationOffer.ROLE_ANDROID_GATEWAY),
            NegotiationOffer.currentBuild(NegotiationOffer.ROLE_IOS_COMPANION, ProtocolLimits.MIN_PEER_MAX_RECORD_BYTES),
        )
        assertEquals(
            NegotiationOutcome.Agreed(
                ProtocolVersion.MAJOR.toUInt(), ProtocolVersion.MINOR.toUInt(),
                ProtocolLimits.MIN_PEER_MAX_RECORD_BYTES.toUInt(), ProtocolLimits.MAX_RECORD_BYTES.toUInt(),
            ),
            out,
        )
    }

    @Test
    fun offerFromHelloReadsUnsignedValues() {
        // 0xFFFFFFFF is -1 as a Java int; it must stay 4294967295.
        val hello = Hello.newBuilder()
            .setRole(PeerRole.PEER_ROLE_IOS_COMPANION)
            .setMinProtocolMajor(1).setMaxProtocolMajor(-1).setMaxProtocolMinor(-1)
            .setAppVersion("ignored").setMaxRecordBytes(ProtocolLimits.MAX_RECORD_BYTES)
            .build()
        assertEquals(
            NegotiationOffer(2, 1u, UInt.MAX_VALUE, UInt.MAX_VALUE, ProtocolLimits.MAX_RECORD_BYTES.toUInt()),
            NegotiationOffer.from(hello),
        )
    }

    /** Random offers biased to small majors and to the record bounds, so overlaps and edges occur. */
    private fun randomOffer(r: Random): NegotiationOffer {
        fun major() = when (r.nextInt(10)) {
            0 -> 0u
            1 -> UInt.MAX_VALUE
            else -> r.nextInt(1, 5).toUInt()
        }
        val a = major()
        val b = if (r.nextInt(8) == 0) major() else a + r.nextInt(0, 3).toUInt()
        val rec = when (r.nextInt(6)) {
            0 -> ProtocolLimits.MIN_PEER_MAX_RECORD_BYTES - 1
            1 -> ProtocolLimits.MAX_RECORD_BYTES + 1
            2 -> ProtocolLimits.MIN_PEER_MAX_RECORD_BYTES
            else -> r.nextInt(ProtocolLimits.MIN_PEER_MAX_RECORD_BYTES, ProtocolLimits.MAX_RECORD_BYTES + 1)
        }.toUInt()
        return NegotiationOffer(r.nextInt(1, 3), a, b, r.nextInt(0, 6).toUInt(), rec)
    }

    /** Mostly the opposite role, sometimes the same role or an invalid value (0, 3). */
    private fun peerRole(r: Random, localRole: Int): Int = when (r.nextInt(10)) {
        0 -> localRole
        1 -> if (r.nextBoolean()) 0 else 3
        else -> 3 - localRole
    }

    @Test
    fun symmetryAndBoundsOnRandomOffers() {
        val r = Random(20261204)
        var agreed = 0
        val seen = mutableSetOf<NegotiationRejection>()
        repeat(20_000) {
            val l = randomOffer(r)
            val p = randomOffer(r).copy(role = peerRole(r, l.role))
            val ab = VersionNegotiation.negotiate(l, p)
            val ba = VersionNegotiation.negotiate(p, l)
            when (ab) {
                is NegotiationOutcome.Agreed -> {
                    agreed++
                    ba as NegotiationOutcome.Agreed
                    assertEquals(ab.major to ab.minor, ba.major to ba.minor)
                    assertEquals(ab.sendMaxRecordBytes, ba.receiveMaxRecordBytes)
                    assertEquals(ab.receiveMaxRecordBytes, ba.sendMaxRecordBytes)
                    assertTrue(ab.major in maxOf(l.minProtocolMajor, p.minProtocolMajor)..minOf(l.maxProtocolMajor, p.maxProtocolMajor))
                    listOf(l, p).filter { it.maxProtocolMajor == ab.major }.forEach { assertTrue(ab.minor <= it.maxProtocolMinor) }
                }
                is NegotiationOutcome.Rejected -> {
                    seen += ab.reason
                    ba as NegotiationOutcome.Rejected
                    val swapped = when (ab.reason) {
                        NegotiationRejection.PEER_TOO_OLD -> NegotiationRejection.LOCAL_TOO_OLD
                        NegotiationRejection.LOCAL_TOO_OLD -> NegotiationRejection.PEER_TOO_OLD
                        else -> null
                    }
                    if (swapped != null) assertEquals(swapped, ba.reason)
                    if (ab.reason == NegotiationRejection.ROLE_CONFLICT) assertEquals(NegotiationRejection.ROLE_CONFLICT, ba.reason)
                }
            }
        }
        assertTrue(agreed > 1_500, "generator must produce enough agreeing pairs ($agreed)")
        assertEquals(NegotiationRejection.entries.toSet(), seen, "every rejection reason must occur")
    }
}
