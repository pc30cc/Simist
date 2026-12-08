// Port of BoringSSL's SPAKE2 over edwards25519 (crypto/curve25519/spake25519.cc), which AOSP's adb pairing
// (system/core/adb/pairing_auth) uses. Copyright 2016 The BoringSSL Authors; Kotlin port for SIM Companion.
// Licensed under the Apache License, Version 2.0 (https://www.apache.org/licenses/LICENSE-2.0); see
// THIRD_PARTY_NOTICES. Changes from the original: Kotlin; the group arithmetic is EdDSA-Java's ref10 port instead of
// BoringSSL's curve25519.c; the small precomputation tables for M and N are replaced by their encoded points.
//
// This is not a protocol of ours: it reproduces the exact message and key of BoringSSL's SPAKE2_generate_msg /
// SPAKE2_process_msg (password-scalar hack enabled, the BoringSSL default that adbd uses) so the gateway can pair with
// its own adbd. Interop with the real `adb` is tested in SelfAdbInteropTest.
package com.example.simcompanion.selfadb.crypto

import net.i2p.crypto.eddsa.math.GroupElement
import net.i2p.crypto.eddsa.math.ed25519.Ed25519ScalarOps
import net.i2p.crypto.eddsa.spec.EdDSANamedCurveTable
import java.security.MessageDigest
import java.security.SecureRandom

/** SPAKE2 roles as BoringSSL names them. adb's pairing client is Alice, its pairing server (adbd) is Bob. */
enum class Spake2Role { ALICE, BOB }

/**
 * One SPAKE2 run. [generateMessage] once, then [processMessage] once with the peer's 32-byte message; the result is
 * the 64-byte shared key (SHA-512 transcript hash). Not thread-safe; not reusable.
 */
class Spake2(
    private val role: Spake2Role,
    myName: ByteArray,
    theirName: ByteArray,
    private val random: SecureRandom = SecureRandom(),
) {
    private enum class State { INIT, MSG_GENERATED, KEY_GENERATED }

    private val myName = myName.copyOf()
    private val theirName = theirName.copyOf()
    private var state = State.INIT
    private val privateKey = ByteArray(32)
    private val passwordScalar = ByteArray(32)
    private val passwordHash = ByteArray(64)
    private val myMsg = ByteArray(MSG_SIZE)

    /** SPAKE2_generate_msg: returns our 32-byte message P* = x·B + w'·(M for Alice, N for Bob). */
    fun generateMessage(password: ByteArray): ByteArray {
        check(state == State.INIT) { "SPAKE2 message already generated" }

        val privateTmp = ByteArray(64)
        random.nextBytes(privateTmp)
        val reduced = SCALAR_OPS.reduce(privateTmp)
        privateTmp.fill(0)
        // Multiply by the cofactor (eight) so that we clear it when operating on the peer's point later.
        leftShift3(reduced)
        reduced.copyInto(privateKey)
        reduced.fill(0)

        val p = scalarMultiply(BASE, privateKey)

        // mask = h(password) * <M or N>
        val passwordTmp = sha512(password)
        passwordTmp.copyInto(passwordHash)
        val w = SCALAR_OPS.reduce(passwordTmp)
        passwordTmp.fill(0)
        applyPasswordScalarHack(w)
        w.copyInto(passwordScalar)
        w.fill(0)

        val mask = scalarMultiply(if (role == Spake2Role.ALICE) POINT_M else POINT_N, passwordScalar)
        // P* = P + mask
        val pStar = p.add(mask.toCached())
        pStar.toByteArray().copyInto(myMsg)
        state = State.MSG_GENERATED
        return myMsg.copyOf()
    }

    /**
     * SPAKE2_process_msg: returns the 64-byte key. Throws [Spake2Exception] when the peer's message has the wrong size
     * or is not a curve point (BoringSSL returns 0 there).
     */
    fun processMessage(theirMsg: ByteArray): ByteArray {
        check(state == State.MSG_GENERATED) { "SPAKE2: generate our message first, exactly once" }
        if (theirMsg.size != MSG_SIZE) throw Spake2Exception("peer message is ${theirMsg.size} bytes, need $MSG_SIZE")

        val qStar = try {
            GroupElement(CURVE, theirMsg)
        } catch (e: IllegalArgumentException) {
            throw Spake2Exception("peer message is not a point on the curve")
        }

        // Unmask the peer's value.
        val peersMask = scalarMultiply(if (role == Spake2Role.ALICE) POINT_N else POINT_M, passwordScalar)
        val q = qStar.sub(peersMask.toCached()).toP3()

        val dhShared = scalarMultiply(q, privateKey).toByteArray()

        val sha = MessageDigest.getInstance("SHA-512")
        if (role == Spake2Role.ALICE) {
            sha.updateWithLengthPrefix(myName)
            sha.updateWithLengthPrefix(theirName)
            sha.updateWithLengthPrefix(myMsg)
            sha.updateWithLengthPrefix(theirMsg)
        } else {
            sha.updateWithLengthPrefix(theirName)
            sha.updateWithLengthPrefix(myName)
            sha.updateWithLengthPrefix(theirMsg)
            sha.updateWithLengthPrefix(myMsg)
        }
        sha.updateWithLengthPrefix(dhShared)
        sha.updateWithLengthPrefix(passwordHash)
        val key = sha.digest()

        dhShared.fill(0)
        privateKey.fill(0)
        passwordScalar.fill(0)
        passwordHash.fill(0)
        state = State.KEY_GENERATED
        return key
    }

    companion object {
        const val MSG_SIZE = 32
        const val KEY_SIZE = 64

        private val SPEC = EdDSANamedCurveTable.getByName(EdDSANamedCurveTable.ED_25519)
        private val CURVE = SPEC.curve
        private val BASE: GroupElement = SPEC.b
        private val SCALAR_OPS = Ed25519ScalarOps()

        // BoringSSL spake25519.cc: points found by hashing the seeds "edwards25519 point generation seed (M|N)".
        private val POINT_M = GroupElement(
            CURVE, hex("5ada7e4bf6ddd9adb6626d32131c6b5c51a1e347a3478f53cfcf441b88eed12e"), true,
        )
        private val POINT_N = GroupElement(
            CURVE, hex("10e3df0ae37d8e7a99b5fe74b44672103dbddcbd06af680d71329a11693bc778"), true,
        )

        /** kOrder: the order of the prime-order subgroup, 32 bytes little-endian. */
        private val ORDER: ByteArray = hex("edd3f55c1a631258d69cf7a2def9de1400000000000000000000000000000010")

        internal fun leftShift3(n: ByteArray) {
            var carry = 0
            for (i in 0 until 32) {
                val b = n[i].toInt() and 0xff
                val nextCarry = b ushr 5
                n[i] = ((b shl 3) or carry).toByte()
                carry = nextCarry
            }
        }

        /**
         * BoringSSL's fix for the missing left_shift_3 on the password scalar: add l, 2l and 4l as needed (each picked
         * by the current low bit, without branching on it) so the scalar is a multiple of eight. Max result 8l-1 < 2^256.
         */
        internal fun applyPasswordScalarHack(scalar: ByteArray) {
            var order = ORDER.copyOf()
            for (bit in 0 until 3) {
                val take = (scalar[0].toInt() ushr bit) and 1
                addMasked(scalar, order, -take) // -1 = all ones when the bit is set
                order = doubled(order)
            }
            check(scalar[0].toInt() and 7 == 0)
        }

        private fun addMasked(a: ByteArray, b: ByteArray, mask: Int) {
            var carry = 0
            for (i in 0 until 32) {
                val sum = (a[i].toInt() and 0xff) + ((b[i].toInt() and 0xff) and mask) + carry
                a[i] = sum.toByte()
                carry = sum ushr 8
            }
        }

        private fun doubled(a: ByteArray): ByteArray {
            val out = ByteArray(32)
            var carry = 0
            for (i in 0 until 32) {
                val v = ((a[i].toInt() and 0xff) shl 1) or carry
                out[i] = v.toByte()
                carry = v ushr 8
            }
            return out
        }

        /**
         * a·P for any 256-bit little-endian scalar. EdDSA-Java's scalarMultiply needs a[31] <= 127 and a point with its
         * single precomputation table; BoringSSL's scalar multiplications accept every 256-bit scalar (ours reach 8l-1,
         * just above 2^255, with probability ~2^-125), so the top bit is handled as 2·(2^254·P).
         */
        internal fun scalarMultiply(point: GroupElement, scalar: ByteArray): GroupElement {
            require(scalar.size == 32)
            val p = if (point.isPrecomputedForScalarMultiply()) point else GroupElement(CURVE, point.toByteArray(), true)
            if (scalar[31].toInt() and 0x80 == 0) return p.scalarMultiply(scalar)
            val low = scalar.copyOf()
            low[31] = (low[31].toInt() and 0x7f).toByte()
            val twoTo254 = ByteArray(32).also { it[31] = 0x40 }
            val high = p.scalarMultiply(twoTo254).dbl().toP3()
            val result = p.scalarMultiply(low).add(high.toCached()).toP3()
            low.fill(0)
            return result
        }

        private fun GroupElement.isPrecomputedForScalarMultiply(): Boolean =
            this === BASE || this === POINT_M || this === POINT_N

        private fun MessageDigest.updateWithLengthPrefix(data: ByteArray) {
            var l = data.size.toLong()
            val lenLe = ByteArray(8)
            for (i in 0 until 8) {
                lenLe[i] = (l and 0xff).toByte()
                l = l ushr 8
            }
            update(lenLe)
            update(data)
        }

        private fun sha512(data: ByteArray): ByteArray = MessageDigest.getInstance("SHA-512").digest(data)

        internal fun hex(s: String): ByteArray = ByteArray(s.length / 2) { s.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
    }
}

class Spake2Exception(message: String) : Exception(message)
