package com.example.simcompanion.selfadb.key

import java.math.BigInteger
import java.security.KeyFactory
import java.security.interfaces.RSAPublicKey
import java.security.spec.RSAPublicKeySpec
import java.util.Base64

/**
 * adb's public-key line (libcrypto_utils android_pubkey.cpp + adb rsa_2048_key.cpp): base64 of the 524-byte
 * little-endian struct { u32 modulus_size_words = 64; u32 n0inv = -1/n mod 2^32; u8 modulus[256];
 * u8 rr[256] = (2^2048)^2 mod n; u32 exponent }, then a space and a label (adb uses login@host; it is what the phone's
 * Wireless debugging screen lists as the paired device).
 */
object AdbPublicKey {
    const val MODULUS_SIZE = 256
    const val MODULUS_SIZE_WORDS = MODULUS_SIZE / 4
    const val ENCODED_SIZE = 4 + 4 + MODULUS_SIZE + MODULUS_SIZE + 4

    private val TWO_32 = BigInteger.ONE.shiftLeft(32)

    fun encode(key: RSAPublicKey): ByteArray {
        val n = key.modulus
        require(n.bitLength() in (MODULUS_SIZE * 8 - 7)..(MODULUS_SIZE * 8)) { "adb keys are RSA-2048" }
        val out = ByteArray(ENCODED_SIZE)
        putU32(out, 0, MODULUS_SIZE_WORDS.toLong())
        val n0inv = TWO_32.subtract(n.mod(TWO_32).modInverse(TWO_32))
        putU32(out, 4, n0inv.toLong())
        putLe(out, 8, n)
        val rr = BigInteger.ONE.shiftLeft(MODULUS_SIZE * 8).pow(2).mod(n)
        putLe(out, 8 + MODULUS_SIZE, rr)
        putU32(out, 8 + 2 * MODULUS_SIZE, key.publicExponent.toLong())
        return out
    }

    /** The line adb stores in adbkey.pub and sends as its pairing PeerInfo. */
    fun line(key: RSAPublicKey, label: String): String {
        require(label.none { it == '\n' || it == '\u0000' })
        return Base64.getEncoder().encodeToString(encode(key)) + " " + label
    }

    /** Decodes and checks a struct (used by tests and to compare keys). Throws IllegalArgumentException when invalid. */
    fun decode(encoded: ByteArray): RSAPublicKey {
        require(encoded.size == ENCODED_SIZE) { "adb public key of ${encoded.size} bytes" }
        require(getU32(encoded, 0) == MODULUS_SIZE_WORDS.toLong()) { "modulus_size_words" }
        val n = getLe(encoded, 8, MODULUS_SIZE)
        val e = BigInteger.valueOf(getU32(encoded, 8 + 2 * MODULUS_SIZE))
        val key = KeyFactory.getInstance("RSA").generatePublic(RSAPublicKeySpec(n, e)) as RSAPublicKey
        require(encode(key).contentEquals(encoded)) { "n0inv/rr do not match the modulus" }
        return key
    }

    /** Parses "base64 label" (the label may be absent). */
    fun parseLine(line: String): RSAPublicKey {
        val b64 = line.trim().substringBefore(' ')
        return decode(Base64.getDecoder().decode(b64))
    }

    private fun putU32(out: ByteArray, off: Int, v: Long) {
        for (i in 0 until 4) out[off + i] = ((v ushr (8 * i)) and 0xff).toByte()
    }

    private fun getU32(b: ByteArray, off: Int): Long {
        var v = 0L
        for (i in 0 until 4) v = v or ((b[off + i].toLong() and 0xff) shl (8 * i))
        return v
    }

    private fun putLe(out: ByteArray, off: Int, v: BigInteger) {
        val be = v.toByteArray() // big-endian, maybe with a leading sign byte
        var src = be.size - 1
        var i = 0
        while (src >= 0 && i < MODULUS_SIZE) {
            out[off + i] = be[src]
            src--; i++
        }
        require(be.size - 1 - src <= MODULUS_SIZE && (src < 0 || be.copyOfRange(0, src + 1).all { it == 0.toByte() }))
    }

    private fun getLe(b: ByteArray, off: Int, len: Int): BigInteger {
        val be = ByteArray(len + 1)
        for (i in 0 until len) be[len - i] = b[off + i]
        return BigInteger(be)
    }
}
