// Adapted from Tether 1.3.3 (MIT, d1f97d3; same code as 2tell-old b5998b5): android/helper/src/main/java/app/tether/helper/HelperAuth.kt
package com.example.simcompanion.lab.helper

import java.io.DataInputStream
import java.io.DataOutputStream
import java.security.MessageDigest
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/**
 * The lab helper link's mutual challenge-response, both sides. The listener (the helper) sends a 16-byte challenge;
 * the connecting side (the lab app) answers with its own 16-byte nonce and HMAC-SHA256(token, "lab app" ‖ challenge ‖
 * nonce); the helper proves itself with HMAC(token, "lab helper" ‖ nonce ‖ challenge). The token — a random value the
 * tester's computer passes on the helper's command line and into the lab app — never crosses the socket.
 *
 * This is NOT a key-exchange or a confidentiality layer; it only proves both ends hold the one-shot launch token, so a
 * stray local process cannot drive the helper. It is additional to, not a replacement for, the peer-uid check in
 * [HelperMain] (only the lab app's uid may connect). No custom cryptographic handshake is used for the product link
 * (CLAUDE.md §01); this is a lab-internal, loopback-only control channel.
 */
object HelperAuth {
    const val AUTH = Frames.AUTH
    const val CHALLENGE = Frames.CHALLENGE
    const val PROOF = Frames.PROOF
    private const val APP = "sim-companion-lab app"
    private const val HELPER = "sim-companion-lab helper"

    fun mac(token: String, label: String, a: ByteArray, b: ByteArray): ByteArray =
        Mac.getInstance("HmacSHA256").run {
            init(SecretKeySpec(token.toByteArray(), "HmacSHA256"))
            update(label.toByteArray()); update(a); update(b); doFinal()
        }

    /**
     * Helper side, up to the app's proof: sends [ours] as the challenge and checks the answer. Returns the PROOF
     * frame's payload to send once the caller is ready, or null when the peer did not prove it knows [token].
     */
    fun helperVerify(input: DataInputStream, o: DataOutputStream, token: String, ours: ByteArray): ByteArray? {
        o.writeByte(CHALLENGE); o.writeInt(ours.size); o.write(ours); o.flush()
        if (input.readUnsignedByte() != AUTH) return null
        if (input.readInt() != 48) return null
        val theirs = ByteArray(16).also { input.readFully(it) }
        val got = ByteArray(32).also { input.readFully(it) }
        if (!MessageDigest.isEqual(got, mac(token, APP, ours, theirs))) return null
        return mac(token, HELPER, theirs, ours)
    }

    fun writeProof(o: DataOutputStream, proof: ByteArray) { o.writeByte(PROOF); o.writeInt(proof.size); o.write(proof); o.flush() }

    /** App side: true when the listener sent a challenge and then proved it knows [token]; nothing is sent to an impostor before its challenge. */
    fun appAuthenticate(input: DataInputStream, o: DataOutputStream, token: String, ours: ByteArray): Boolean {
        if (input.readUnsignedByte() != CHALLENGE || input.readInt() != 16) return false
        val theirs = ByteArray(16).also { input.readFully(it) }
        o.writeByte(AUTH); o.writeInt(48); o.write(ours); o.write(mac(token, APP, theirs, ours)); o.flush()
        if (input.readUnsignedByte() != PROOF || input.readInt() != 32) return false
        val proof = ByteArray(32).also { input.readFully(it) }
        return MessageDigest.isEqual(proof, mac(token, HELPER, ours, theirs))
    }
}
