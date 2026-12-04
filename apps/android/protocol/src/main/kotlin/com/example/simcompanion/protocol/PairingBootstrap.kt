package com.example.simcompanion.protocol

/*
 * PB1 pairing bootstrap (packages/protocol/PAIRING.md; ADR-0007 PROPOSED): the QR payload the gateway
 * shows and the companion scans, the gateway's pairing window and the companion's pairing attempt.
 * No cryptography here: the PSK and keys are handed to the secure-session library by the app's keyring.
 * The PSK is bootstrap material: never log it; toString() never shows it.
 */

/** constants.json → pairing. */
object PairingConstants {
    const val TEXT_PREFIX: String = "SCPB:"
    const val FORMAT: Int = 1
    const val PAYLOAD_BYTES: Int = 74
    const val ATTEMPT_ID_BYTES: Int = 8
    const val KEY_BYTES: Int = 32
    const val PSK_BYTES: Int = 32
    const val MAX_TEXT_CHARS: Int = 256
    const val WINDOW_MS: Long = 120_000
    const val MAX_FAILURES: Int = 5
    const val PROLOGUE_MARKER: String = "PB"
    const val CONFIRMATION_CODE_DIGITS: Int = 6

    /** Bytes the PAIRING prologue carries after the mode byte: marker, format, flags, attempt id. */
    const val BINDING_BYTES: Int = 2 + 2 + ATTEMPT_ID_BYTES
}

/** PAIRING.md section 2, in check order. */
enum class PairingRejection { TOO_LONG, BAD_PREFIX, BAD_ENCODING, UNSUPPORTED_FORMAT, BAD_LENGTH, RESERVED_FLAGS, BAD_GATEWAY_KEY, WEAK_PSK }

sealed interface PairingDecodeResult {
    data class Ok(val bootstrap: PairingBootstrap) : PairingDecodeResult
    data class Rejected(val reason: PairingRejection) : PairingDecodeResult
}

/** One PB1 payload (format 1, flags 0). Holds copies of its byte arrays; [erase] zeroes the PSK. */
class PairingBootstrap(attemptId: ByteArray, gatewayStaticPublic: ByteArray, psk: ByteArray) {
    private val attempt = attemptId.copyOf()
    private val key = gatewayStaticPublic.copyOf()
    private val secret = psk.copyOf()

    init {
        require(attempt.size == PairingConstants.ATTEMPT_ID_BYTES) { "attempt id must be ${PairingConstants.ATTEMPT_ID_BYTES} bytes" }
        require(key.size == PairingConstants.KEY_BYTES && !key.allZero()) { "bad gateway key" }
        require(secret.size == PairingConstants.PSK_BYTES && !secret.allZero()) { "bad PSK" }
    }

    val attemptId: ByteArray get() = attempt.copyOf()
    val gatewayStaticPublic: ByteArray get() = key.copyOf()
    val psk: ByteArray get() = secret.copyOf()

    /** The 74-byte payload of PAIRING.md section 1 (holds the PSK: the caller zeroes it after use). */
    fun payload(): ByteArray {
        val out = ByteArray(PairingConstants.PAYLOAD_BYTES)
        out[0] = PairingConstants.FORMAT.toByte()
        attempt.copyInto(out, 2)
        key.copyInto(out, 2 + attempt.size)
        secret.copyInto(out, 2 + attempt.size + key.size)
        return out
    }

    /** The QR text: `SCPB:` + base32 of [payload]. */
    fun encode(): String {
        val p = payload()
        try {
            return PairingConstants.TEXT_PREFIX + Base32.encode(p)
        } finally {
            p.fill(0)
        }
    }

    /** What the PAIRING prologue carries after the mode byte (PAIRING.md section 5). */
    fun binding(): ByteArray = binding(PairingConstants.FORMAT, 0, attempt)

    /** Best effort: zeroes this object's copy of the PSK (the JVM may hold other copies). */
    fun erase() = secret.fill(0)

    override fun toString(): String = "PairingBootstrap(format=${PairingConstants.FORMAT})"

    companion object {
        fun binding(format: Int, flags: Int, attemptId: ByteArray): ByteArray =
            PairingConstants.PROLOGUE_MARKER.toByteArray(Charsets.US_ASCII) + byteArrayOf(format.toByte(), flags.toByte()) + attemptId

        /** PAIRING.md section 2: fail-closed, checks in order. */
        fun decode(text: String): PairingDecodeResult {
            fun reject(r: PairingRejection) = PairingDecodeResult.Rejected(r)
            if (text.codePointCount(0, text.length) > PairingConstants.MAX_TEXT_CHARS) return reject(PairingRejection.TOO_LONG)
            if (!text.startsWith(PairingConstants.TEXT_PREFIX)) return reject(PairingRejection.BAD_PREFIX)
            val data = Base32.decode(text.substring(PairingConstants.TEXT_PREFIX.length))
                ?: return reject(PairingRejection.BAD_ENCODING)
            try {
                if (data.isEmpty() || data[0].toInt() != PairingConstants.FORMAT) return reject(PairingRejection.UNSUPPORTED_FORMAT)
                if (data.size != PairingConstants.PAYLOAD_BYTES) return reject(PairingRejection.BAD_LENGTH)
                if (data[1].toInt() != 0) return reject(PairingRejection.RESERVED_FLAGS)
                val k0 = 2 + PairingConstants.ATTEMPT_ID_BYTES
                val p0 = k0 + PairingConstants.KEY_BYTES
                val key = data.copyOfRange(k0, p0)
                if (key.allZero()) return reject(PairingRejection.BAD_GATEWAY_KEY)
                val psk = data.copyOfRange(p0, data.size)
                try {
                    if (psk.allZero()) return reject(PairingRejection.WEAK_PSK)
                    return PairingDecodeResult.Ok(PairingBootstrap(data.copyOfRange(2, k0), key, psk))
                } finally {
                    psk.fill(0)
                }
            } finally {
                data.fill(0) // on every path: a rejected payload may still hold a PSK
            }
        }

        /** PAIRING.md section 6: `uint32_be(hash[16..20]) mod 10^6`, six digits. */
        fun confirmationCode(handshakeHash: ByteArray): String {
            require(handshakeHash.size == 32) { "handshake hash must be 32 bytes" }
            var v = 0L
            for (i in 16 until 20) v = (v shl 8) or (handshakeHash[i].toLong() and 0xff)
            return (v % 1_000_000).toString().padStart(PairingConstants.CONFIRMATION_CODE_DIGITS, '0')
        }

        private fun ByteArray.allZero() = all { it.toInt() == 0 }
    }
}

/** RFC 4648 base32, upper case, no padding; decoding is strict (PAIRING.md section 2, check 3). */
internal object Base32 {
    private const val ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"

    fun encode(data: ByteArray): String {
        val out = StringBuilder((data.size * 8 + 4) / 5)
        var value = 0
        var bits = 0
        for (b in data) {
            value = (value shl 8) or (b.toInt() and 0xff)
            bits += 8
            while (bits >= 5) {
                bits -= 5
                out.append(ALPHABET[(value shr bits) and 31])
            }
            value = value and ((1 shl bits) - 1)
        }
        if (bits > 0) out.append(ALPHABET[(value shl (5 - bits)) and 31])
        return out.toString()
    }

    /** Null for any character outside the alphabet, a length that cannot end on a whole byte, or non-zero unused bits. */
    fun decode(text: String): ByteArray? {
        if (text.length % 8 in setOf(1, 3, 6)) return null
        val out = ByteArray(text.length * 5 / 8)
        var n = 0
        var value = 0
        var bits = 0
        for (c in text) {
            val i = ALPHABET.indexOf(c)
            if (i < 0) return null.also { out.fill(0) }
            value = (value shl 5) or i
            bits += 5
            if (bits >= 8) {
                bits -= 8
                out[n++] = (value shr bits).toByte()
                value = value and ((1 shl bits) - 1)
            }
        }
        if (value != 0) return null.also { out.fill(0) }
        return out
    }
}

/**
 * The gateway's pairing window (PAIRING.md section 3). [now] is a monotonic clock in ms; [random] gives secure random
 * bytes (the app passes SecureRandom; tests pass a fixed source). Thread-safe: the UI and the link's thread share it.
 */
class PairingWindow(
    private val gatewayStaticPublic: ByteArray,
    private val now: () -> Long,
    private val random: (Int) -> ByteArray,
) {
    enum class State { IDLE, OPEN, CONSUMED, EXPIRED, TOO_MANY_FAILURES, CANCELLED }

    private var current: PairingBootstrap? = null
    private var expiresAt = 0L
    private var failures = 0
    private var closedAs = State.IDLE

    /** Opens a new window with a new attempt id and PSK; any previous window's PSK is erased. */
    @Synchronized
    fun open(): PairingBootstrap {
        close(State.CANCELLED)
        val attemptId = random(PairingConstants.ATTEMPT_ID_BYTES)
        val psk = random(PairingConstants.PSK_BYTES)
        val b = try {
            check(psk.any { it.toInt() != 0 }) { "random source returned zeros" }
            PairingBootstrap(attemptId, gatewayStaticPublic, psk)
        } finally {
            psk.fill(0) // the bootstrap holds its own copy
        }
        current = b
        expiresAt = now() + PairingConstants.WINDOW_MS
        failures = 0
        return b
    }

    val state: State
        @Synchronized get() {
            expire()
            return if (current != null) State.OPEN else closedAs
        }

    /** The open window's payload (QR text, PSK and prologue binding), or null when no window is open. */
    @Synchronized
    fun bootstrap(): PairingBootstrap? {
        expire()
        return current
    }

    /** Milliseconds until the window expires, 0 when it is not open. */
    @Synchronized
    fun remainingMs(): Long = if (bootstrap() == null) 0 else expiresAt - now()

    /** A PAIRING handshake on this window failed. */
    @Synchronized
    fun handshakeFailed() {
        if (bootstrap() == null) return
        if (++failures >= PairingConstants.MAX_FAILURES) close(State.TOO_MANY_FAILURES)
    }

    /**
     * The responder's message 3 opened. True when this call consumed the open window (the PSK is used up); false when
     * the window had closed in the meantime (consumed by another PAIRING, expired, cancelled or closed on failures):
     * that PAIRING must then be refused, so of two PAIRINGs that finish on one window only the first can pair.
     */
    @Synchronized
    fun paired(): Boolean {
        if (bootstrap() == null) return false
        close(State.CONSUMED)
        return true
    }

    @Synchronized
    fun cancel() {
        if (current != null) close(State.CANCELLED)
    }

    private fun expire() {
        if (current != null && now() >= expiresAt) close(State.EXPIRED)
    }

    private fun close(reason: State) {
        val b = current ?: return
        b.erase()
        current = null
        closedAs = reason
    }
}

/** The companion's scanned payload (PAIRING.md section 4). [now] is a monotonic clock in ms. Thread-safe. */
class PairingAttempt(private val now: () -> Long) {
    enum class State { EMPTY, HELD, CONFIRMED, EXPIRED, CANCELLED }

    private var held: PairingBootstrap? = null
    private var expiresAt = 0L
    private var lastState = State.EMPTY

    /** Decodes [text]; on success holds the payload for the window's length (replacing any earlier one). */
    @Synchronized
    fun scan(text: String): PairingDecodeResult {
        val r = PairingBootstrap.decode(text)
        if (r is PairingDecodeResult.Ok) {
            held?.erase()
            held = r.bootstrap
            expiresAt = now() + PairingConstants.WINDOW_MS
            lastState = State.HELD
        }
        return r
    }

    val state: State
        @Synchronized get() {
            expire()
            return lastState
        }

    /** The held payload, or null when none is held or it expired. */
    @Synchronized
    fun bootstrap(): PairingBootstrap? {
        expire()
        return held
    }

    /** Key confirmation: erases the PSK and keeps only the gateway's static key, which the keyring pins. */
    @Synchronized
    fun confirmed(): ByteArray? {
        val b = bootstrap() ?: return null
        val key = b.gatewayStaticPublic
        b.erase()
        held = null
        lastState = State.CONFIRMED
        return key
    }

    @Synchronized
    fun cancel() {
        val b = held ?: return
        b.erase()
        held = null
        lastState = State.CANCELLED
    }

    private fun expire() {
        val b = held ?: return
        if (now() >= expiresAt) {
            b.erase()
            held = null
            lastState = State.EXPIRED
        }
    }
}
