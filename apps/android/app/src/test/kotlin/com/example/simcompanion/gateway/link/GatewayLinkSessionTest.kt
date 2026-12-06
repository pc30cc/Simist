package com.example.simcompanion.gateway.link

import android.app.Application
import android.os.Handler
import android.os.Looper
import com.example.simcompanion.protocol.LinkIndication
import com.example.simcompanion.protocol.LinkPolicy
import com.example.simcompanion.protocol.LinkState
import java.time.Duration
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf

/**
 * The gateway session's mapping of its GATT server's central events to the LK1 driver (EV-B04-BG-3 F12; LINK.md 5.1
 * "Gateway link up"), not only the pure [CentralLinkUp] of CentralLinkUpTest: link up told once per connection, at the
 * central's connection; a central that goes before subscribing is a failed connect for the driver; a connection the driver
 * closed itself is reported no more. The session is called as LinkTestController's transport listener calls it (that
 * forwarding: LinkTestControllerLinkUpTest); its transport is a real [GattServerTransport] under Robolectric, never started,
 * so no central is connected there and the driver's sends stay queued. The driver's own lines are the observation.
 */
@RunWith(RobolectricTestRunner::class)
class GatewayLinkSessionTest {
    private val app: Application get() = RuntimeEnvironment.getApplication()

    private class Events : GatewayLinkSession.Events {
        val states = mutableListOf<LinkState>()
        val lines = mutableListOf<String>()
        override fun onStatus(state: LinkState, indication: LinkIndication?) { states += state }
        override fun onReady(major: UInt, minor: UInt, sendLimit: UInt, authenticated: Boolean) {}
        override fun onLine(line: String) { lines += line }
    }

    private class NoTransportEvents : GattServerTransport.Listener {
        override fun onAdvertising(active: Boolean, errorCode: Int?) {}
        override fun onCentralConnected() {}
        override fun onSubscribed(enabled: Boolean) {}
        override fun onMtu(mtu: Int) {}
        override fun onCentralDisconnected() {}
        override fun onTransportError(reason: String) {}
    }

    private val events = Events()

    private fun idleFor(ms: Long) = shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(ms))

    /** The lines logged from [from] on. */
    private fun linesSince(from: Int): List<String> = events.lines.drop(from)

    /**
     * A session whose first central subscribed and went: the driver is in RECONNECTING, in the back-off of attempt 1
     * (its timer not yet run).
     */
    private fun sessionInTheBackOff(): GatewayLinkSession {
        val h = Handler(Looper.getMainLooper())
        val s = GatewayLinkSession(h, GattServerTransport(app, h, NoTransportEvents(), autoAdvertise = false), "test",
            capabilities = { emptyList() }, events = events)
        s.start()
        assertEquals(LinkState.DISCOVERING, s.state)
        s.onCentralConnected() // DISCOVERING: link up changes nothing
        s.onSubscribed(true) // PeerFound and connected
        assertEquals(listOf(LinkState.DISCOVERING, LinkState.CONNECTING), events.states.take(2))
        s.onCentralDisconnected() // a subscribed central that goes: a lost link
        assertEquals(LinkState.RECONNECTING, s.state)
        assertTrue(events.lines.toString(), events.lines.last().startsWith("LK1 reconnect attempt 1/6 in "))
        return s
    }

    @Test
    fun aCentralsConnectionTellsLinkUpOnceAndItsSubscriptionUsesIt() {
        val s = sessionInTheBackOff()
        val from = events.lines.size
        s.onCentralConnected()
        assertEquals(
            listOf(
                "LK1 reconnect attempt 1: central connected during the back-off, the attempt starts now",
                "LK1 central connected: it must subscribe within ${LinkPolicy.GATT_SETUP_TIMEOUT_MS} ms",
            ),
            linesSince(from),
        )
        s.onCentralConnected() // the same connection reported again (a second STATE_CONNECTED): told once
        s.onSubscribed(true) // link up was told at the connection, not again now
        assertFalse(linesSince(from).toString(), linesSince(from).any { "again in RECONNECTING" in it })
        assertEquals("the attempt took the connection", LinkState.AUTHENTICATING, events.states[events.states.lastIndexOf(LinkState.RECONNECTING) + 1])
        assertFalse(linesSince(from).any { "closed" in it })
    }

    @Test
    fun aCentralThatGoesBeforeSubscribingIsAFailedConnect() {
        val s = sessionInTheBackOff()
        s.onCentralConnected()
        val from = events.lines.size
        s.onCentralDisconnected()
        assertEquals("LK1 reconnect attempt 1: the central disconnected before subscribing", linesSince(from).first())
        assertEquals(LinkState.RECONNECTING, s.state)
        // The next central's connection is told anew and starts the next attempt.
        val next = events.lines.size
        s.onCentralConnected()
        assertEquals("LK1 reconnect attempt 2: central connected during the back-off, the attempt starts now", linesSince(next).first())
    }

    @Test
    fun aConnectionTheDriverClosedIsReportedNoMore() {
        // LINK.md 5.1 "Gateway link up": the driver closed the connection itself (its attempt's limit); a subscription
        // that comes before the central's disconnect is no new link up and is closed in the back-off, and the disconnect
        // is no failed connect (review of EV-B04-BG-3 F12 option B: it used to be told anew and start an attempt).
        val s = sessionInTheBackOff()
        s.onCentralConnected()
        idleFor(LinkPolicy.GATT_SETUP_TIMEOUT_MS.toLong())
        assertTrue(events.lines.toString(), "LK1 reconnect attempt 1: the central did not subscribe in time" in events.lines)
        assertTrue(events.lines.last().startsWith("LK1 reconnect attempt 2/6 in ")) // the back-off, its timer not run
        val from = events.lines.size
        s.onSubscribed(true)
        assertEquals(listOf("LK1 connection in RECONNECTING: closed"), linesSince(from))
        s.onCentralDisconnected()
        assertEquals(listOf("LK1 connection in RECONNECTING: closed"), linesSince(from))
        assertEquals(LinkState.RECONNECTING, s.state)
        // The next connection is told again.
        s.onCentralConnected()
        assertEquals("LK1 reconnect attempt 2: central connected during the back-off, the attempt starts now", linesSince(from)[1])
    }
}
