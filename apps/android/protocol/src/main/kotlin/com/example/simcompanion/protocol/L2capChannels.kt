package com.example.simcompanion.protocol

import com.example.simcompanion.protocol.v1.Channel
import com.example.simcompanion.protocol.v1.Direction
import com.example.simcompanion.protocol.v1.Envelope
import com.example.simcompanion.protocol.v1.L2capBind
import com.example.simcompanion.protocol.v1.L2capOffer
import com.example.simcompanion.protocol.v1.L2capPurpose
import com.example.simcompanion.protocol.v1.L2capRelease
import com.example.simcompanion.protocol.v1.L2capReleaseReason
import com.example.simcompanion.protocol.v1.PeerRole
import com.google.protobuf.ByteString

/*
 * L2CAP channel managers (ADR-0008 PROPOSED; LINK.md 5.3; WS-W). Pure and host-tested: the clock, the random source,
 * the platform's channel streams, the control sender and the channel keyring are injected. Every call and every
 * callback runs on one serialized context (the gateway's link Handler thread, the iPhone's main queue); the platform
 * adapters post their callbacks there. Mirrors L2capChannels.swift.
 *
 * Gateway: offer (a listener is open only while its offer lives), accept, channel KK as responder, bind check,
 * records of the channel's purpose, release, expiry, end with the control session.
 * Companion: offer check, open, channel KK as initiator with the pinned keys, bind, records, release.
 * A channel failure never ends the control session: the managers only send l2cap_offer / l2cap_release on control.
 * The private key is read by the keyring once per channel handshake (D19 item 4) and never kept here.
 */

/**
 * One L2CAP CoC channel's LS1 record stream, from the platform adapter (Android `L2capStreamChannel`, iOS
 * `L2CAPChannelTransport`). Calls and callbacks run on the manager's context.
 */
interface ChannelStream {
    /** Starts delivering: [onRecord] for each LS1 record, [onClosed] once (null: clean end of the stream; else why). */
    fun start(onRecord: (ByteArray) -> Unit, onClosed: (String?) -> Unit)

    /** The channel handshake finished: LS1 accepts records up to max_record_bytes from now on. */
    fun handshakeFinished()

    /** Queues one record as an LS1 frame; false when refused (the stream then closes and reports [start]'s onClosed). */
    fun send(record: ByteArray): Boolean

    /** Closes the stream; no callback follows. */
    fun close()

    /** Diagnostics only (e.g. the LE CoC MTU when the platform shows it); never key material. */
    fun describe(): String? = null

    /**
     * Frames queued in the stream and not yet fully written, the one being written included (FRAMING.md 7.7: a media
     * sender waits while this is high instead of overflowing the stream). Bytes the platform already took are not
     * counted.
     */
    val pendingSends: Int get() = 0
}

/** Sends one envelope body on the GATT control session (LinkDriver.send(CONTROL, fill)); false when not READY. */
fun interface ControlSender {
    fun send(fill: (Envelope.Builder) -> Unit): Boolean
}

/** Why a channel ended, reported once through [ChannelHandler.onClosed]. */
class ChannelEnd(val reason: L2capReleaseReason, val byPeer: Boolean, val detail: String) {
    val reasonName: String get() = reason.name.removePrefix("L2CAP_RELEASE_REASON_")

    override fun toString(): String = "$reasonName${if (byPeer) " by peer" else ""} ($detail)"
}

/** The API other workstreams use (WS-A's media pump, later bulk sync): one channel of one purpose. */
interface L2capChannel {
    val purpose: ChannelPurpose
    val offerId: ByteArray

    /** True once the bind succeeded (gateway) or was sent (companion); [send] works only then. */
    val bound: Boolean

    /**
     * Seals [record] with the channel's own cipher state and queues it. False when the channel is not bound, the record
     * cannot be sealed (larger than a Noise message) or the stream refused it (then the channel closes).
     */
    fun send(record: ByteArray): Boolean

    /** Ends the channel: `l2cap_release{NOT_NEEDED}` on control, then the stream closes. Idempotent. */
    fun release()

    /** The stream's [ChannelStream.pendingSends] while the channel is bound, else 0 (FRAMING.md 7.7). */
    val sendBacklog: Int get() = 0
}

/** Callbacks of one channel, on the manager's context. */
interface ChannelHandler {
    fun onBound(channel: L2capChannel) {}
    fun onRecord(channel: L2capChannel, record: ByteArray)
    fun onClosed(channel: L2capChannel, end: ChannelEnd)
}

/**
 * The channel keyring over the control session's keyring: a channel handshake is the keyring's RECONNECT, i.e.
 * Noise KK with the pinned peer, over the channel prologue (LINK.md 5.3). Both apps' keyrings (GatewayNoiseKeyring,
 * CompanionNoiseKeyring) read the static private key for each such handshake and zero their copy once the handshake
 * object exists (D19 item 4); a RECONNECT has no pairing-window side effect, and nothing here reports a channel
 * failure to the keyring, so a failed channel is never counted against a pairing window and never changes a pin.
 * Null (no pin, key unreadable) refuses the channel.
 */
class ControlChannelKeyring(private val control: NoiseKeyring) : ChannelKeyring {
    override fun newChannelHandshake(initiator: Boolean, prologue: ByteArray): NoiseHandshakeEngine? =
        control.newHandshake(NoiseMode.RECONNECT, initiator, prologue)
}

/** The bind envelope: EV1 with the control session's id, on the purpose's LF1 channel, sequence 1 of the channel. */
internal object ChannelEnvelopes {
    fun bind(sessionId: ByteArray, minor: Int, offer: ReceivedOffer, bindOfferId: ByteArray, messageId: ByteArray, sentMs: Long): ByteArray =
        Envelope.newBuilder()
            .setProtocolMajor(ProtocolVersion.MAJOR)
            .setProtocolMinor(minor)
            .setMessageId(ByteString.copyFrom(messageId))
            .setSessionId(ByteString.copyFrom(sessionId))
            .setDirection(Direction.DIRECTION_COMPANION_TO_GATEWAY)
            .setChannel(Channel.forNumber(offer.purpose.channel.wire))
            .setSequence(1)
            .setSentSessionMs(maxOf(0L, sentMs))
            .setL2CapBind(
                L2capBind.newBuilder()
                    .setOfferId(ByteString.copyFrom(bindOfferId))
                    .setPurpose(L2capPurpose.forNumber(offer.purpose.wire)),
            )
            .build()
            .toByteArray()
}

private fun ByteArray.hexKey(): String = joinToString("") { "%02x".format(it) }

/** First 4 bytes of an offer id, for log lines (an offer id is not a key). */
internal fun shortId(id: ByteArray): String = id.copyOf(minOf(4, id.size)).hexKey()

private fun reasonName(r: L2capReleaseReason) = r.name.removePrefix("L2CAP_RELEASE_REASON_")

private fun releaseBody(offerId: ByteArray, reason: L2capReleaseReason): (Envelope.Builder) -> Unit = {
    it.setL2CapRelease(L2capRelease.newBuilder().setOfferId(ByteString.copyFrom(offerId)).setReason(reason))
}

// ------------------------------------------------------------------------------------------------------------------
// Gateway
// ------------------------------------------------------------------------------------------------------------------

/** The gateway's LE CoC listeners (Android `listenUsingInsecureL2capChannel`). */
interface L2capServerPort {
    sealed interface Listen {
        class Listening(val server: L2capServer) : Listen
        data class Failed(val reason: String) : Listen
    }

    /** Opens one listener; the manager closes it when its offer is used, expires, is released or the session ends. */
    fun listen(): Listen
}

/** One listener with its stack-assigned PSM. */
interface L2capServer {
    val psm: Int

    /**
     * Waits for one connection for at most [timeoutMs]; the server socket closes after that accept, whatever happened.
     * Exactly one callback runs, on the manager's context, unless [close] was called first.
     */
    fun acceptOne(timeoutMs: Long, onAccepted: (ChannelStream) -> Unit, onFailed: (String) -> Unit)

    fun close()
}

class L2capGatewayChannels(
    private val clock: LinkClock,
    random: (Int) -> ByteArray,
    private val keyring: ChannelKeyring,
    private val servers: L2capServerPort,
    private val control: ControlSender,
    private val log: (String) -> Unit = {},
) {
    sealed interface OpenResult {
        class Offered(val channel: L2capChannel) : OpenResult
        data class Failed(val reason: String) : OpenResult
    }

    private enum class State { OFFERED, HANDSHAKE, AWAIT_BIND, BOUND, CLOSED }

    private val book = L2capOfferBook(clock::nowMs, random)
    private var sessionId: ByteArray? = null
    private var minor = 0
    private val channels = LinkedHashMap<String, GatewayChannel>()
    private var expiryTimer: LinkTimer? = null

    /** A control session is running (between [startSession] and [endSession]). */
    val active: Boolean get() = sessionId != null

    /** Listeners still open (each belongs to a live offer). */
    val openListeners: Int get() = channels.values.count { it.server != null }

    /** Channels not yet closed (offered, handshaking, waiting for the bind, bound). */
    val liveChannels: Int get() = channels.size

    /** A bound channel exists: "in use" for session renewal (LINK.md 5.3). The gateway's driver does not renew. */
    fun inUse(): Boolean = book.inUse()

    /** The control session is READY with [controlSessionId] and the agreed protocol minor. */
    fun startSession(controlSessionId: ByteArray, agreedMinor: Int) {
        require(controlSessionId.size == ProtocolLimits.SESSION_ID_BYTES) { "control session id must be 16 bytes" }
        if (sessionId != null) endSession()
        sessionId = controlSessionId.copyOf()
        minor = agreedMinor
        book.startSession()
    }

    /** The control session ended: every listener and channel closes (SESSION_ENDED, no release: control is gone). */
    fun endSession() {
        val sid = sessionId ?: return
        expiryTimer?.cancel()
        expiryTimer = null
        val all = channels.values.toList()
        for (c in all) c.finish(ChannelEnd(L2capReleaseReason.L2CAP_RELEASE_REASON_SESSION_ENDED, false, "control session ended"), sendRelease = false)
        book.endSession()
        channels.clear()
        sessionId = null
        sid.fill(0)
    }

    /**
     * Offers a channel of [purpose] valid for [validForMs]: opens one listener, records the offer and sends
     * `l2cap_offer` on control. [handler] hears the bind, the records and the end.
     */
    fun open(purpose: ChannelPurpose, validForMs: Int, handler: ChannelHandler): OpenResult {
        if (sessionId == null) return OpenResult.Failed("no control session")
        if (minor < CatalogueLimits.PROTOCOL_MINOR) return OpenResult.Failed("agreed minor $minor has no l2cap_offer")
        val server = when (val l = servers.listen()) {
            is L2capServerPort.Listen.Listening -> l.server
            is L2capServerPort.Listen.Failed -> return OpenResult.Failed("listen failed: ${l.reason}")
        }
        val offer = when (val r = book.open(purpose.wire, server.psm, validForMs)) {
            is OfferOpenResult.Opened -> r.offer
            is OfferOpenResult.Refused -> {
                server.close()
                return OpenResult.Failed("offer refused: ${r.refusal}")
            }
        }
        val c = GatewayChannel(offer, handler, server)
        channels[offer.offerId.hexKey()] = c
        server.acceptOne(validForMs.toLong(), { s -> c.accepted(s) }, { why -> c.listenerEnded(why) })
        val sent = control.send {
            it.setL2CapOffer(
                L2capOffer.newBuilder()
                    .setOfferId(ByteString.copyFrom(offer.offerId))
                    .setPsm(offer.psm)
                    .setPurpose(L2capPurpose.forNumber(purpose.wire))
                    .setValidForMs(validForMs),
            )
        }
        if (!sent) {
            c.drop()
            return OpenResult.Failed("l2cap_offer not sent: control not ready")
        }
        log("L2CAP offer sent purpose=${purpose.name} psm=${offer.psm} valid_ms=$validForMs offer=${shortId(offer.offerId)}")
        armExpiry()
        return OpenResult.Offered(c)
    }

    /** `l2cap_*` bodies received on control; true when consumed here. */
    fun onEnvelope(e: Envelope): Boolean {
        when (e.bodyCase) {
            Envelope.BodyCase.L2CAP_RELEASE -> {
                val id = e.l2CapRelease.offerId.toByteArray()
                val c = channels[id.hexKey()]
                if (c == null) {
                    log("L2CAP release from the companion for no live channel (offer=${shortId(id)}, ${reasonName(e.l2CapRelease.reason)}): ignored")
                } else {
                    c.finish(ChannelEnd(e.l2CapRelease.reason, true, "l2cap_release from the companion"), sendRelease = false)
                }
            }
            Envelope.BodyCase.L2CAP_BIND -> log("L2CAP bind on control ignored: a bind is the first record on its channel")
            Envelope.BodyCase.L2CAP_OFFER -> log("L2CAP offer from the companion ignored")
            else -> return false
        }
        return true
    }

    private fun armExpiry() {
        expiryTimer?.cancel()
        expiryTimer = null
        val next = book.nextExpiry() ?: return
        expiryTimer = clock.schedule(maxOf(0L, next - clock.nowMs())) { onExpiry() }
    }

    private fun onExpiry() {
        expiryTimer = null
        if (sessionId == null) return
        for (o in book.expire()) {
            channels[o.offerId.hexKey()]?.finish(
                ChannelEnd(L2capReleaseReason.L2CAP_RELEASE_REASON_EXPIRED, false, "offer expired before the bind"),
                sendRelease = true,
            )
        }
        armExpiry()
    }

    private inner class GatewayChannel(
        private val offer: ChannelOffer,
        private val handler: ChannelHandler,
        var server: L2capServer?,
    ) : L2capChannel {
        private var state = State.OFFERED
        private val id = offer.offerId
        private var stream: ChannelStream? = null
        private var handshake: ChannelHandshake? = null
        private var session: SecureSession? = null
        private var receiver: EnvelopeReceiver? = null

        override val purpose: ChannelPurpose get() = offer.purpose
        override val offerId: ByteArray get() = id.copyOf()
        override val bound: Boolean get() = state == State.BOUND
        override val sendBacklog: Int get() = if (state == State.BOUND) stream?.pendingSends ?: 0 else 0

        fun accepted(s: ChannelStream) {
            if (state != State.OFFERED) return s.close()
            server = null // the adapter closed the server socket after its one accept
            val sid = sessionId ?: return s.close()
            stream = s
            state = State.HANDSHAKE
            log("L2CAP channel accepted purpose=${purpose.name} offer=${shortId(id)}${s.describe()?.let { " $it" } ?: ""}")
            s.start({ r -> onStreamRecord(r) }, { why -> streamClosed(why) })
            val h = ChannelAuthenticator(keyring).start(false, sid, id, purpose.wire, { m -> s.send(m) }) { r -> handshakeDone(r) }
            if (state == State.HANDSHAKE) handshake = h else h.cancel()
        }

        fun listenerEnded(why: String) {
            if (state != State.OFFERED) return
            server = null
            val expired = offerExpired(clock.nowMs(), offer.openedAt, offer.validForMs)
            finish(
                ChannelEnd(
                    if (expired) L2capReleaseReason.L2CAP_RELEASE_REASON_EXPIRED else L2capReleaseReason.L2CAP_RELEASE_REASON_OPEN_FAILED,
                    false,
                    "listener ended without a channel: $why",
                ),
                sendRelease = true,
            )
        }

        private fun handshakeDone(r: ChannelHandshakeResult) {
            handshake = null
            if (state != State.HANDSHAKE) {
                if (r is ChannelHandshakeResult.Success) r.session.close()
                return
            }
            when (r) {
                is ChannelHandshakeResult.Success -> {
                    val sid = sessionId ?: return r.session.close()
                    session = r.session
                    stream?.handshakeFinished()
                    receiver = EnvelopeReceiver(PeerRole.PEER_ROLE_ANDROID_GATEWAY, sid)
                    state = State.AWAIT_BIND
                    log("L2CAP channel handshake done purpose=${purpose.name} offer=${shortId(id)}")
                }
                is ChannelHandshakeResult.Failure ->
                    fail(L2capReleaseReason.L2CAP_RELEASE_REASON_OPEN_FAILED, "channel handshake failed: ${r.reason}")
            }
        }

        private fun onStreamRecord(r: ByteArray) {
            when (state) {
                State.HANDSHAKE -> handshake?.onRecord(r)
                State.AWAIT_BIND -> bindRecord(r)
                State.BOUND -> {
                    val plain = session?.open(r)
                        ?: return fail(L2capReleaseReason.L2CAP_RELEASE_REASON_OPEN_FAILED, "record failed authentication")
                    handler.onRecord(this, plain)
                }
                State.OFFERED, State.CLOSED -> Unit
            }
        }

        private fun bindRecord(r: ByteArray) {
            val plain = session?.open(r) ?: return refuseBind("first record failed authentication")
            val e = when (val v = receiver?.accept(purpose.channel.wire, plain)) {
                is EnvelopeVerdict.Accepted -> v.envelope
                is EnvelopeVerdict.RejectedMessage -> return refuseBind("first record rejected: EV1 ${v.reason} ${v.field}")
                is EnvelopeVerdict.RejectedFatal -> return refuseBind("first record rejected: EV1 ${v.reason}")
                null -> return refuseBind("no receiver")
            }
            if (e.bodyCase != Envelope.BodyCase.L2CAP_BIND) return refuseBind("first record is ${e.bodyCase}, not l2cap_bind")
            when (val b = book.bind(id, e.l2CapBind.offerId.toByteArray(), e.l2CapBind.purposeValue)) {
                is BindResult.Bound -> {
                    state = State.BOUND
                    log("L2CAP channel bound purpose=${purpose.name} offer=${shortId(id)}")
                    armExpiry()
                    handler.onBound(this)
                }
                is BindResult.Refused -> finish(ChannelEnd(b.releaseReason, false, "bind refused: ${b.refusal}"), sendRelease = true)
            }
        }

        /** A first record that is not a valid bind uses the offer up (single use) and refuses the channel. */
        private fun refuseBind(detail: String) = fail(L2capReleaseReason.L2CAP_RELEASE_REASON_BIND_REFUSED, detail)

        private fun streamClosed(why: String?) {
            if (state == State.CLOSED) return
            stream = null
            fail(L2capReleaseReason.L2CAP_RELEASE_REASON_OPEN_FAILED, "stream ended without l2cap_release: ${why ?: "clean end"}")
        }

        private fun fail(reason: L2capReleaseReason, detail: String) = finish(ChannelEnd(reason, false, detail), sendRelease = true)

        override fun send(record: ByteArray): Boolean {
            if (state != State.BOUND) return false
            val sealed = session?.seal(record) ?: return false
            if (stream?.send(sealed) != true) {
                fail(L2capReleaseReason.L2CAP_RELEASE_REASON_OPEN_FAILED, "send refused by the stream")
                return false
            }
            return true
        }

        override fun release() {
            if (state == State.CLOSED) return
            finish(ChannelEnd(L2capReleaseReason.L2CAP_RELEASE_REASON_NOT_NEEDED, false, "released"), sendRelease = true)
        }

        /** Cleanup of an offer that was never sent (no callback: open() reports the failure). */
        fun drop() {
            state = State.CLOSED
            channels.remove(id.hexKey())
            server?.close()
            server = null
            book.release(id)
        }

        fun finish(end: ChannelEnd, sendRelease: Boolean) {
            if (state == State.CLOSED) return
            state = State.CLOSED
            channels.remove(id.hexKey())
            handshake?.cancel()
            handshake = null
            server?.close()
            server = null
            if (sessionId != null) book.release(id)
            if (sendRelease && sessionId != null) control.send(releaseBody(id, end.reason))
            stream?.close()
            stream = null
            session?.let {
                try {
                    it.close()
                } catch (_: Exception) {
                    // freeing must never break the teardown
                }
            }
            session = null
            receiver = null
            log("L2CAP channel closed purpose=${purpose.name} offer=${shortId(id)} $end${if (sendRelease && sessionId != null) " (l2cap_release sent)" else ""}")
            handler.onClosed(this, end)
        }
    }
}

// ------------------------------------------------------------------------------------------------------------------
// Companion
// ------------------------------------------------------------------------------------------------------------------

/** The companion's way to open an L2CAP channel on the control link's peripheral (iOS `openL2CAPChannel`). */
interface L2capConnectPort {
    /**
     * Opens a channel to [psm]; [done] runs once on the manager's context with the stream, or null and why. After
     * [ConnectAttempt.cancel] a channel that opens anyway is closed by the port and [done] does not run.
     */
    fun connect(psm: Int, done: (ChannelStream?, String?) -> Unit): ConnectAttempt
}

fun interface ConnectAttempt {
    fun cancel()
}

class L2capCompanionChannels(
    private val clock: LinkClock,
    private val random: (Int) -> ByteArray,
    private val keyring: ChannelKeyring,
    private val connector: L2capConnectPort,
    private val control: ControlSender,
    private val log: (String) -> Unit = {},
) {
    private enum class State { CONNECTING, HANDSHAKE, BOUND, CLOSED }

    private val check = L2capOfferCheck(clock::nowMs)
    private val acceptors = HashMap<ChannelPurpose, (ReceivedOffer) -> ChannelHandler?>()
    private var sessionId: ByteArray? = null
    private var minor = 0
    private var sessionStartMs = 0L
    private val channels = LinkedHashMap<String, CompanionChannel>()
    private var testPrologueOfferId: ByteArray? = null

    /** The app is in front. While false no channel is opened or kept (ADR-0008 decision 7: no keepalive), except a kept MEDIA channel ([keepInBackground]). */
    var foreground: Boolean = true
        private set

    /** Purposes whose channel is kept, and whose offer is accepted, while the app is in the background: MEDIA at most. */
    private val keptInBackground = HashSet<ChannelPurpose>()

    val liveChannels: Int get() = channels.size

    /** A channel from a taken offer is open (LINK.md 5.3): the companion's renewal policy defers while true. */
    fun inUse(): Boolean = check.inUse()

    /**
     * Accept offers of [purpose]: [acceptor] returns the handler of the new channel, or null to decline
     * (`l2cap_release{NOT_NEEDED}`). Without an acceptor every offer of the purpose is declined.
     */
    fun setAcceptor(purpose: ChannelPurpose, acceptor: ((ReceivedOffer) -> ChannelHandler?)?) {
        if (acceptor == null) acceptors.remove(purpose) else acceptors[purpose] = acceptor
    }

    /**
     * The app went to the background (false) or came to the front (true). Going back releases every channel except a
     * channel of a purpose kept by [keepInBackground].
     */
    fun setForeground(inFront: Boolean) {
        foreground = inFront
        if (inFront) return
        for (c in channels.values.toList()) {
            if (c.purpose in keptInBackground) continue
            c.finish(ChannelEnd(L2capReleaseReason.L2CAP_RELEASE_REASON_NOT_NEEDED, false, "app in the background"), sendRelease = true)
        }
    }

    /**
     * ADR-0008 decision 7, amendment of 2026-12-04: while [keep] is true the channel of [purpose] is kept, and an offer
     * of it accepted, while the app is in the background. Only [ChannelPurpose.MEDIA] can be kept (false for any other
     * purpose, which changes nothing): the iPhone app sets it while a CallKit call is up, so the call's audio survives a
     * locked screen, and clears it when the call ends. Clearing it in the background releases that channel at once.
     */
    fun keepInBackground(purpose: ChannelPurpose, keep: Boolean): Boolean {
        if (purpose != ChannelPurpose.MEDIA) return false
        if (keep) {
            keptInBackground += purpose
            return true
        }
        keptInBackground -= purpose
        if (!foreground) {
            for (c in channels.values.filter { it.purpose == purpose }) {
                c.finish(ChannelEnd(L2capReleaseReason.L2CAP_RELEASE_REASON_NOT_NEEDED, false, "app in the background"), sendRelease = true)
            }
        }
        return true
    }

    /** Whether a channel of [purpose] is kept in the background now ([keepInBackground]). */
    fun keptInBackground(purpose: ChannelPurpose): Boolean = purpose in keptInBackground

    /**
     * Debug probe only (lk1-l2cap-run.sh, "stale offer"): the next channel handshake and bind name [offerId] instead
     * of the offer taken, so the gateway must refuse the channel at message 1. Never used outside the debug probe.
     */
    fun useOfferIdOnceForTest(offerId: ByteArray) {
        testPrologueOfferId = offerId.copyOf()
    }

    fun startSession(controlSessionId: ByteArray, agreedMinor: Int) {
        require(controlSessionId.size == ProtocolLimits.SESSION_ID_BYTES) { "control session id must be 16 bytes" }
        if (sessionId != null) endSession()
        sessionId = controlSessionId.copyOf()
        minor = agreedMinor
        sessionStartMs = clock.nowMs()
        check.startSession()
    }

    fun endSession() {
        val sid = sessionId ?: return
        for (c in channels.values.toList()) {
            c.finish(ChannelEnd(L2capReleaseReason.L2CAP_RELEASE_REASON_SESSION_ENDED, false, "control session ended"), sendRelease = false)
        }
        channels.clear()
        check.endSession()
        sessionId = null
        sid.fill(0)
    }

    /** `l2cap_*` bodies received on control; true when consumed here. */
    fun onEnvelope(e: Envelope): Boolean {
        when (e.bodyCase) {
            Envelope.BodyCase.L2CAP_OFFER -> onOffer(e.l2CapOffer)
            Envelope.BodyCase.L2CAP_RELEASE -> {
                val id = e.l2CapRelease.offerId.toByteArray()
                val c = channels[id.hexKey()]
                if (c != null) {
                    c.finish(ChannelEnd(e.l2CapRelease.reason, true, "l2cap_release from the gateway"), sendRelease = false)
                } else if (check.release(id)) {
                    log("L2CAP offer=${shortId(id)} released by the gateway before use (${reasonName(e.l2CapRelease.reason)})")
                } else {
                    log("L2CAP release from the gateway for no live channel (offer=${shortId(id)}, ${reasonName(e.l2CapRelease.reason)}): ignored")
                }
            }
            Envelope.BodyCase.L2CAP_BIND -> log("L2CAP bind from the gateway ignored")
            else -> return false
        }
        return true
    }

    private fun onOffer(o: L2capOffer) {
        val id = o.offerId.toByteArray()
        val offer = when (val r = check.receive(id, o.psm, o.purposeValue, o.validForMs)) {
            is OfferCheckResult.Accepted -> r.offer
            is OfferCheckResult.Rejected -> return log("L2CAP offer rejected: ${r.rejection}")
        }
        log("L2CAP offer received purpose=${offer.purpose.name} psm=${offer.psm} valid_ms=${offer.validForMs} offer=${shortId(id)}")
        val declined = when {
            !foreground && offer.purpose !in keptInBackground -> "app in the background"
            channels.values.any { it.purpose == offer.purpose } -> "a channel of this purpose is open"
            acceptors[offer.purpose] == null -> "no user of this purpose"
            else -> null
        }
        val handler = if (declined == null) acceptors[offer.purpose]?.invoke(offer) else null
        if (handler == null) {
            check.release(id)
            control.send(releaseBody(id, L2capReleaseReason.L2CAP_RELEASE_REASON_NOT_NEEDED))
            return log("L2CAP offer=${shortId(id)} declined: ${declined ?: "the user declined"} (l2cap_release NOT_NEEDED sent)")
        }
        when (val t = check.take(id)) {
            is OfferTakeResult.Taken -> CompanionChannel(t.offer, handler).also { channels[id.hexKey()] = it }.connect()
            is OfferTakeResult.Refused -> log("L2CAP offer=${shortId(id)} not used: ${t.refusal}")
        }
    }

    private inner class CompanionChannel(private val offer: ReceivedOffer, private val handler: ChannelHandler) : L2capChannel {
        private var state = State.CONNECTING
        private val id = offer.offerId
        private var attempt: ConnectAttempt? = null
        private var deadline: LinkTimer? = null
        private var stream: ChannelStream? = null
        private var handshake: ChannelHandshake? = null
        private var session: SecureSession? = null

        override val purpose: ChannelPurpose get() = offer.purpose
        override val offerId: ByteArray get() = id.copyOf()
        override val bound: Boolean get() = state == State.BOUND
        override val sendBacklog: Int get() = if (state == State.BOUND) stream?.pendingSends ?: 0 else 0

        fun connect() {
            // Connect, handshake and bind before the offer dies on this side's clock.
            deadline = clock.schedule(maxOf(0L, offer.deadline - clock.nowMs())) {
                deadline = null
                if (state != State.BOUND) {
                    fail(L2capReleaseReason.L2CAP_RELEASE_REASON_EXPIRED, "offer expired before the bind")
                }
            }
            log("L2CAP opening channel purpose=${purpose.name} psm=${offer.psm} offer=${shortId(id)}")
            val a = connector.connect(offer.psm) { s, why -> opened(s, why) }
            if (state == State.CONNECTING) attempt = a else a.cancel()
        }

        private fun opened(s: ChannelStream?, why: String?) {
            attempt = null
            if (state != State.CONNECTING) return s?.close() ?: Unit
            if (s == null) return fail(L2capReleaseReason.L2CAP_RELEASE_REASON_OPEN_FAILED, "open failed: ${why ?: "no channel"}")
            val sid = sessionId ?: return s.close()
            stream = s
            state = State.HANDSHAKE
            log("L2CAP channel open purpose=${purpose.name} offer=${shortId(id)}${s.describe()?.let { " $it" } ?: ""}")
            s.start({ r -> onStreamRecord(r) }, { w -> streamClosed(w) })
            val named = testPrologueOfferId?.also { testPrologueOfferId = null }
            if (named != null) log("L2CAP debug probe: this handshake names offer=${shortId(named)} (stale), not the offer taken")
            val h = ChannelAuthenticator(keyring).start(true, sid, named ?: id, purpose.wire, { m -> s.send(m) }) { r -> handshakeDone(r, named ?: id) }
            if (state == State.HANDSHAKE) handshake = h else h.cancel()
        }

        private fun handshakeDone(r: ChannelHandshakeResult, bindOfferId: ByteArray) {
            handshake = null
            if (state != State.HANDSHAKE) {
                if (r is ChannelHandshakeResult.Success) r.session.close()
                return
            }
            val s = stream
            val sid = sessionId
            when {
                r is ChannelHandshakeResult.Failure -> fail(L2capReleaseReason.L2CAP_RELEASE_REASON_OPEN_FAILED, "channel handshake failed: ${r.reason}")
                s == null || sid == null -> (r as ChannelHandshakeResult.Success).session.close()
                else -> {
                    r as ChannelHandshakeResult.Success
                    session = r.session
                    s.handshakeFinished()
                    val bind = ChannelEnvelopes.bind(sid, minor, offer, bindOfferId, random(ProtocolLimits.MESSAGE_ID_BYTES), clock.nowMs() - sessionStartMs)
                    val sealed = r.session.seal(bind)
                    if (sealed == null || !s.send(sealed)) {
                        return fail(L2capReleaseReason.L2CAP_RELEASE_REASON_OPEN_FAILED, "bind not sent")
                    }
                    state = State.BOUND
                    deadline?.cancel()
                    deadline = null
                    log("L2CAP channel handshake done, bind sent purpose=${purpose.name} offer=${shortId(id)}")
                    handler.onBound(this)
                }
            }
        }

        private fun onStreamRecord(r: ByteArray) {
            when (state) {
                State.HANDSHAKE -> handshake?.onRecord(r)
                State.BOUND -> {
                    val plain = session?.open(r)
                        ?: return fail(L2capReleaseReason.L2CAP_RELEASE_REASON_OPEN_FAILED, "record failed authentication")
                    handler.onRecord(this, plain)
                }
                State.CONNECTING, State.CLOSED -> Unit
            }
        }

        private fun streamClosed(why: String?) {
            if (state == State.CLOSED) return
            stream = null
            fail(L2capReleaseReason.L2CAP_RELEASE_REASON_OPEN_FAILED, "stream ended without l2cap_release: ${why ?: "clean end"}")
        }

        private fun fail(reason: L2capReleaseReason, detail: String) = finish(ChannelEnd(reason, false, detail), sendRelease = true)

        override fun send(record: ByteArray): Boolean {
            if (state != State.BOUND) return false
            val sealed = session?.seal(record) ?: return false
            if (stream?.send(sealed) != true) {
                fail(L2capReleaseReason.L2CAP_RELEASE_REASON_OPEN_FAILED, "send refused by the stream")
                return false
            }
            return true
        }

        override fun release() {
            if (state == State.CLOSED) return
            finish(ChannelEnd(L2capReleaseReason.L2CAP_RELEASE_REASON_NOT_NEEDED, false, "released"), sendRelease = true)
        }

        fun finish(end: ChannelEnd, sendRelease: Boolean) {
            if (state == State.CLOSED) return
            state = State.CLOSED
            channels.remove(id.hexKey())
            deadline?.cancel()
            deadline = null
            attempt?.cancel()
            attempt = null
            handshake?.cancel()
            handshake = null
            if (sessionId != null) check.release(id)
            if (sendRelease && sessionId != null) control.send(releaseBody(id, end.reason))
            stream?.close()
            stream = null
            session?.let {
                try {
                    it.close()
                } catch (_: Exception) {
                    // freeing must never break the teardown
                }
            }
            session = null
            log("L2CAP channel closed purpose=${purpose.name} offer=${shortId(id)} $end${if (sendRelease && sessionId != null) " (l2cap_release sent)" else ""}")
            handler.onClosed(this, end)
        }
    }
}
