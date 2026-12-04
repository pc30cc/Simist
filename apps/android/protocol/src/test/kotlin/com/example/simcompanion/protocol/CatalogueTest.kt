package com.example.simcompanion.protocol

import com.example.simcompanion.protocol.v1.Envelope
import com.example.simcompanion.protocol.v1.PeerRole
import com.example.simcompanion.protocol.v1.SmsModify
import com.example.simcompanion.protocol.v1.SmsSend
import com.google.protobuf.ByteString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNotEquals
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.DynamicTest
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.TestFactory
import java.io.File

/** Application message catalogue (MESSAGES.md): vectors, constants parity, admission table, intents. */
class CatalogueTest {
    private val vectors = Json.parseToJsonElement(
        File(System.getProperty("simcompanion.vectorsRoot"), "catalogue/catalogue-v1.json").readText(),
    ).jsonObject
    private val constants = Json.parseToJsonElement(
        File(System.getProperty("simcompanion.protocolRoot"), "constants.json").readText(),
    ).jsonObject["catalogue"]!!.jsonObject

    private fun hex(s: String): ByteArray = ByteArray(s.length / 2) { s.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
    private fun JsonObject.str(k: String) = this[k]!!.jsonPrimitive.content

    @TestFactory
    fun vectors(): List<DynamicTest> {
        val cases = vectors["cases"]!!.jsonArray.map { it.jsonObject }
        assertTrue(cases.size >= 229, "expected the full catalogue vector set")
        return cases.map { c -> DynamicTest.dynamicTest(c.str("name")) { run(c) } }
    }

    private fun run(c: JsonObject) {
        val receiver = EnvelopeReceiver(
            localRole = PeerRole.valueOf("PEER_ROLE_" + c.str("local_role")),
            sessionId = hex(c.str("session_id_hex")),
            initialLastSequence = c.str("initial_last_sequence").toULong(),
        )
        c["steps"]!!.jsonArray.map { it.jsonObject }.forEachIndexed { i, step ->
            val expect = step["expect"]!!.jsonObject
            val verdict = receiver.accept(step["arrival_channel"]!!.jsonPrimitive.int, hex(step.str("payload_hex")))
            val where = "${c.str("name")} step $i"
            when (expect.str("outcome")) {
                "ACCEPT" -> {
                    val accepted = verdict as? EnvelopeVerdict.Accepted ?: error("$where: expected ACCEPT, got $verdict")
                    assertEquals(expect.str("body"), accepted.envelope.bodyCase.name.lowercase(), where)
                    assertEquals(expect["decoded"]!!.jsonObject, WireSemantics.toSemantic(accepted.envelope), "$where: decoded")
                }
                "REJECT_FATAL" -> assertEquals(EnvelopeVerdict.RejectedFatal(EnvelopeRejection.valueOf(expect.str("reason"))), verdict, where)
                "REJECT_MESSAGE" -> {
                    val r = verdict as? EnvelopeVerdict.RejectedMessage ?: error("$where: expected REJECT_MESSAGE, got $verdict")
                    assertEquals(expect.str("reason") to expect.str("field"), r.reason.name to r.field, where)
                    assertEquals(EnvelopeReceiver.State.OPEN, receiver.state, where)
                }
                else -> error("unknown outcome")
            }
        }
    }

    @Test
    fun limitsMatchConstants() {
        val expected = constants.filterKeys { it != "\$comment" && it != "bodies" }.mapValues { it.value.jsonPrimitive.int }
        val actual = CatalogueLimits::class.java.declaredFields
            .filter { java.lang.reflect.Modifier.isStatic(it.modifiers) && it.type == Int::class.javaPrimitiveType }
            .associate { it.name.lowercase() to it.getInt(null) }
        assertEquals(expected, actual)
    }

    @Test
    fun admissionTableMatchesConstants() {
        val bodies = constants["bodies"]!!.jsonObject
        assertEquals(bodies.keys, CatalogueValidator.ADMISSION.keys.map { it.name.lowercase() }.toSet())
        val channelNumbers = mapOf("control" to 1, "bulk" to 2, "media" to 3)
        for ((case, a) in CatalogueValidator.ADMISSION) {
            val spec = bodies[case.name.lowercase()]!!.jsonObject
            assertEquals(spec.str("direction"), a.flow.name, case.name)
            assertEquals(spec["channels"]!!.jsonArray.map { channelNumbers.getValue(it.jsonPrimitive.content) }.toSet(), a.channels, case.name)
        }
        // Every body the schema defines is either EV1 1.0 or in the catalogue table.
        val v10 = setOf("HELLO", "CAPABILITIES", "READY", "HEARTBEAT", "CLOSE", "REVOKE", "PING", "PONG", "ERROR", "DEVICE_STATUS")
        Envelope.BodyCase.entries.filter { it != Envelope.BodyCase.BODY_NOT_SET && it.name !in v10 }
            .forEach { assertTrue(CatalogueValidator.isCatalogue(it), it.name) }
    }

    private fun env(build: Envelope.Builder.() -> Unit) = Envelope.newBuilder().apply(build).build()
    private val sim = ByteString.copyFrom(ByteArray(8) { 0x51 })

    @Test
    fun intentComparesParsedValues() {
        val send = SmsSend.newBuilder().setSimRef(sim).setDestination("+15550100142").setBody("Synthetic").build()
        val a = OperationIntent.of(env { smsSend = send })
        assertEquals(a, OperationIntent.of(env { smsSend = send.toBuilder().build() }))
        assertNotEquals(a, OperationIntent.of(env { smsSend = send.toBuilder().setBody("Synthetic!").build() }))
        assertNotEquals(a, OperationIntent.of(env { smsSend = send.toBuilder().setRequestDeliveryReport(true).build() }))
        val m1 = OperationIntent.of(env { smsModify = SmsModify.newBuilder().setActionValue(2).addAllIds(listOf(3L, 1L)).build() })
        val m2 = OperationIntent.of(env { smsModify = SmsModify.newBuilder().setActionValue(2).addAllIds(listOf(1L, 3L)).build() })
        assertEquals(m1, m2)
        assertNotEquals(m1, OperationIntent.of(env { smsModify = SmsModify.newBuilder().setActionValue(1).addAllIds(listOf(1L, 3L)).build() }))
        assertNull(OperationIntent.of(env { statusRequest = com.example.simcompanion.protocol.v1.StatusRequest.getDefaultInstance() }))
    }
}
