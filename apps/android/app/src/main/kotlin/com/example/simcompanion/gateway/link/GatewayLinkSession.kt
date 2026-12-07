package com.example.simcompanion.gateway.link

import android.os.Handler
import android.os.SystemClock
import com.example.simcompanion.gateway.command.SessionCommands
import com.example.simcompanion.gateway.media.CallMediaController
import com.example.simcompanion.protocol.CapabilityReports
import com.example.simcompanion.protocol.ChannelPurpose
import com.example.simcompanion.protocol.ChannelKeyring
import com.example.simcompanion.protocol.L2capGatewayChannels
import com.example.simcompanion.protocol.L2capServerPort
import com.example.simcompanion.protocol.LinkFraming
import com.example.simcompanion.protocol.DevelopmentNoAuthentication
import com.example.simcompanion.protocol.LinkAuthenticator
import com.example.simcompanion.protocol.LinkClock
import com.example.simcompanion.protocol.LinkDriver
import com.example.simcompanion.protocol.LinkIndication
import com.example.simcompanion.protocol.LinkPort
import com.example.simcompanion.protocol.LinkState
import com.example.simcompanion.protocol.LinkTimer
import com.example.simcompanion.protocol.NegotiationOutcome
import com.example.simcompanion.protocol.UnitTransport
import com.example.simcompanion.protocol.v1.CapabilityReport
import com.example.simcompanion.protocol.v1.Envelope
import com.example.simcompanion.protocol.v1.PeerRole
import java.security.SecureRandom

/** [LinkClock] on one [Handler] thread; time is `elapsedRealtime`. */
class HandlerLinkClock(private val handler: Handler) : LinkClock {
    override fun nowMs(): Long = SystemClock.elapsedRealtime()

    override fun schedule(delayMs: Long, task: () -> Unit): LinkTimer {
        val r = Runnable(task)
        handler.postDelayed(r, delayMs)
        return LinkTimer { handler.removeCallbacks(r) }
    }
}

/**
 * The gateway's LK1 session over the GATT server (LINK.md section 5.1), development builds only.
 *
 * [authenticator] is either the B02 spike's Noise handshake over debug fixture keys
 * (NoiseLinkAuthenticator, ADR-0005 candidate A, PROPOSED) or [DevelopmentNoAuthentication], which
 * is NOT authentication: the driver then says the session is unauthenticated. The session exchanges only protocol control
 * messages (Hello, Capabilities, Ready, Ping/Pong, Close); catalogue bodies go to [commands] (WS-C), which exists only for
 * the stored pairing's authenticated sessions.
 *
 * Runs entirely on [handler]'s thread, like [GattServerTransport]. Each central subscription gets
 * its own [ConnectionUnits], so the driver can tell a superseded connection's callbacks apart.
 */
class GatewayLinkSession(
    private val handler: Handler,
    private val server: GattServerTransport,
    appVersion: String,
    capabilities: () -> List<CapabilityReport>,
    private val events: Events,
    authenticator: LinkAuthenticator = DevelopmentNoAuthentication,
    /**
     * The command router (WS-C, gateway/command): given only for sessions that authenticate with the stored pairing's
     * keyring; it also checks the authenticated flag and the pairing itself before running anything.
     */
    private val commands: SessionCommands? = null,
    /**
     * L2CAP channels (ADR-0008; WS-W): the channel keyring (ControlChannelKeyring over the session's Noise keyring) and
     * the listener port. Without both no channel is ever offered; with them, channels exist only next to an
     * authenticated control session.
     */
    channelKeyring: ChannelKeyring? = null,
    l2capServers: L2capServerPort? = null,
    /**
     * A call's audio over the MEDIA channel (WS-G): told when an authenticated session with channels is READY and when
     * it ends. Offers nothing on a build without a call audio port (development).
     */
    private val media: CallMediaController? = null,
) {
    interface Events {
        fun onStatus(state: LinkState, indication: LinkIndication?)
        fun onReady(major: UInt, minor: UInt, sendLimit: UInt, authenticated: Boolean)
        fun onLine(line: String)

        /** A PAIRING session reached READY: key confirmation done (LinkDriver.Listener.onPairingConfirmed). */
        fun onPairingConfirmed(code: String) {}
    }

    private var current: ConnectionUnits? = null

    /** Whether the driver was told of the central's link up, and whether it subscribed (EV-B04-BG-3 F12). */
    private val centralLinkUp = CentralLinkUp()

    /** READY (or DEGRADED) with an authenticated session: the only time a debug synthetic event may be sent. */
    private var authenticatedReady = false

    private val port = object : LinkPort {
        override fun startDiscovery() = server.setAdvertising(true)
        override fun stopDiscovery() = server.setAdvertising(false)
        override fun openConnection() {} // a peripheral waits for the central
        override fun closeConnection() {
            current?.detach()
            current = null
            centralLinkUp.closed() // nothing more is reported for this connection (LINK.md 5.1 "Gateway link up")
            server.disconnectCentral() // the drop of a refused central too (LINK.md section 6): cancel, service change
        }
        override fun eraseTrust() = events.onLine("revoke: no pairing material is stored by this development session")
    }

    private val driver: LinkDriver = LinkDriver(
        localRole = PeerRole.PEER_ROLE_ANDROID_GATEWAY,
        port = port,
        clock = HandlerLinkClock(handler),
        authenticator = authenticator,
        appVersion = appVersion,
        capabilities = {
            capabilities().also { events.onLine("LK1 local capabilities ${CapabilityReports.summary(it)}") }
        },
        restartDiscoveryWhenIdle = true,
        listener = object : LinkDriver.Listener {
            override fun onStatus(state: LinkState, indication: LinkIndication?) {
                // No channel outlives its control session (LINK.md 5.3): listeners and streams close, SESSION_ENDED.
                if (state != LinkState.READY && state != LinkState.DEGRADED) {
                    authenticatedReady = false
                    media?.onSessionEnded()
                    channels?.endSession()
                }
                commands?.onLinkState(state)
                events.onStatus(state, indication)
            }
            override fun onReady(agreed: NegotiationOutcome.Agreed, peerCapabilities: List<CapabilityReport>, authenticated: Boolean) {
                events.onLine("LK1 peer capabilities ${CapabilityReports.summary(peerCapabilities)}: ${LocalCapabilityReports.describe(peerCapabilities)}")
                authenticatedReady = authenticated
                val sid = driver.currentSessionId
                if (channels != null && authenticated && sid != null) {
                    channels.startSession(sid, agreed.minor.toInt())
                    media?.onSessionReady { validForMs, handler -> channels.open(ChannelPurpose.MEDIA, validForMs, handler) }
                }
                events.onReady(agreed.major, agreed.minor, agreed.sendMaxRecordBytes, authenticated)
                commands?.onReady(agreed.minor.toInt(), agreed.sendMaxRecordBytes.toLong(), authenticated)
            }
            override fun onEnvelope(envelope: Envelope) {
                if (channels?.onEnvelope(envelope) == true) return
                if (commands?.onEnvelope(envelope) == true) return
                events.onLine("LK1 envelope ${envelope.bodyCase} seq=${envelope.sequence}")
            }
            override fun onDiagnostic(line: String) = events.onLine("LK1 $line")
            override fun onPairingConfirmed(code: String) {
                commands?.onPairingConfirmed()
                events.onPairingConfirmed(code)
            }
        },
    )

    val state: LinkState get() = driver.state

    /**
     * The L2CAP channels of this control session (ADR-0008), for other workstreams (WS-A's media pump): call
     * `open(purpose, validForMs, handler)` on the link Handler thread while READY. Null without a channel keyring.
     * A channel failure never ends the control session.
     */
    val channels: L2capGatewayChannels? = if (channelKeyring != null && l2capServers != null) {
        val rng = SecureRandom()
        L2capGatewayChannels(
            HandlerLinkClock(handler),
            { n -> ByteArray(n).also(rng::nextBytes) },
            channelKeyring,
            l2capServers,
            { fill -> driver.send(LinkFraming.Channel.CONTROL, fill) },
        ) { events.onLine("LK1 $it") }
    } else {
        null
    }

    init {
        server.onReceive { unit -> current?.deliver(unit) }
        commands?.attach({ task -> handler.post(task) }, { channel, fill -> driver.send(channel, fill) })
    }

    fun start() = driver.start()

    /**
     * Debug builds only (ADR-0009 decision 8): send [count] synthetic test events over the authenticated session, one
     * at a time, each followed by a probe whose outcome is logged (SyntheticEventSender). Refused in release builds. Link
     * thread only.
     */
    fun sendSyntheticEvents(count: Int, debugBuild: Boolean) {
        syntheticSender(debugBuild).start(count)
    }

    /**
     * Debug builds only: one event of the BAT-1 timed series with the series' [seq] (SyntheticEventSender.sendOne: the
     * same checks, record, probe and lines as one event of [sendSyntheticEvents], never chained). Link thread only.
     */
    fun sendOneSyntheticEvent(seq: Int, debugBuild: Boolean): Boolean = syntheticSender(debugBuild).sendOne(seq)

    private fun syntheticSender(debugBuild: Boolean): SyntheticEventSender =
        synthetic ?: SyntheticEventSender(
            debugBuild = debugBuild,
            nowMs = { SystemClock.elapsedRealtime() },
            schedule = { delay, task -> handler.postDelayed(task, delay) },
            authenticatedReady = { authenticatedReady },
            sendAcknowledged = { fill, onOutcome -> driver.sendAcknowledged(LinkFraming.Channel.CONTROL, fill, onOutcome) },
            log = events::onLine,
        ).also { synthetic = it }

    private var synthetic: SyntheticEventSender? = null

    fun stop() = driver.stop()

    // ---- GattServerTransport events (same thread) ----

    /**
     * A central connected, before it subscribes: the driver's link up (EV-B04-BG-3 F12, LINK.md 5.1 "Gateway link up").
     * While RECONNECTING it starts or bounds the driver's attempt from now; in any other state it changes nothing.
     */
    fun onCentralConnected() {
        if (centralLinkUp.connected()) driver.onLinkUp()
    }

    /** The central enabled notifications: units can flow both ways now. */
    fun onSubscribed(enabled: Boolean) {
        if (!enabled) return lost()
        current?.let { lost() }
        val u = ConnectionUnits()
        current = u
        // Link up was told at the central's connection; a subscription whose connection was not seen tells it here. A
        // connection the driver closed is no link up: the driver gets it as is and closes it in its back-off.
        if (centralLinkUp.subscribed()) driver.onLinkUp()
        driver.onConnected(u)
    }

    /**
     * The central disconnected: a lost link once it subscribed, else a failed connect if its link up was told (and the
     * driver did not close the connection itself).
     */
    fun onCentralDisconnected() {
        val failedBeforeSubscribing = centralLinkUp.disconnected()
        if (current != null) lost() else if (failedBeforeSubscribing) driver.onConnectFailed()
    }

    /**
     * End the current connection's session now (the pairing's CLOSE_SESSION): Close(SHUTDOWN) to the iPhone, then the
     * driver discards the session keys and drops the connection (LinkDriver.closeSession). It must not wait for the
     * disconnect: Android's `cancelConnection` did not drop the connected iPhone, and the gateway kept answering its
     * Pings for 45 s after an unpair and 40 s after a rejected code (TEST_RESULTS #106, EV-B02-PAIRQA-2).
     */
    fun endSession() = driver.closeSession()

    /**
     * End the driver's idle pause now, because the gateway's own UI opened a pairing window (LinkDriver.resumeDiscoveryNow,
     * LINK.md 5.1 "Idle restart"): called only from LinkTestController.resumeDiscoveryNow, after MainActivity's Pair. No
     * callback of the transport, the driver or the pairing calls it, so no peer can shorten the pause. Link thread only.
     */
    fun resumeDiscoveryNow(why: String) = driver.resumeDiscoveryNow(why)

    fun onTransportError() {
        val u = current ?: return
        lost()
        if (u.attached) server.disconnectCentral()
    }

    private fun lost() {
        val u = current ?: return
        current = null
        u.detach()
        driver.onLinkLost(u)
    }

    /** One central connection's view of the server, as the driver's [UnitTransport]. */
    private inner class ConnectionUnits : UnitTransport {
        var attached = true
            private set
        private var receive: ((ByteArray) -> Unit)? = null

        override val maxUnitBytes: Int get() = server.maxUnitBytes

        override fun send(unit: ByteArray) {
            if (!attached) return
            try {
                server.send(unit)
            } catch (e: RuntimeException) {
                // Queue full or oversized unit: the link cannot stay consistent, so it is dropped, at once (the
                // transport does not wait for queued units once one was lost: GattServerTransport.unitLostOnLink).
                events.onLine("LK1 send failed: ${e.javaClass.simpleName}")
                server.disconnectCentral()
            }
        }

        override fun onReceive(handler: (ByteArray) -> Unit) {
            receive = handler
        }

        fun deliver(unit: ByteArray) {
            if (attached) receive?.invoke(unit)
        }

        fun detach() {
            attached = false
            receive = null
        }

        override fun close() {
            if (!attached) return
            detach()
            if (current === this) {
                current = null
                server.disconnectCentral()
            }
        }
    }
}
