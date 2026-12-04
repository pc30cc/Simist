package com.example.simcompanion.protocol

/*
 * The handshake of an L2CAP channel session (LINK.md 5.3; ADR-0008 PROPOSED): mode 3 CHANNEL =
 * Noise_KK_25519_ChaChaPoly_SHA256 with the pinned static keys, companion initiator, prologue = ChannelPrologue.
 * All cryptography is in the secure-session library, reached through [ChannelKeyring]; this file only moves the
 * handshake messages (one LS1 record each, bare Noise messages, empty payloads) and builds the channel's
 * SecureSession. Mirrors ChannelAuthenticator.swift.
 */

/** Hands out KK handshakes with this side's static key and the pinned peer key (a channel-only keyring). */
interface ChannelKeyring {
    /** A KK handshake over [prologue], or null when no peer key is pinned or the private key cannot be read. */
    fun newChannelHandshake(initiator: Boolean, prologue: ByteArray): NoiseHandshakeEngine?
}

/** One channel handshake in progress. */
interface ChannelHandshake {
    /** One LS1 record received on the channel before the handshake finished. */
    fun onRecord(record: ByteArray)

    /** Abandons the handshake (channel closed, offer expired, control session ended). */
    fun cancel()
}

sealed interface ChannelHandshakeResult {
    /** [session] is the channel's own record protection; its id is the first 16 bytes of the channel's handshake hash. */
    class Success(val session: SecureSession) : ChannelHandshakeResult
    data class Failure(val reason: String) : ChannelHandshakeResult
}

class ChannelAuthenticator(private val keyring: ChannelKeyring) {
    /**
     * Starts the handshake of the channel bound to [controlSessionId], [offerId] and [purpose]. [send] writes one LS1
     * record; [done] is called once. On success the caller switches its [StreamDeframer] to the full record limit
     * before it feeds the next bytes, and the companion sends `l2cap_bind` as the first sealed record.
     */
    fun start(
        initiator: Boolean,
        controlSessionId: ByteArray,
        offerId: ByteArray,
        purpose: Int,
        send: (ByteArray) -> Unit,
        done: (ChannelHandshakeResult) -> Unit,
    ): ChannelHandshake = Run(initiator, send, done).also { it.begin(ChannelPrologue.build(controlSessionId, offerId, purpose)) }

    private inner class Run(
        private val initiator: Boolean,
        private val send: (ByteArray) -> Unit,
        private val done: (ChannelHandshakeResult) -> Unit,
    ) : ChannelHandshake {
        private var engine: NoiseHandshakeEngine? = null
        private var over = false

        fun begin(prologue: ChannelPrologueResult) {
            step {
                if (prologue !is ChannelPrologueResult.Built) {
                    return@step fail("no channel prologue: ${(prologue as ChannelPrologueResult.Rejected).error}")
                }
                val e = keyring.newChannelHandshake(initiator, prologue.prologue) ?: return@step fail("no keys for CHANNEL")
                engine = e
                if (initiator) send(e.writeMessage(EMPTY))
            }
        }

        override fun onRecord(record: ByteArray) {
            if (over) return
            step {
                val e = engine ?: return@step fail("no handshake")
                if (e.readMessage(record).isNotEmpty()) return@step fail("unexpected handshake payload")
                if (!e.isFinished()) send(e.writeMessage(EMPTY))
                if (e.isFinished()) complete(e)
            }
        }

        override fun cancel() {
            over = true
            engine?.close()
            engine = null
        }

        private fun complete(e: NoiseHandshakeEngine) {
            val id = e.handshakeHash().copyOf(ProtocolLimits.SESSION_ID_BYTES)
            val t = e.intoTransport()
            engine = null
            over = true
            done(
                ChannelHandshakeResult.Success(
                    SecureSession(
                        id,
                        authenticated = true,
                        seal = { p -> try { t.seal(p) } catch (_: Exception) { null } },
                        open = { c -> try { t.open(c) } catch (_: Exception) { null } },
                        close = { t.close() },
                    ),
                ),
            )
        }

        private fun step(body: () -> Unit) {
            try {
                body()
            } catch (ex: Exception) {
                fail("noise ${ex.javaClass.simpleName}")
            }
        }

        private fun fail(reason: String) {
            if (over) return
            over = true
            engine?.close()
            engine = null
            done(ChannelHandshakeResult.Failure(reason))
        }
    }

    private companion object {
        val EMPTY = ByteArray(0)
    }
}
