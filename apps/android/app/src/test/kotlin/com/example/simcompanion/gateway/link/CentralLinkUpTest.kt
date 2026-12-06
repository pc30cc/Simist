package com.example.simcompanion.gateway.link

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The gateway's link-up bookkeeping per central connection (EV-B04-BG-3 F12; LINK.md 5.1 "Gateway link up"). JVM only. */
class CentralLinkUpTest {
    @Test
    fun linkUpIsToldOnceAtTheConnectionNotAgainAtTheSubscription() {
        val c = CentralLinkUp()
        assertTrue("at the central's connection", c.connected())
        assertFalse("not again at its subscription", c.subscribed())
        assertFalse("a subscribed central that goes is a lost link, not a failed connect", c.disconnected())
        // The next connection is told again.
        assertTrue(c.connected())
    }

    @Test
    fun aSubscriptionWhoseConnectionWasNotSeenTellsLinkUpItself() {
        val c = CentralLinkUp()
        assertTrue(c.subscribed())
        assertFalse(c.subscribed())
        assertFalse(c.disconnected())
    }

    @Test
    fun aCentralThatGoesBeforeSubscribingIsAFailedConnect() {
        val c = CentralLinkUp()
        assertTrue(c.connected())
        assertTrue("link up told, never subscribed", c.disconnected())
        assertFalse("told once", c.disconnected())
        assertFalse("nothing told for a disconnect without a connection", CentralLinkUp().disconnected())
    }

    @Test
    fun theSameConnectionReportedTwiceIsToldOnce() {
        // A second STATE_CONNECTED for one connection (the transport ignores it today): no second link up.
        val c = CentralLinkUp()
        assertTrue(c.connected())
        assertFalse("told once per connection", c.connected())
        assertTrue("still link up told, never subscribed", c.disconnected())
        assertTrue("the next connection is told again", c.connected())
    }

    @Test
    fun aConnectionTheDriverClosedIsReportedNoMore() {
        // LINK.md 5.1 "Gateway link up": the driver ended it itself (closeConnection, e.g. its attempt's limit) and is told
        // nothing more about it until the central is gone (review of EV-B04-BG-3 F12 option B: it used to be told anew).
        val c = CentralLinkUp()
        assertTrue(c.connected())
        c.closed()
        assertFalse("a subscription that still comes is no new link up", c.subscribed())
        assertFalse("its disconnect is no failed connect", c.disconnected())
        assertTrue("a later connection is told again", c.connected())
        c.closed()
        assertFalse("a central the driver closed that goes before subscribing is no failed connect", c.disconnected())
        assertTrue(c.connected())
        // A closeConnection with no connection marks nothing: a subscription whose connection was not seen tells link up.
        val d = CentralLinkUp()
        d.closed()
        assertTrue(d.subscribed())
    }

    @Test
    fun theNotificationsLineSaysHowLongTheCentralTookToSubscribe() {
        assertEquals("notifications enabled (9745 ms after the central connected)", CentralLinkUp.notificationsLine(true, 9_745))
        assertEquals("notifications enabled", CentralLinkUp.notificationsLine(true, null))
        assertEquals("notifications disabled", CentralLinkUp.notificationsLine(false, 120))
        assertFalse(CentralLinkUp.notificationsLine(true, 5).startsWith("central connected"))
    }
}
