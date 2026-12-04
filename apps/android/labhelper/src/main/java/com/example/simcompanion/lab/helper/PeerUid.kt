package com.example.simcompanion.lab.helper

import java.io.File

/**
 * Finds the uid that owns the far end of a loopback TCP connection, by reading `/proc/net/tcp` and `/proc/net/tcp6`.
 *
 * LAB-001 requires that the helper's socket be reachable only by the lab app on the same phone: the helper binds
 * 127.0.0.1 (never a routable address), and in addition to the mutual challenge-response ([HelperAuth]) it checks that
 * the connecting socket is owned by the lab app's uid (passed on the helper's command line by the tester's computer).
 * TCP loopback carries no SO_PEERCRED, so the owner is looked up in the kernel's connection table instead: the app
 * side of the pair is the row whose local port is the peer's port and whose remote port is the helper's listen port.
 *
 * This is lab-internal defence-in-depth, pure parsing with no hidden APIs, and host-tested (PeerUidTest).
 */
object PeerUid {
    /** One row of /proc/net/tcp{,6}: the local and remote TCP ports (host order) and the owning uid. */
    data class Row(val localPort: Int, val remPort: Int, val uid: Int, val state: Int)

    private const val ST_ESTABLISHED = 0x01

    /** Parse the text of a /proc/net/tcp or tcp6 file into rows; malformed or header lines are skipped. */
    fun parse(content: String): List<Row> = content.lineSequence().mapNotNull { line ->
        val f = line.trim().split(Regex("\\s+"))
        // sl  local_address rem_address  st  tx_queue:rx_queue  tr:tm->when  retrnsmt  uid  timeout  inode ...
        //  0       1              2        3          4               5          6       7      8       9
        if (f.size < 10) return@mapNotNull null
        val local = f[1].substringAfterLast(':', "")
        val rem = f[2].substringAfterLast(':', "")
        val lp = local.toIntOrNull(16) ?: return@mapNotNull null
        val rp = rem.toIntOrNull(16) ?: return@mapNotNull null
        val st = f[3].toIntOrNull(16) ?: return@mapNotNull null
        val uid = f[7].toIntOrNull() ?: return@mapNotNull null
        Row(lp, rp, uid, st)
    }.toList()

    /**
     * The uid owning the app side of the connection the helper just accepted: the row whose local port is the peer's
     * port ([appPort], from `Socket.getPort()`) and whose remote port is the helper's listen port ([helperPort]).
     * Null when no such established row is present (the connection is gone, or the tables could not be read).
     */
    fun uidOf(rows: List<Row>, appPort: Int, helperPort: Int): Int? =
        rows.firstOrNull { it.localPort == appPort && it.remPort == helperPort && it.state == ST_ESTABLISHED }?.uid
            ?: rows.firstOrNull { it.localPort == appPort && it.remPort == helperPort }?.uid

    /** Reads the live kernel tables and returns the peer uid, or null. */
    fun peerUid(appPort: Int, helperPort: Int): Int? {
        val rows = sequenceOf("/proc/net/tcp", "/proc/net/tcp6")
            .flatMap { p -> runCatching { File(p).readText() }.getOrNull()?.let { parse(it) }.orEmpty() }
            .toList()
        return uidOf(rows, appPort, helperPort)
    }
}
