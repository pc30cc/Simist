package com.example.simcompanion.protocol

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.int
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.DynamicTest
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.TestFactory
import org.junit.jupiter.api.assertThrows
import java.io.File

/**
 * Runs every case of packages/test-vectors/framing/stream-framing-v1.json (Python reference, FRAMING.md section 5 and
 * LINK.md 5.3): LS1 encode/decode, the channel prologue, and the offer book / offer check scenarios.
 */
class StreamFramingVectorTest {
    private val root = Json.parseToJsonElement(
        File(System.getProperty("simcompanion.vectorsRoot"), "framing/stream-framing-v1.json").readText(),
    ).jsonObject
    private val constants = Json.parseToJsonElement(
        File(System.getProperty("simcompanion.protocolRoot"), "constants.json").readText(),
    ).jsonObject

    private fun hex(s: String): ByteArray = ByteArray(s.length / 2) { s.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
    private fun ByteArray.hex(): String = joinToString("") { "%02x".format(it) }
    private fun JsonObject.str(k: String) = this[k]!!.jsonPrimitive.content
    private fun JsonObject.num(k: String) = this[k]!!.jsonPrimitive.int
    private fun JsonObject.cases(k: String) = root[k]!!.jsonArray.map { it.jsonObject }

    /** A byte string: hex, or {"fill": b, "len": n}. */
    private fun bytes(e: JsonElement): ByteArray =
        if (e is JsonPrimitive) hex(e.content) else ByteArray(e.jsonObject.num("len")) { e.jsonObject.num("fill").toByte() }

    @Test
    fun constantsMatchConstantsJson() {
        val l = constants["l2cap"]!!.jsonObject
        fun i(k: String) = l[k]!!.jsonPrimitive.int
        fun list(k: String) = l[k]!!.jsonArray.map { it.jsonPrimitive.content }
        assertEquals("LS1", l.str("stream_framing"))
        assertEquals("big", l.str("length_byte_order"))
        assertEquals(i("length_prefix_bytes"), L2capConstants.LENGTH_PREFIX_BYTES)
        assertEquals(i("min_record_bytes"), L2capConstants.MIN_RECORD_BYTES)
        assertEquals(i("max_channel_handshake_record_bytes"), L2capConstants.MAX_CHANNEL_HANDSHAKE_RECORD_BYTES)
        assertEquals(i("channel_mode"), L2capConstants.CHANNEL_MODE)
        assertEquals(l.str("binding_marker"), L2capConstants.BINDING_MARKER)
        assertEquals(i("offer_id_bytes"), L2capConstants.OFFER_ID_BYTES)
        assertEquals(i("prologue_bytes"), L2capConstants.PROLOGUE_BYTES)
        assertEquals(i("max_tracked_offers"), L2capConstants.MAX_TRACKED_OFFERS)
        assertEquals("limits.max_record_bytes", l.str("max_record_bytes_ref"))
        assertEquals("limits.session_id_bytes", l.str("control_session_id_bytes_ref"))
        assertEquals(
            listOf("catalogue.l2cap_min_psm", "catalogue.l2cap_max_psm", "catalogue.max_l2cap_offer_valid_ms"),
            list("catalogue_limits_ref"),
        )
        assertEquals(
            l["purposes"]!!.jsonObject.mapValues { it.value.jsonPrimitive.int },
            ChannelPurpose.entries.associate { it.name.lowercase() to it.wire },
        )
        assertEquals(
            l["purpose_channels"]!!.jsonObject.mapValues { it.value.jsonPrimitive.content },
            ChannelPurpose.entries.associate { it.name.lowercase() to it.channel.name.lowercase() },
        )
        ChannelPurpose.entries.forEach {
            assertEquals(it.wire, com.example.simcompanion.protocol.v1.L2capPurpose.valueOf("L2CAP_PURPOSE_${it.name}").number)
        }
        assertEquals(list("stream_errors"), StreamFramingError.entries.map { it.name })
        assertEquals(list("prologue_rejections"), ChannelPrologueError.entries.map { it.name })
        assertEquals(list("offer_open_refusals"), OfferOpenRefusal.entries.map { it.name })
        assertEquals(list("offer_check_rejections"), OfferCheckRejection.entries.map { it.name })
        assertEquals(list("offer_take_refusals"), OfferTakeRefusal.entries.map { it.name })
        assertEquals(
            l["bind_refusals"]!!.jsonObject.mapValues { it.value.jsonPrimitive.content },
            BindRefusal.entries.associate { it.name to it.releaseReason.name.removePrefix("L2CAP_RELEASE_REASON_") },
        )
        assertEquals(root.num("max_channel_handshake_record_bytes"), L2capConstants.MAX_CHANNEL_HANDSHAKE_RECORD_BYTES)
        assertEquals(root.num("max_record_bytes"), ProtocolLimits.MAX_RECORD_BYTES)
    }

    @TestFactory
    fun encode(): List<DynamicTest> = root.cases("encode").also { assertTrue(it.size >= 8) }.map { c ->
        DynamicTest.dynamicTest(c.str("id")) {
            val record = bytes(c["record"]!!)
            val err = c["error"]?.jsonPrimitive?.content
            if (err != null) {
                val ex = assertThrows<StreamFramingException> { StreamFraming.encode(record, c.num("limit")) }
                assertEquals(err, ex.error.name)
            } else {
                val frame = StreamFraming.encode(record, c.num("limit"))
                assertEquals(c.str("header"), frame.copyOf(4).hex())
                c["frame"]?.let { assertEquals(it.jsonPrimitive.content, frame.hex()) }
                assertTrue(frame.copyOfRange(4, frame.size).contentEquals(record))
            }
        }
    }

    @TestFactory
    fun decode(): List<DynamicTest> = root.cases("decode").also { assertTrue(it.size >= 20) }.map { c ->
        DynamicTest.dynamicTest(c.str("id")) {
            val hs = c["handshake_records"]!!.jsonPrimitive.intOrNull
            val d = StreamDeframer()
            var delivered = 0
            if (hs == 0) d.handshakeFinished()
            val events = mutableListOf<String>()
            val onRecord = { r: ByteArray ->
                events += "record:${r.hex()}"
                delivered++
                if (hs != null && delivered == hs) d.handshakeFinished()
            }
            for (s in c["steps"]!!.jsonArray) {
                val err = if (s is JsonPrimitive && s.content == "end") {
                    d.end().also { if (it == null) events += "end" }
                } else {
                    d.feed(bytes(s), onRecord)
                }
                if (err != null) events += "error:${err.name}"
                assertTrue(d.bufferedCapacity <= 4 + d.limit, "buffered ${d.bufferedCapacity} over the limit")
            }
            val expected = c["events"]!!.jsonArray.map { it.jsonObject }.map { e ->
                when {
                    "record" in e -> "record:${bytes(e["record"]!!).hex()}"
                    "end" in e -> "end".also { assertTrue(e["end"]!!.jsonPrimitive.boolean) }
                    else -> "error:${e.str("error")}"
                }
            }
            assertEquals(expected, events)
        }
    }

    @TestFactory
    fun prologue(): List<DynamicTest> = root.cases("prologue").also { assertTrue(it.size >= 10) }.map { c ->
        DynamicTest.dynamicTest(c.str("id")) {
            val r = ChannelPrologue.build(hex(c.str("control_session_id")), hex(c.str("offer_id")), c.num("purpose"))
            val err = c["error"]?.jsonPrimitive?.content
            if (err != null) {
                assertEquals(ChannelPrologueResult.Rejected(ChannelPrologueError.valueOf(err)), r)
            } else {
                assertTrue(r is ChannelPrologueResult.Built, "$r")
                assertEquals(c.str("prologue"), (r as ChannelPrologueResult.Built).prologue.hex())
            }
        }
    }

    @TestFactory
    fun offerBook(): List<DynamicTest> = root.cases("offer_book").also { assertTrue(it.size >= 12) }.map { c ->
        DynamicTest.dynamicTest(c.str("id")) {
            var now = 0L
            val draws = ArrayDeque<ByteArray>()
            val book = L2capOfferBook(now = { now }, random = { n -> draws.removeFirst().also { assertEquals(n, it.size) } })
            c["ops"]!!.jsonArray.map { it.jsonObject }.forEachIndexed { i, op ->
                op["now"]?.let { now = it.jsonPrimitive.long }
                val expect = op["expect"]!!.jsonObject
                val msg = "${c.str("id")} op #$i ${op.str("op")}"
                when (op.str("op")) {
                    "start_session" -> book.startSession()
                    "end_session" -> assertEquals(expect.hexList("closed"), book.endSession().map { it.offerId.hex() }, msg)
                    "open" -> {
                        draws.clear()
                        op["draws"]!!.jsonArray.forEach { draws += hex(it.jsonPrimitive.content) }
                        when (val r = book.open(op.num("purpose"), op.num("psm"), op.num("valid_for_ms"))) {
                            is OfferOpenResult.Opened -> {
                                assertEquals("OK", expect.str("result"), msg)
                                assertEquals(expect.str("offer_id"), r.offer.offerId.hex(), msg)
                                assertEquals(expect["expires_at"]!!.jsonPrimitive.long, r.offer.expiresAt, msg)
                                assertEquals(op.num("psm"), r.offer.psm, msg)
                            }
                            is OfferOpenResult.Refused -> assertEquals(expect.str("result"), r.refusal.name, msg)
                        }
                    }
                    "bind" -> when (val r = book.bind(hex(op.str("channel_offer_id")), hex(op.str("offer_id")), op.num("purpose"))) {
                        is BindResult.Bound -> assertEquals("OK", expect.str("result"), msg)
                        is BindResult.Refused -> {
                            assertEquals(expect.str("result"), r.refusal.name, msg)
                            assertEquals(expect.str("release_reason"), r.releaseReason.name.removePrefix("L2CAP_RELEASE_REASON_"), msg)
                        }
                    }
                    "release" -> assertEquals(expect["released"]!!.jsonPrimitive.boolean, book.release(hex(op.str("offer_id"))), msg)
                    "expire" -> assertEquals(expect.hexList("expired"), book.expire().map { it.offerId.hex() }, msg)
                    "in_use" -> assertEquals(expect["in_use"]!!.jsonPrimitive.boolean, book.inUse(), msg)
                    else -> error("unknown op $msg")
                }
            }
        }
    }

    @TestFactory
    fun offerCheck(): List<DynamicTest> = root.cases("offer_check").also { assertTrue(it.size >= 6) }.map { c ->
        DynamicTest.dynamicTest(c.str("id")) {
            var now = 0L
            val check = L2capOfferCheck(now = { now })
            c["ops"]!!.jsonArray.map { it.jsonObject }.forEachIndexed { i, op ->
                op["now"]?.let { now = it.jsonPrimitive.long }
                val expect = op["expect"]!!.jsonObject
                val msg = "${c.str("id")} op #$i ${op.str("op")}"
                when (op.str("op")) {
                    "start_session" -> check.startSession()
                    "end_session" -> check.endSession()
                    "receive" -> when (val r = check.receive(hex(op.str("offer_id")), op.num("psm"), op.num("purpose"), op.num("valid_for_ms"))) {
                        is OfferCheckResult.Accepted -> {
                            assertEquals("OK", expect.str("result"), msg)
                            assertEquals(expect["deadline"]!!.jsonPrimitive.long, r.offer.deadline, msg)
                        }
                        is OfferCheckResult.Rejected -> assertEquals(expect.str("result"), r.rejection.name, msg)
                    }
                    "take" -> when (val r = check.take(hex(op.str("offer_id")))) {
                        is OfferTakeResult.Taken -> {
                            assertEquals("OK", expect.str("result"), msg)
                            assertEquals(expect.num("psm"), r.offer.psm, msg)
                            assertEquals(expect.num("purpose"), r.offer.purpose.wire, msg)
                        }
                        is OfferTakeResult.Refused -> assertEquals(expect.str("result"), r.refusal.name, msg)
                    }
                    "release" -> assertEquals(expect["released"]!!.jsonPrimitive.boolean, check.release(hex(op.str("offer_id"))), msg)
                    "in_use" -> assertEquals(expect["in_use"]!!.jsonPrimitive.boolean, check.inUse(), msg)
                    else -> error("unknown op $msg")
                }
            }
        }
    }

    private fun JsonObject.hexList(k: String) = this[k]!!.jsonArray.map { it.jsonPrimitive.content }
}
