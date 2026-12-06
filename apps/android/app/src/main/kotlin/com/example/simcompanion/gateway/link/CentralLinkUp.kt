package com.example.simcompanion.gateway.link

/**
 * The gateway's link-up bookkeeping for its one central connection (EV-B04-BG-3 F12; LINK.md 5.1 "Gateway link up"),
 * pure, on the link Handler thread like [GatewayLinkSession].
 *
 * The LK1 driver is told of the central's link up once per connection: at the central's connection
 * ([GattServerTransport.Listener.onCentralConnected]), or at its subscription when the connection was not seen. A
 * central that goes before it subscribes, after its link up was reported, is a failed connect for the driver (else the
 * driver's attempt would wait out its GATT setup limit for a central that is gone). [closed] (the driver's
 * `closeConnection`) marks the connection as closed by the driver until the central disconnects: the driver ended it
 * itself and is told nothing more about it. Its subscription, if one still comes, is no link up, and its disconnect no
 * failed connect; the session still gives such a subscription to the driver, which closes it in its back-off
 * (`connection in RECONNECTING: closed`). Before the review of this change a closed connection was forgotten, so such
 * a subscription was told as a new link up and started an attempt on a connection the driver had just dropped.
 */
class CentralLinkUp {
    /** The driver was told of this connection's link up: from its connection (or subscription) to its disconnect. */
    private var linkUpReported = false
    private var subscribed = false
    private var closedByDriver = false

    /** The central connected: true when the driver must be told of its link up now. */
    fun connected(): Boolean {
        if (linkUpReported) return false // this connection was told already (its connection reported again)
        linkUpReported = true
        subscribed = false
        closedByDriver = false
        return true
    }

    /** The central enabled notifications: true when the driver must be told of its link up first (not reported yet). */
    fun subscribed(): Boolean {
        subscribed = true
        if (linkUpReported) return false // told at the central's connection
        linkUpReported = true
        return true
    }

    /**
     * The central disconnected: true when the driver must be told of a failed connect (link up told, never subscribed,
     * not closed by the driver). The next connection starts afresh.
     */
    fun disconnected(): Boolean {
        val failedBeforeSubscribing = linkUpReported && !subscribed && !closedByDriver
        linkUpReported = false
        subscribed = false
        closedByDriver = false
        return failedBeforeSubscribing
    }

    /** The driver closed the connection (LinkPort.closeConnection): nothing more is reported for it until it is gone. */
    fun closed() {
        if (linkUpReported) closedByDriver = true
    }

    companion object {
        /**
         * The gateway's log line when the central switches notifications on or off, with the time since the central
         * connected when it is known (EV-B04-BG-3: a slow iPhone subscribed 9.7 s after connecting, 0.25 s inside the
         * old 10 s guard). Never starts with "central connected", the report's mark of a new connection.
         */
        fun notificationsLine(enabled: Boolean, msAfterConnected: Long?): String = when {
            !enabled -> "notifications disabled"
            msAfterConnected == null -> "notifications enabled"
            else -> "notifications enabled (${maxOf(0L, msAfterConnected)} ms after the central connected)"
        }
    }
}
