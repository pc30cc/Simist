package com.example.simcompanion.selfadb.pair

import java.io.ByteArrayOutputStream

/**
 * AOSP adb pairing packet header (pairing_connection.cpp, packed): version u8 (= 1), type u8, payload length u32
 * big-endian. A payload must be 1..[MAX_PAYLOAD] bytes (kMaxPayloadSize = kMaxPeerInfoSize * 2).
 */
object PairingPacket {
    const val HEADER_SIZE = 6
    const val VERSION: Int = 1
    const val MAX_PAYLOAD = PeerInfo.SIZE * 2

    enum class Type(val wire: Int) { SPAKE2_MSG(0), PEER_INFO(1) }

    data class Header(val version: Int, val type: Int, val payloadLength: Int)

    fun encode(type: Type, payload: ByteArray): ByteArray {
        require(payload.size in 1..MAX_PAYLOAD) { "pairing payload of ${payload.size} bytes" }
        val out = ByteArrayOutputStream(HEADER_SIZE + payload.size)
        out.write(VERSION)
        out.write(type.wire)
        val n = payload.size
        out.write(n ushr 24); out.write(n ushr 16); out.write(n ushr 8); out.write(n)
        out.write(payload)
        return out.toByteArray()
    }

    /** Parses and validates a header like ReadHeader: version window, then the payload length window. */
    fun decodeHeader(bytes: ByteArray): Header {
        require(bytes.size == HEADER_SIZE)
        val version = bytes[0].toInt() and 0xff
        val type = bytes[1].toInt() and 0xff
        val len = ((bytes[2].toInt() and 0xff).toLong() shl 24) or ((bytes[3].toInt() and 0xff).toLong() shl 16) or
            ((bytes[4].toInt() and 0xff).toLong() shl 8) or (bytes[5].toInt() and 0xff).toLong()
        if (version != VERSION) throw PairingException(PairingFailure.PROTOCOL, "pairing header version $version")
        if (len == 0L || len > MAX_PAYLOAD) throw PairingException(PairingFailure.PROTOCOL, "pairing payload length $len")
        return Header(version, type, len.toInt())
    }
}

/**
 * PeerInfo (pairing_connection.h): type u8 + 8191 data bytes, NUL padded. The client (us) sends its adb RSA public
 * key line; adbd answers with its GUID.
 */
data class PeerInfo(val type: Int, val data: ByteArray) {
    init {
        require(data.size <= DATA_SIZE)
    }

    /** The data up to its first NUL, as text. */
    val text: String get() = String(data, 0, data.indexOfFirst { it == 0.toByte() }.let { if (it < 0) data.size else it }, Charsets.UTF_8)

    fun encode(): ByteArray = ByteArray(SIZE).also {
        it[0] = type.toByte()
        data.copyInto(it, 1)
    }

    override fun equals(other: Any?): Boolean = other is PeerInfo && other.type == type && other.data.contentEquals(data)
    override fun hashCode(): Int = type * 31 + data.contentHashCode()
    override fun toString(): String = "PeerInfo(type=$type, ${data.size} bytes)"

    companion object {
        const val SIZE = 8192
        const val DATA_SIZE = SIZE - 1
        const val TYPE_RSA_PUB_KEY = 0
        const val TYPE_DEVICE_GUID = 1

        fun rsaPublicKey(adbPublicKeyLine: String): PeerInfo {
            val bytes = adbPublicKeyLine.toByteArray(Charsets.UTF_8)
            require(bytes.size < DATA_SIZE) { "public key line too long for PeerInfo" }
            return PeerInfo(TYPE_RSA_PUB_KEY, bytes)
        }

        fun decode(bytes: ByteArray): PeerInfo {
            if (bytes.size != SIZE) throw PairingException(PairingFailure.PROTOCOL, "peer info of ${bytes.size} bytes")
            val data = bytes.copyOfRange(1, SIZE)
            val end = data.indexOfLast { it != 0.toByte() } + 1
            return PeerInfo(bytes[0].toInt() and 0xff, data.copyOf(end))
        }
    }
}

enum class PairingFailure {
    /** TLS setup, keying-material export or a socket error. */
    TRANSPORT,
    /** Header version/length/type out of the allowed window, or a malformed message. */
    PROTOCOL,
    /** SPAKE2 rejected the peer's message (not a curve point). */
    SPAKE2,
    /** The peer's PeerInfo did not decrypt: almost always a wrong pairing code. */
    DECRYPT,
}

class PairingException(val failure: PairingFailure, message: String, cause: Throwable? = null) : Exception(message, cause)
