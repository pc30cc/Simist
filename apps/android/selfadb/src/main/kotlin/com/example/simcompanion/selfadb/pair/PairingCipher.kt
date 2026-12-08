package com.example.simcompanion.selfadb.pair

import com.example.simcompanion.selfadb.crypto.HkdfSha256
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * AOSP adb pairing_auth's Aes128Gcm: key = HKDF-SHA256(SPAKE2 key, no salt, "adb pairing_auth aes-128-gcm key", 16);
 * AES-128-GCM, 16-byte tag, no associated data; nonce = the 64-bit message counter in host (little-endian) order in
 * the first 8 of 12 bytes. Encrypt and decrypt keep separate counters starting at 0.
 */
class PairingCipher(spake2Key: ByteArray) {
    private val key = SecretKeySpec(HkdfSha256.derive(spake2Key, null, INFO, KEY_SIZE), "AES")
    private var encSequence = 0L
    private var decSequence = 0L

    fun encrypt(plain: ByteArray): ByteArray {
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.ENCRYPT_MODE, key, GCMParameterSpec(TAG_BITS, nonce(encSequence)))
        encSequence++
        return c.doFinal(plain)
    }

    /** Throws [PairingException] when the tag does not verify (wrong pairing code, or tampering). */
    fun decrypt(sealed: ByteArray): ByteArray {
        if (sealed.size < TAG_BITS / 8) throw PairingException(PairingFailure.DECRYPT, "ciphertext shorter than its tag")
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(TAG_BITS, nonce(decSequence)))
        val plain = try {
            c.doFinal(sealed)
        } catch (e: AEADBadTagException) {
            throw PairingException(PairingFailure.DECRYPT, "peer info did not decrypt (wrong pairing code?)")
        }
        decSequence++
        return plain
    }

    companion object {
        const val KEY_SIZE = 16
        const val TAG_BITS = 128
        val INFO = "adb pairing_auth aes-128-gcm key".toByteArray(Charsets.US_ASCII)

        internal fun nonce(sequence: Long): ByteArray {
            val n = ByteArray(12)
            var s = sequence
            for (i in 0 until 8) {
                n[i] = (s and 0xff).toByte()
                s = s ushr 8
            }
            return n
        }
    }
}
