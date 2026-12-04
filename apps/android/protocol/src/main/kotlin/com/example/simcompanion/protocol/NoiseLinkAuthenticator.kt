package com.example.simcompanion.protocol

import com.example.simcompanion.protocol.v1.PeerRole

/*
 * The LK1 AUTHENTICATE phase over a Noise handshake (ADR-0005 candidate A, PROPOSED; LINK.md 5.2).
 * All cryptography is in the secure-session library (packages/secure-session, a wrapper over snow);
 * this file only carries its handshake messages over LF1 and builds the SecureSession.
 */

/** Which handshake runs. The wire value is the first byte of the first handshake record. */
enum class NoiseMode(val wire: Int) {
    /** First pairing, Noise_XKpsk3: the companion knows the gateway's static key and the PSK (QR). */
    PAIRING(1),

    /** Reconnect with both static keys pinned, Noise_KK. */
    RECONNECT(2),
    ;

    companion object {
        fun fromWire(value: Int): NoiseMode? = entries.firstOrNull { it.wire == value }
    }
}

/** One handshake, as the secure-session binding runs it. Every method throws on any failure. */
interface NoiseHandshakeEngine {
    fun writeMessage(payload: ByteArray): ByteArray
    fun readMessage(message: ByteArray): ByteArray
    fun isFinished(): Boolean
    fun handshakeHash(): ByteArray

    /** Ends the handshake and returns its record protection; the engine is spent afterwards. */
    fun intoTransport(): NoiseTransport

    /** Abandons the handshake. */
    fun close()
}

/** Record protection after the handshake. Both methods throw on any failure. */
interface NoiseTransport {
    fun seal(plaintext: ByteArray): ByteArray
    fun open(ciphertext: ByteArray): ByteArray
}

/** This side's keys, pinned peer and PSK: which handshakes it can run. Supplied by the app. */
interface NoiseKeyring {
    /** Initiator only: [NoiseMode.RECONNECT] when the peer's key is pinned, else [NoiseMode.PAIRING]. */
    fun initiatorMode(): NoiseMode

    /** A new handshake for [mode], or null when this side cannot run it (no pinned key, no PSK). */
    fun newHandshake(mode: NoiseMode, initiator: Boolean, prologue: ByteArray): NoiseHandshakeEngine?

    /**
     * Called once per session, when this side first opens a record the peer sealed with the session's keys: the peer
     * has shown it holds the same keys (key confirmation). The PAIRING initiator must commit (pin the gateway) here and
     * not when its handshake finishes: in XKpsk3 the PSK enters at message 3, which the initiator itself writes, so a
     * finished handshake does not tell it whether the responder accepted the PSK. The responder learns that the
     * initiator holds the PSK and its static key when message 3 opens, so it may commit when its handshake finishes.
     */
    fun sessionConfirmed(mode: NoiseMode, initiator: Boolean) {}
}

/**
 * A [NoiseKeyring] that reports each handshake it is asked for: the mode, this side's role and whether it can run it.
 * Never reports key material. For diagnostics and device evidence.
 */
class ReportingNoiseKeyring(private val inner: NoiseKeyring, private val report: (String) -> Unit) : NoiseKeyring {
    override fun initiatorMode(): NoiseMode = inner.initiatorMode()

    override fun newHandshake(mode: NoiseMode, initiator: Boolean, prologue: ByteArray): NoiseHandshakeEngine? =
        inner.newHandshake(mode, initiator, prologue).also {
            report("Noise $mode as ${role(initiator)}${if (it == null) ": no keys for it" else ""}")
        }

    override fun sessionConfirmed(mode: NoiseMode, initiator: Boolean) {
        report("Noise $mode confirmed as ${role(initiator)}: first record from the peer opened")
        inner.sessionConfirmed(mode, initiator)
    }

    private fun role(initiator: Boolean) = if (initiator) "initiator" else "responder"
}

/**
 * [LinkAuthenticator] over [NoiseKeyring]. The companion (central) is the initiator.
 *
 * Wire: each handshake message is one CONTROL record. The first record is
 * `mode (1 byte) || Noise message 1`; later records are bare Noise messages; every handshake payload
 * is empty. The prologue is [PROLOGUE] followed by the mode byte, so a changed mode byte fails the
 * handshake. The session id is the first 16 bytes of the Noise handshake hash (equal on both
 * sides, different for every handshake). Any failure is definitive and the handshake state is dropped.
 * The first record of the session that opens calls [NoiseKeyring.sessionConfirmed] (once).
 */
class NoiseLinkAuthenticator(private val keyring: NoiseKeyring) : LinkAuthenticator {

    override fun start(
        localRole: PeerRole,
        send: (LinkFraming.Channel, ByteArray) -> Unit,
        done: (HandshakeResult) -> Unit,
    ): Handshake = Run(localRole == PeerRole.PEER_ROLE_IOS_COMPANION, send, done).also { it.begin() }

    private inner class Run(
        private val initiator: Boolean,
        private val send: (LinkFraming.Channel, ByteArray) -> Unit,
        private val done: (HandshakeResult) -> Unit,
    ) : Handshake {
        private var engine: NoiseHandshakeEngine? = null
        private var mode: NoiseMode? = null
        private var over = false

        fun begin() {
            if (!initiator) return
            step {
                val mode = keyring.initiatorMode()
                val e = keyring.newHandshake(mode, initiator = true, prologue(mode))
                    ?: return@step fail("no keys for ${mode.name}")
                engine = e
                this.mode = mode
                send(LinkFraming.Channel.CONTROL, byteArrayOf(mode.wire.toByte()) + e.writeMessage(EMPTY))
            }
        }

        override fun onRecord(channel: LinkFraming.Channel, record: ByteArray) {
            if (over) return
            if (channel != LinkFraming.Channel.CONTROL) return fail("handshake record on $channel")
            step {
                var e = engine
                var message = record
                if (e == null) {
                    // Responder: the first record names the mode.
                    if (initiator || record.isEmpty()) return@step fail("unexpected first record")
                    val mode = NoiseMode.fromWire(record[0].toInt() and 0xff) ?: return@step fail("unknown mode")
                    e = keyring.newHandshake(mode, initiator = false, prologue(mode))
                        ?: return@step fail("cannot run ${mode.name}")
                    engine = e
                    this.mode = mode
                    message = record.copyOfRange(1, record.size)
                }
                if (e.readMessage(message).isNotEmpty()) return@step fail("unexpected handshake payload")
                if (!e.isFinished()) send(LinkFraming.Channel.CONTROL, e.writeMessage(EMPTY))
                if (e.isFinished()) complete(e)
            }
        }

        override fun cancel() {
            over = true
            engine?.close()
            engine = null
        }

        private fun complete(e: NoiseHandshakeEngine) {
            val sessionId = e.handshakeHash().copyOf(ProtocolLimits.SESSION_ID_BYTES)
            val m = checkNotNull(mode)
            val t = e.intoTransport()
            engine = null
            over = true
            var confirmed = false
            done(
                HandshakeResult.Success(
                    SecureSession(
                        sessionId,
                        authenticated = true,
                        seal = { p -> try { t.seal(p) } catch (_: Exception) { null } },
                        open = { c ->
                            val p = try { t.open(c) } catch (_: Exception) { null }
                            if (p != null && !confirmed) {
                                confirmed = true
                                keyring.sessionConfirmed(m, initiator)
                            }
                            p
                        },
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
            done(HandshakeResult.Failure(reason))
        }
    }

    companion object {
        /** Prologue prefix (PROPOSED, ADR-0005 item 3); the mode byte follows it. */
        val PROLOGUE: ByteArray = "SimCompanion LK1 Noise v0".toByteArray(Charsets.US_ASCII)
        private val EMPTY = ByteArray(0)

        fun prologue(mode: NoiseMode): ByteArray = PROLOGUE + byteArrayOf(mode.wire.toByte())
    }
}
