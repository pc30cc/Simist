package com.example.simcompanion.protocol

import com.example.simcompanion.protocol.v1.Envelope
import com.example.simcompanion.protocol.v1.capabilities
import com.example.simcompanion.protocol.v1.capabilityReport
import com.example.simcompanion.protocol.v1.close
import com.example.simcompanion.protocol.v1.deviceStatus
import com.example.simcompanion.protocol.v1.envelope
import com.example.simcompanion.protocol.v1.errorReport
import com.example.simcompanion.protocol.v1.heartbeat
import com.example.simcompanion.protocol.v1.hello
import com.example.simcompanion.protocol.v1.ping
import com.example.simcompanion.protocol.v1.pong
import com.example.simcompanion.protocol.v1.ready
import com.example.simcompanion.protocol.v1.revoke
import com.example.simcompanion.protocol.v1.simStatus
import com.google.protobuf.ByteString
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import kotlinx.serialization.json.put

/**
 * SF1 semantic form (packages/test-vectors/differential/README.md) for the generated
 * protobuf-javalite types. Test-only: conformance is compared on parsed values, never on
 * re-serialized bytes. uint32 values are unsigned JSON numbers, uint64 values decimal strings,
 * enums raw integers, bytes lowercase hex; unknown fields are not represented.
 */
object WireSemantics {
    fun hex(b: ByteString): String = b.toByteArray().joinToString("") { "%02x".format(it) }
    fun bytes(h: String): ByteString =
        ByteString.copyFrom(ByteArray(h.length / 2) { h.substring(it * 2, it * 2 + 2).toInt(16).toByte() })

    private fun u32(v: Int) = JsonPrimitive(v.toUInt().toLong())
    private fun u64(v: Long) = JsonPrimitive(v.toULong().toString())
    private fun JsonObject.u32(k: String): Int = this[k]!!.jsonPrimitive.long.toInt()
    private fun JsonObject.u64(k: String): Long = this[k]!!.jsonPrimitive.content.toULong().toLong()
    private fun JsonObject.str(k: String): String = this[k]!!.jsonPrimitive.content
    private fun JsonObject.hexBytes(k: String): ByteString = bytes(str(k))

    fun toSemantic(e: Envelope): JsonObject = buildJsonObject {
        put("protocol_major", u32(e.protocolMajor))
        put("protocol_minor", u32(e.protocolMinor))
        put("message_id", hex(e.messageId))
        put("correlation_id", hex(e.correlationId))
        put("session_id", hex(e.sessionId))
        put("direction", e.directionValue)
        put("channel", e.channelValue)
        put("sequence", u64(e.sequence))
        put("operation_id", hex(e.operationId))
        put("sent_session_ms", u64(e.sentSessionMs))
        put("ttl_ms", u32(e.ttlMs))
        put("body", body(e))
    }

    private fun body(e: Envelope): kotlinx.serialization.json.JsonElement {
        val (type, fields) = when (e.bodyCase) {
            Envelope.BodyCase.HELLO -> "hello" to buildJsonObject {
                with(e.hello) {
                    put("role", roleValue)
                    put("min_protocol_major", u32(minProtocolMajor))
                    put("max_protocol_major", u32(maxProtocolMajor))
                    put("max_protocol_minor", u32(maxProtocolMinor))
                    put("app_version", appVersion)
                    put("max_record_bytes", u32(maxRecordBytes))
                }
            }
            Envelope.BodyCase.CAPABILITIES -> "capabilities" to buildJsonObject {
                put("reports", buildJsonArray {
                    e.capabilities.reportsList.forEach { r ->
                        add(buildJsonObject {
                            put("id", r.idValue)
                            put("state", r.stateValue)
                            put("missing_prerequisites", JsonArray(r.missingPrerequisitesList.map { JsonPrimitive(it) }))
                        })
                    }
                })
            }
            Envelope.BodyCase.READY -> "ready" to JsonObject(emptyMap())
            Envelope.BodyCase.REVOKE -> "revoke" to JsonObject(emptyMap())
            Envelope.BodyCase.HEARTBEAT -> "heartbeat" to buildJsonObject { put("sent_session_ms", u64(e.heartbeat.sentSessionMs)) }
            Envelope.BodyCase.CLOSE -> "close" to buildJsonObject { put("reason", e.close.reasonValue) }
            Envelope.BodyCase.PING -> "ping" to buildJsonObject { put("nonce", hex(e.ping.nonce)) }
            Envelope.BodyCase.PONG -> "pong" to buildJsonObject { put("nonce", hex(e.pong.nonce)) }
            Envelope.BodyCase.ERROR -> "error" to buildJsonObject {
                with(e.error) {
                    put("code", codeValue)
                    put("category", categoryValue)
                    put("retryable", retryable)
                    put("operation_id", hex(operationId))
                    put("safe_user_message_key", safeUserMessageKey)
                    put("recovery_action", recoveryActionValue)
                    put("diagnostic_id", diagnosticId)
                }
            }
            Envelope.BodyCase.DEVICE_STATUS -> "device_status" to buildJsonObject {
                val d = e.deviceStatus
                put("battery_percent", if (d.hasBatteryPercent()) u32(d.batteryPercent) else JsonNull)
                put("charging", if (d.hasCharging()) JsonPrimitive(d.charging) else JsonNull)
                put("sims", buildJsonArray {
                    d.simsList.forEach { s ->
                        add(buildJsonObject {
                            put("sim_ref", hex(s.simRef))
                            put("user_label", s.userLabel)
                            put("service_state", s.serviceStateValue)
                            put("slot_index", if (s.hasSlotIndex()) u32(s.slotIndex) else JsonNull)
                            put("carrier_name", s.carrierName)
                            put("signal_level", if (s.hasSignalLevel()) u32(s.signalLevel) else JsonNull)
                            put("roaming", s.roaming)
                            put("default_for_calls", s.defaultForCalls)
                            put("default_for_sms", s.defaultForSms)
                        })
                    }
                })
                put("roles_held", JsonArray(d.rolesHeldValueList.map { JsonPrimitive(it) }))
                put("features", JsonArray(d.featuresValueList.map { JsonPrimitive(it) }))
                put("revision", u64(d.revision))
            }
            Envelope.BodyCase.BODY_NOT_SET, null -> return JsonNull
            else -> CatalogueSemantics.body(e) ?: error("no SF1 mapping for ${e.bodyCase}")
        }
        return buildJsonObject {
            put("type", type)
            put("fields", fields)
        }
    }

    /** Builds a message from SF1 with the generated builders (used by the differential tool). */
    fun fromSemantic(o: JsonObject): Envelope {
        var catalogue: Pair<String, JsonObject>? = null
        val base = envelope {
            protocolMajor = o.u32("protocol_major")
            protocolMinor = o.u32("protocol_minor")
            messageId = o.hexBytes("message_id")
            correlationId = o.hexBytes("correlation_id")
            sessionId = o.hexBytes("session_id")
            directionValue = o.u32("direction")
            channelValue = o.u32("channel")
            sequence = o.u64("sequence")
            operationId = o.hexBytes("operation_id")
            sentSessionMs = o.u64("sent_session_ms")
            ttlMs = o.u32("ttl_ms")
            val b = o["body"]
            if (b != null && b !is JsonNull) {
                val f = b.jsonObject["fields"]!!.jsonObject
                when (val type = b.jsonObject.str("type")) {
                    "hello" -> hello = hello {
                        roleValue = f.u32("role")
                        minProtocolMajor = f.u32("min_protocol_major")
                        maxProtocolMajor = f.u32("max_protocol_major")
                        maxProtocolMinor = f.u32("max_protocol_minor")
                        appVersion = f.str("app_version")
                        maxRecordBytes = f.u32("max_record_bytes")
                    }
                    "capabilities" -> capabilities = capabilities {
                        f["reports"]!!.jsonArray.forEach { r ->
                            val ro = r.jsonObject
                            reports += capabilityReport {
                                idValue = ro.u32("id")
                                stateValue = ro.u32("state")
                                missingPrerequisites += ro["missing_prerequisites"]!!.jsonArray.map { it.jsonPrimitive.content }
                            }
                        }
                    }
                    "ready" -> ready = ready {}
                    "revoke" -> revoke = revoke {}
                    "heartbeat" -> heartbeat = heartbeat { sentSessionMs = f.u64("sent_session_ms") }
                    "close" -> close = close { reasonValue = f.u32("reason") }
                    "ping" -> ping = ping { nonce = f.hexBytes("nonce") }
                    "pong" -> pong = pong { nonce = f.hexBytes("nonce") }
                    "error" -> error = errorReport {
                        codeValue = f.u32("code")
                        categoryValue = f.u32("category")
                        retryable = f["retryable"]!!.jsonPrimitive.boolean
                        operationId = f.hexBytes("operation_id")
                        safeUserMessageKey = f.str("safe_user_message_key")
                        recoveryActionValue = f.u32("recovery_action")
                        diagnosticId = f.str("diagnostic_id")
                    }
                    "device_status" -> deviceStatus = deviceStatus {
                        f["battery_percent"]!!.let { if (it !is JsonNull) batteryPercent = it.jsonPrimitive.long.toInt() }
                        f["charging"]!!.let { if (it !is JsonNull) charging = it.jsonPrimitive.boolean }
                        f["sims"]!!.jsonArray.forEach { s ->
                            val so = s.jsonObject
                            sims += simStatus {
                                simRef = so.hexBytes("sim_ref")
                                userLabel = so.str("user_label")
                                serviceStateValue = so.u32("service_state")
                                so["slot_index"]!!.let { if (it !is JsonNull) slotIndex = it.jsonPrimitive.long.toInt() }
                                carrierName = so.str("carrier_name")
                                so["signal_level"]!!.let { if (it !is JsonNull) signalLevel = it.jsonPrimitive.long.toInt() }
                                roaming = so["roaming"]!!.jsonPrimitive.boolean
                                defaultForCalls = so["default_for_calls"]!!.jsonPrimitive.boolean
                                defaultForSms = so["default_for_sms"]!!.jsonPrimitive.boolean
                            }
                        }
                        revision = f.u64("revision")
                    }.toBuilder().apply {
                        // Repeated open enums (unknown values kept) through the Java builder.
                        f["roles_held"]!!.jsonArray.forEach { addRolesHeldValue(it.jsonPrimitive.long.toInt()) }
                        f["features"]!!.jsonArray.forEach { addFeaturesValue(it.jsonPrimitive.long.toInt()) }
                    }.build()
                    else -> catalogue = type to f // catalogue bodies: generated mapper, below
                }
            }
        }
        val (type, fields) = catalogue ?: return base
        val b = base.toBuilder()
        require(CatalogueSemantics.setBody(b, type, fields)) { "unknown body type $type" }
        return b.build()
    }
}
