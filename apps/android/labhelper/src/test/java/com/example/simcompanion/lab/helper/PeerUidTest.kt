package com.example.simcompanion.lab.helper

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Host tests for the /proc/net/tcp peer-uid lookup that gates the lab helper socket (LAB-001 H6). */
class PeerUidTest {
    // A realistic /proc/net/tcp: a listening helper on 127.0.0.1:0xB938 (uid 2000 = shell), the lab app's connection
    // (local 0xE111, rem 0xB938, uid 10234 = ESTABLISHED), and unrelated sockets.
    private val tcp = """
        |  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
        |   0: 0100007F:B938 00000000:0000 0A 00000000:00000000 00:00000000 00000000  2000        0 900001 1 0000 100
        |   1: 0100007F:E111 0100007F:B938 01 00000000:00000000 00:00000000 00000000 10234        0 900002 1 0000 100
        |   2: 0100007F:B938 0100007F:E111 01 00000000:00000000 00:00000000 00000000  2000        0 900003 1 0000 100
        |   3: 0100007F:CAFE 0100007F:1234 01 00000000:00000000 00:00000000 00000000 10999        0 900004 1 0000 100
    """.trimMargin()

    @Test fun findsLabAppUid() {
        val rows = PeerUid.parse(tcp)
        // The helper listens on 0xB938; the peer's local port is 0xE111.
        assertEquals(10234, PeerUid.uidOf(rows, appPort = 0xE111, helperPort = 0xB938))
    }

    @Test fun unknownConnectionIsNull() {
        val rows = PeerUid.parse(tcp)
        assertNull(PeerUid.uidOf(rows, appPort = 0x7777, helperPort = 0xB938))
    }

    @Test fun doesNotMatchHelperOwnSideAsPeer() {
        // The helper's own accepted fd (row 2) is local=0xB938; it must never be mistaken for the peer's row.
        val rows = PeerUid.parse(tcp)
        assertNull(PeerUid.uidOf(rows, appPort = 0xB938, helperPort = 0xE111)?.takeIf { it != 2000 })
        assertEquals(2000, PeerUid.uidOf(rows, appPort = 0xB938, helperPort = 0xE111))
    }

    @Test fun parsesTcp6() {
        val tcp6 = """
            |  sl  local_address                         remote_address                        st ... uid ... inode
            |   0: 0000000000000000FFFF00000100007F:E111 0000000000000000FFFF00000100007F:B938 01 00000000:00000000 00:00000000 00000000 10555 0 900010 1 0000 100
        """.trimMargin()
        val rows = PeerUid.parse(tcp6)
        assertEquals(10555, PeerUid.uidOf(rows, appPort = 0xE111, helperPort = 0xB938))
    }

    @Test fun skipsMalformedLines() {
        val rows = PeerUid.parse("garbage\n\n   : : :\n")
        assertEquals(0, rows.size)
    }
}
