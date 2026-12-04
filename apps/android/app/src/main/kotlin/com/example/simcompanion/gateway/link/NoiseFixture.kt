package com.example.simcompanion.gateway.link

import android.content.Intent
import com.example.simcompanion.securesession.InMemoryNoiseKeyring
import com.example.simcompanion.securesession.maxPayloadLen

/**
 * Debug fixture for the B02 spike (ADR-0005 candidate A, PROPOSED): the gateway's static private key
 * and the pairing PSK arrive as launch extras, synthetic keys made for one test run on the Mac:
 *
 *   am start --activity-single-top -n …/.MainActivity --ez sc_link_test true --es sc_link_mode session \
 *       --es sc_noise_static <64 hex> --es sc_noise_psk <64 hex>
 *
 * NOT the product's pairing (QR, single-use PSK: ADR-0005 item 3) or key storage (Keystore: item 6).
 * The extras are removed from the intent once read, and no key material is logged.
 */
object NoiseFixture {
    const val EXTRA_STATIC = "sc_noise_static"
    const val EXTRA_PSK = "sc_noise_psk"

    sealed interface Outcome {
        data object Absent : Outcome
        data class Invalid(val reason: String) : Outcome
        class Keys(val keyring: InMemoryNoiseKeyring) : Outcome
    }

    fun read(intent: Intent): Outcome {
        val staticHex = intent.getStringExtra(EXTRA_STATIC)
        val pskHex = intent.getStringExtra(EXTRA_PSK)
        intent.removeExtra(EXTRA_STATIC)
        intent.removeExtra(EXTRA_PSK)
        if (staticHex == null && pskHex == null) return Outcome.Absent
        val key = staticHex?.let(::hex32) ?: return Outcome.Invalid("static key is not 32 bytes of hex")
        val psk = pskHex?.let(::hex32) ?: return Outcome.Invalid("PSK is not 32 bytes of hex")
        // Load the native library now, so a missing .so is reported here instead of failing a handshake.
        try {
            maxPayloadLen()
        } catch (t: Throwable) {
            return Outcome.Invalid("secure-session library not available: ${t.javaClass.simpleName}")
        }
        return Outcome.Keys(InMemoryNoiseKeyring(key, psk = psk))
    }

    private fun hex32(s: String): ByteArray? {
        if (s.length != 64 || !s.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }) return null
        return ByteArray(32) { s.substring(2 * it, 2 * it + 2).toInt(16).toByte() }
    }
}
