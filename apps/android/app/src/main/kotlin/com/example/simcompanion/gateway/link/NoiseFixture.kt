package com.example.simcompanion.gateway.link

import android.content.Intent
import android.os.SystemClock
import com.example.simcompanion.protocol.NoiseKeyring
import com.example.simcompanion.protocol.PairingConstants
import com.example.simcompanion.protocol.PairingWindow
import com.example.simcompanion.securesession.GatewayNoiseKeyring
import com.example.simcompanion.securesession.InMemoryNoiseKeyring
import com.example.simcompanion.securesession.maxPayloadLen
import java.security.SecureRandom

/**
 * Debug fixture for the B02 spike (ADR-0005 candidate A, PROPOSED): the gateway's static key and the pairing PSK arrive
 * as launch extras, synthetic keys made for one test run on the Mac. Two forms:
 *
 * - Keys (lk1-noise-run.sh): `--es sc_noise_static <64 hex> --es sc_noise_psk <64 hex>`. An [InMemoryNoiseKeyring]
 *   whose PSK may pair any number of times; its PAIRING prologue carries the PB1 binding of the all-zero attempt id.
 * - Pairing window (lk1-pair-run.sh; PAIRING.md, ADR-0007 PROPOSED): the same two extras plus
 *   `--es sc_noise_public <64 hex> --es sc_pairing_attempt <16 hex>`. A [GatewayNoiseKeyring] over a [PairingWindow]
 *   whose first payload is the fixture's attempt id and PSK (the Mac builds the QR text the iPhone "scans" from the
 *   same values); the window then follows its own rules: 120 s, single use, five failures. Any later window draws
 *   from SecureRandom.
 *
 * Both are launched with `am start --activity-single-top -n …/.MainActivity --ez sc_link_test true
 * --es sc_link_mode session …`. NOT the product's QR display or key storage (Keystore: ADR-0005 item 6). The extras are
 * removed from the intent once read, and no key material is logged.
 */
object NoiseFixture {
    const val EXTRA_STATIC = "sc_noise_static"
    const val EXTRA_PSK = "sc_noise_psk"
    const val EXTRA_PUBLIC = "sc_noise_public"
    const val EXTRA_ATTEMPT = "sc_pairing_attempt"

    sealed interface Outcome {
        data object Absent : Outcome
        data class Invalid(val reason: String) : Outcome
        class Keys(val keyring: InMemoryNoiseKeyring) : Outcome
        class Pairing(val keyring: GatewayNoiseKeyring) : Outcome
    }

    private val EXTRAS = listOf(EXTRA_STATIC, EXTRA_PSK, EXTRA_PUBLIC, EXTRA_ATTEMPT)

    /** Removes the fixture extras unread (builds that do not honour them: LaunchExtras, PRIVACY_DATA_MAP RG6). */
    fun discard(intent: Intent) = EXTRAS.forEach(intent::removeExtra)

    /** [onWindowChange] gets the window's state changes (never key material). Debug builds only (LaunchExtras). */
    fun read(intent: Intent, onWindowChange: (PairingWindow.State) -> Unit = {}): Outcome {
        val extras = EXTRAS.associateWith { intent.getStringExtra(it) }
        discard(intent)
        if (extras.values.all { it == null }) return Outcome.Absent
        val key = extras[EXTRA_STATIC]?.let { hex(it, 32) } ?: return Outcome.Invalid("static key is not 32 bytes of hex")
        val psk = extras[EXTRA_PSK]?.let { hex(it, 32) } ?: return Outcome.Invalid("PSK is not 32 bytes of hex")
        if (psk.all { it.toInt() == 0 }) return Outcome.Invalid("PSK is all zero")
        val pairing = extras[EXTRA_ATTEMPT] != null || extras[EXTRA_PUBLIC] != null
        val attempt = if (!pairing) null else extras[EXTRA_ATTEMPT]?.let { hex(it, PairingConstants.ATTEMPT_ID_BYTES) }
            ?: return Outcome.Invalid("pairing attempt id is not 8 bytes of hex")
        val public = if (!pairing) null else extras[EXTRA_PUBLIC]?.let { hex(it, 32) }?.takeIf { p -> p.any { it.toInt() != 0 } }
            ?: return Outcome.Invalid("public key is not 32 non-zero bytes of hex")
        // Load the native library now, so a missing .so is reported here instead of failing a handshake.
        try {
            maxPayloadLen()
        } catch (t: Throwable) {
            return Outcome.Invalid("secure-session library not available: ${t.javaClass.simpleName}")
        }
        if (attempt == null || public == null) return Outcome.Keys(InMemoryNoiseKeyring(key, psk = psk))
        val window = PairingWindow(public, { SystemClock.elapsedRealtime() }, fixtureRandom(attempt, psk))
        return Outcome.Pairing(GatewayNoiseKeyring({ key.copyOf() }, window, onWindowChange = onWindowChange))
    }

    /** Gives [first] values in order to the calls whose size matches, then SecureRandom. */
    private fun fixtureRandom(vararg first: ByteArray): (Int) -> ByteArray {
        val queue = ArrayDeque(first.toList())
        val rng = SecureRandom()
        return { n -> synchronized(queue) { queue.removeFirstOrNull() }?.takeIf { it.size == n } ?: ByteArray(n).also(rng::nextBytes) }
    }

    private fun hex(s: String, bytes: Int): ByteArray? {
        if (s.length != 2 * bytes || !s.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }) return null
        return ByteArray(bytes) { s.substring(2 * it, 2 * it + 2).toInt(16).toByte() }
    }
}
