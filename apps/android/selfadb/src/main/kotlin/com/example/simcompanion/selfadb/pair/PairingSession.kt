package com.example.simcompanion.selfadb.pair

import com.example.simcompanion.selfadb.crypto.Spake2
import com.example.simcompanion.selfadb.crypto.Spake2Exception
import com.example.simcompanion.selfadb.crypto.Spake2Role
import java.io.IOException
import java.security.SecureRandom

/**
 * The TLS 1.3 connection a pairing runs over, already handshaken (the pairing server requires a client certificate
 * and both sides accept any peer certificate). Android: an SSLSocket + android.net.ssl.SSLSockets.exportKeyingMaterial
 * (API 29+); tests: Bouncy Castle JSSE.
 */
interface PairingChannel {
    @Throws(IOException::class)
    fun readFully(length: Int): ByteArray

    @Throws(IOException::class)
    fun write(bytes: ByteArray)

    /** RFC 8446 7.5 exporter; [label] is used byte for byte (adb's includes a trailing NUL), no context. */
    @Throws(IOException::class)
    fun exportKeyingMaterial(label: ByteArray, length: Int): ByteArray
}

/**
 * AOSP adb pairing (pairing_connection.cpp + pairing_auth.cpp): password' = code || TLS exporter("adb-label\0", 64);
 * SPAKE2 (client = Alice "adb pair client\0", server = Bob "adb pair server\0"); each side writes its SPAKE2 message and
 * reads the peer's; then each writes its PeerInfo sealed with [PairingCipher] and reads/opens the peer's. A wrong code
 * shows up as [PairingFailure.DECRYPT]. The gateway only ever runs [Role.CLIENT]; [Role.SERVER] exists so the protocol
 * is tested against the real `adb pair` client (which is Alice) on a host.
 */
class PairingSession(
    private val role: Role,
    private val channel: PairingChannel,
    private val random: SecureRandom = SecureRandom(),
) {
    enum class Role { CLIENT, SERVER }

    /** Runs the whole exchange; returns the peer's PeerInfo (adbd's GUID when we are the client). */
    fun pair(code: ByteArray, myInfo: PeerInfo): PeerInfo {
        require(code.isNotEmpty()) { "empty pairing code" }
        val ekm = try {
            channel.exportKeyingMaterial(EXPORTED_KEY_LABEL, EXPORTED_KEY_SIZE)
        } catch (e: IOException) {
            throw PairingException(PairingFailure.TRANSPORT, "keying material export failed", e)
        }
        if (ekm.size != EXPORTED_KEY_SIZE) throw PairingException(PairingFailure.TRANSPORT, "keying material of ${ekm.size} bytes")
        val password = code + ekm
        ekm.fill(0)

        val spake = when (role) {
            Role.CLIENT -> Spake2(Spake2Role.ALICE, CLIENT_NAME, SERVER_NAME, random)
            Role.SERVER -> Spake2(Spake2Role.BOB, SERVER_NAME, CLIENT_NAME, random)
        }
        val ourMsg = spake.generateMessage(password)
        password.fill(0)

        try {
            // DoExchangeMsgs
            channel.write(PairingPacket.encode(PairingPacket.Type.SPAKE2_MSG, ourMsg))
            val theirMsg = readPacket(PairingPacket.Type.SPAKE2_MSG)
            if (theirMsg.size > Spake2.MSG_SIZE) {
                throw PairingException(PairingFailure.PROTOCOL, "SPAKE2 message of ${theirMsg.size} bytes")
            }
            val key = try {
                spake.processMessage(theirMsg)
            } catch (e: Spake2Exception) {
                throw PairingException(PairingFailure.SPAKE2, e.message ?: "SPAKE2 failed", e)
            }
            val cipher = PairingCipher(key)
            key.fill(0)

            // DoExchangePeerInfo
            channel.write(PairingPacket.encode(PairingPacket.Type.PEER_INFO, cipher.encrypt(myInfo.encode())))
            val sealed = readPacket(PairingPacket.Type.PEER_INFO)
            return PeerInfo.decode(cipher.decrypt(sealed))
        } catch (e: IOException) {
            throw PairingException(PairingFailure.TRANSPORT, "pairing connection failed: ${e.message}", e)
        }
    }

    private fun readPacket(expected: PairingPacket.Type): ByteArray {
        val header = PairingPacket.decodeHeader(channel.readFully(PairingPacket.HEADER_SIZE))
        if (header.type != expected.wire) {
            throw PairingException(PairingFailure.PROTOCOL, "expected packet type ${expected.wire}, got ${header.type}")
        }
        return channel.readFully(header.payloadLength)
    }

    companion object {
        /** tls_connection.cpp kExportedKeyLabel = "adb-label" and its sizeof() — the trailing NUL is part of it. */
        val EXPORTED_KEY_LABEL: ByteArray = "adb-label\u0000".toByteArray(Charsets.US_ASCII)
        const val EXPORTED_KEY_SIZE = 64

        /** pairing_auth.cpp kClientName / kServerName with their sizeof() (trailing NUL included). */
        val CLIENT_NAME: ByteArray = "adb pair client\u0000".toByteArray(Charsets.US_ASCII)
        val SERVER_NAME: ByteArray = "adb pair server\u0000".toByteArray(Charsets.US_ASCII)
    }
}
