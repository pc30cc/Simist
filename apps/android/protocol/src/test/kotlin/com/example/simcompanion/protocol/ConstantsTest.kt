package com.example.simcompanion.protocol

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import java.io.File

/** Fails if Kotlin constants drift from packages/protocol/constants.json. */
class ConstantsTest {
    private val c = Json.parseToJsonElement(
        File(System.getProperty("simcompanion.protocolRoot"), "constants.json").readText(),
    ).jsonObject

    private fun i(section: String, key: String) = c[section]!!.jsonObject[key]!!.jsonPrimitive.int
    private fun s(section: String, key: String) = c[section]!!.jsonObject[key]!!.jsonPrimitive.content

    @Test
    fun protocolVersion() {
        assertEquals(i("protocol", "min_supported_major"), ProtocolVersion.MIN_SUPPORTED_MAJOR)
        assertEquals(i("protocol", "major"), ProtocolVersion.MAJOR)
        assertEquals(i("protocol", "minor"), ProtocolVersion.MINOR)
    }

    @Test
    fun negotiationRejections() {
        assertEquals(
            c["negotiation_rejections"]!!.jsonArray.map { it.jsonPrimitive.content },
            NegotiationRejection.entries.map { it.name },
        )
    }

    @Test
    fun linkFraming() {
        assertEquals(i("link_framing", "version"), LinkFraming.VERSION)
        assertEquals(i("link_framing", "first_header_bytes"), LinkFraming.FIRST_HEADER_BYTES)
        assertEquals(i("link_framing", "continuation_header_bytes"), LinkFraming.CONTINUATION_HEADER_BYTES)
        assertEquals(i("link_framing", "min_unit_bytes"), LinkFraming.MIN_UNIT_BYTES)
        assertEquals(i("link_framing", "flag_first"), LinkFraming.FLAG_FIRST)
        assertEquals(i("link_framing", "flag_last"), LinkFraming.FLAG_LAST)
        assertEquals(i("link_framing", "reserved_flag_mask"), LinkFraming.RESERVED_FLAG_MASK)
        assertEquals(i("link_framing", "max_fragment_index"), LinkFraming.MAX_FRAGMENT_INDEX)
        val channels = c["link_framing"]!!.jsonObject["channels"]!!.jsonObject
        assertEquals(
            channels.mapValues { it.value.jsonPrimitive.int },
            LinkFraming.Channel.entries.associate { it.name.lowercase() to it.wire },
        )
        assertEquals(
            c["link_framing_errors"]!!.jsonArray.map { it.jsonPrimitive.content },
            LinkFramingError.entries.map { it.name },
        )
    }

    @Test
    fun limits() {
        assertEquals(i("limits", "max_logical_payload_bytes"), ProtocolLimits.MAX_LOGICAL_PAYLOAD_BYTES)
        assertEquals(i("limits", "max_record_bytes"), ProtocolLimits.MAX_RECORD_BYTES)
        assertEquals(i("limits", "max_reassembly_bytes_per_peer"), ProtocolLimits.MAX_REASSEMBLY_BYTES_PER_PEER)
        assertEquals(i("limits", "max_concurrent_incomplete_records"), ProtocolLimits.MAX_CONCURRENT_INCOMPLETE_RECORDS)
        assertEquals(i("limits", "message_id_bytes"), ProtocolLimits.MESSAGE_ID_BYTES)
        assertEquals(i("limits", "session_id_bytes"), ProtocolLimits.SESSION_ID_BYTES)
        assertEquals(i("limits", "operation_id_bytes"), ProtocolLimits.OPERATION_ID_BYTES)
        assertEquals(i("limits", "max_app_version_chars"), ProtocolLimits.MAX_APP_VERSION_CHARS)
        assertEquals(i("limits", "max_diagnostic_id_chars"), ProtocolLimits.MAX_DIAGNOSTIC_ID_CHARS)
        assertEquals(i("limits", "max_user_message_key_chars"), ProtocolLimits.MAX_USER_MESSAGE_KEY_CHARS)
        assertEquals(i("limits", "max_capability_reports"), ProtocolLimits.MAX_CAPABILITY_REPORTS)
        assertEquals(i("limits", "min_peer_max_record_bytes"), ProtocolLimits.MIN_PEER_MAX_RECORD_BYTES)
        assertEquals(i("limits", "max_ping_nonce_bytes"), ProtocolLimits.MAX_PING_NONCE_BYTES)
        assertEquals(i("limits", "max_capability_prerequisites"), ProtocolLimits.MAX_CAPABILITY_PREREQUISITES)
        assertEquals(i("limits", "max_prerequisite_key_chars"), ProtocolLimits.MAX_PREREQUISITE_KEY_CHARS)
        assertEquals(i("limits", "max_sims"), ProtocolLimits.MAX_SIMS)
        assertEquals(i("limits", "min_sim_ref_bytes"), ProtocolLimits.MIN_SIM_REF_BYTES)
        assertEquals(i("limits", "max_sim_ref_bytes"), ProtocolLimits.MAX_SIM_REF_BYTES)
        assertEquals(i("limits", "max_sim_label_chars"), ProtocolLimits.MAX_SIM_LABEL_CHARS)
        assertEquals(c["limits"]!!.jsonObject.size, 19, "every limit in constants.json is asserted above")
    }

    @Test
    fun envelopeRejections() {
        assertEquals(
            c["envelope_rejections"]!!.jsonArray.map { it.jsonPrimitive.content },
            EnvelopeRejection.entries.map { it.name },
        )
    }

    @Test
    fun link() {
        val link = c["link"]!!.jsonObject
        assertEquals(
            link["states"]!!.jsonArray.map { it.jsonPrimitive.content },
            LinkState.entries.map { it.name },
        )
        assertEquals(
            link["phases"]!!.jsonArray.map { it.jsonPrimitive.content },
            LinkPhase.entries.map { it.name },
        )
        val t = link["timeouts_ms"]!!.jsonObject
        assertEquals(
            setOf("\$comment", "discovery", "connect", "gatt_setup", "authenticate", "negotiate", "degraded_grace"),
            t.keys,
            "every limit in timeouts_ms is asserted below",
        )
        assertEquals(t["discovery"]!!.jsonPrimitive.int, LinkPolicy.DISCOVERY_TIMEOUT_MS)
        assertEquals(t["connect"]!!.jsonPrimitive.int, LinkPolicy.CONNECT_TIMEOUT_MS)
        assertEquals(t["gatt_setup"]!!.jsonPrimitive.int, LinkPolicy.GATT_SETUP_TIMEOUT_MS)
        assertEquals(t["authenticate"]!!.jsonPrimitive.int, LinkPolicy.AUTHENTICATE_TIMEOUT_MS)
        assertEquals(t["negotiate"]!!.jsonPrimitive.int, LinkPolicy.NEGOTIATE_TIMEOUT_MS)
        assertEquals(t["degraded_grace"]!!.jsonPrimitive.int, LinkPolicy.DEGRADED_GRACE_MS)
        assertTrue("heartbeat" !in link, "ADR-0009: no heartbeat block, idle silence is never judged")
        val h = link["liveness"]!!.jsonObject
        assertEquals(setOf("\$comment", "probe_reply_ms", "check_interval_ms"), h.keys)
        assertEquals(h["probe_reply_ms"]!!.jsonPrimitive.int, LinkPolicy.PROBE_REPLY_MS)
        assertEquals(h["check_interval_ms"]!!.jsonPrimitive.int, LinkPolicy.CHECK_INTERVAL_MS)
        assertEquals(link["session_renewal"]!!.jsonObject["max_session_age_ms"]!!.jsonPrimitive.int, LinkPolicy.SESSION_MAX_AGE_MS)
        val r = link["reconnect"]!!.jsonObject
        assertEquals(r["max_attempts"]!!.jsonPrimitive.int, LinkPolicy.RECONNECT_MAX_ATTEMPTS)
        assertEquals(r["base_backoff_ms"]!!.jsonPrimitive.int, LinkPolicy.RECONNECT_BASE_BACKOFF_MS)
        assertEquals(r["max_backoff_ms"]!!.jsonPrimitive.int, LinkPolicy.RECONNECT_MAX_BACKOFF_MS)
        assertEquals(r["jitter_ratio_percent"]!!.jsonPrimitive.int, LinkPolicy.RECONNECT_JITTER_RATIO_PERCENT)
        val b = link["rejection_backoff"]!!.jsonObject
        assertEquals(setOf("\$comment", "base_ms", "max_ms", "exclude_after_in_a_row"), b.keys)
        assertEquals(b["base_ms"]!!.jsonPrimitive.int, LinkPolicy.REJECTION_BACKOFF_BASE_MS)
        assertEquals(b["max_ms"]!!.jsonPrimitive.int, LinkPolicy.REJECTION_BACKOFF_MAX_MS)
        assertEquals(b["exclude_after_in_a_row"]!!.jsonPrimitive.int, LinkPolicy.REJECTION_EXCLUDE_AFTER_IN_A_ROW)
        val u = link["unanswered_hint"]!!.jsonObject
        assertEquals(setOf("\$comment", "after_in_a_row", "min_span_ms"), u.keys)
        assertEquals(u["after_in_a_row"]!!.jsonPrimitive.int, LinkPolicy.UNANSWERED_HINT_AFTER_IN_A_ROW)
        assertEquals(u["min_span_ms"]!!.jsonPrimitive.int, LinkPolicy.UNANSWERED_HINT_MIN_SPAN_MS)
        assertEquals(6, LinkPolicy.UNANSWERED_HINT_AFTER_IN_A_ROW)
        assertEquals(120_000, LinkPolicy.UNANSWERED_HINT_MIN_SPAN_MS)
    }

    @Test
    fun bleIdentifiers() {
        assertEquals(s("ble", "service_uuid"), BleIdentifiers.SERVICE_UUID)
        assertEquals(s("ble", "characteristic_companion_to_gateway_uuid"), BleIdentifiers.CHARACTERISTIC_COMPANION_TO_GATEWAY_UUID)
        assertEquals(s("ble", "characteristic_gateway_to_companion_uuid"), BleIdentifiers.CHARACTERISTIC_GATEWAY_TO_COMPANION_UUID)
        assertEquals(s("ble", "characteristic_discovery_info_uuid"), BleIdentifiers.CHARACTERISTIC_DISCOVERY_INFO_UUID)
    }
}
