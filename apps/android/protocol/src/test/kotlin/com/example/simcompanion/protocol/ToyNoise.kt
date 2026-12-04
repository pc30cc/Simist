package com.example.simcompanion.protocol

import java.security.MessageDigest

/*
 * NOT cryptography. A deterministic stand-in for the secure-session library so that the driver tests
 * can run NoiseLinkAuthenticator's message flow without native code. The real library is tested
 * through the binding in :securesession (NoiseLinkAuthenticatorTest) and in Rust.
 */

/** A side whose handshakes succeed only against a peer holding the same [secret] (changeable between handshakes). */
internal class ToyNoiseKeyring(var secret: Int) : NoiseKeyring {
    var pinned = false
    val modes = mutableListOf<NoiseMode>()

    override fun initiatorMode() = if (pinned) NoiseMode.RECONNECT else NoiseMode.PAIRING

    override fun newHandshake(mode: NoiseMode, initiator: Boolean, prologue: ByteArray): NoiseHandshakeEngine {
        modes += mode
        val messages = if (mode == NoiseMode.PAIRING) 3 else 2
        return ToyEngine(messages, initiator, secret, prologue) { if (mode == NoiseMode.PAIRING) pinned = true }
    }
}

internal class ToyEngine(
    private val total: Int,
    private val initiator: Boolean,
    private val secret: Int,
    prologue: ByteArray,
    private val onFinished: () -> Unit,
) : NoiseHandshakeEngine {
    private var index = 0
    private val transcript = MessageDigest.getInstance("SHA-256").also { it.update(prologue) }

    private fun myTurn() = (index % 2 == 0) == initiator

    override fun writeMessage(payload: ByteArray): ByteArray {
        check(index < total && myTurn()) { "out of turn" }
        val m = byteArrayOf(index.toByte(), secret.toByte()) + payload
        transcript.update(m)
        index++
        return m
    }

    override fun readMessage(message: ByteArray): ByteArray {
        check(index < total && !myTurn()) { "out of turn" }
        require(message.size >= 2 && message[0] == index.toByte() && message[1] == secret.toByte()) { "rejected" }
        transcript.update(message)
        index++
        return message.copyOfRange(2, message.size)
    }

    override fun isFinished() = index == total
    override fun handshakeHash(): ByteArray = (transcript.clone() as MessageDigest).digest()

    override fun intoTransport(): NoiseTransport {
        check(isFinished())
        onFinished()
        return ToyTransport(secret)
    }

    override fun close() {}
}

internal class ToyTransport(private val secret: Int) : NoiseTransport {
    override fun seal(plaintext: ByteArray) = byteArrayOf(secret.toByte()) + plaintext

    override fun open(ciphertext: ByteArray): ByteArray {
        require(ciphertext.isNotEmpty() && ciphertext[0] == secret.toByte()) { "rejected" }
        return ciphertext.copyOfRange(1, ciphertext.size)
    }
}
