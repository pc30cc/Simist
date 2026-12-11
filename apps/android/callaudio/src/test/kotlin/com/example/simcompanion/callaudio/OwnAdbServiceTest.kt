package com.example.simcompanion.callaudio

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.net.InetAddress

/** Synthetic documentation addresses only (RFC 5737 / RFC 3849); none is a real network's. */
class OwnAdbServiceTest {
    private val me4 = InetAddress.getByName("192.0.2.10")
    private val me6 = InetAddress.getByName("2001:db8::10")
    private val other = InetAddress.getByName("198.51.100.20")
    private val own = setOf(me4, me6, InetAddress.getByName("127.0.0.1"))

    private fun r(name: String, port: Int, vararg hosts: InetAddress) = OwnAdbService.Resolved(name, port, hosts.toList())

    @Test fun anotherPhonesServiceIsNeverPicked() {
        assertNull(OwnAdbService.pick(listOf(r("a", 40_001, other)), own))
        assertNull(OwnAdbService.pick(emptyList(), own))
    }

    @Test fun ourServiceIsFoundAmongOthersByAnyOfOurAddresses() {
        assertEquals(40_002, OwnAdbService.pick(listOf(r("a", 40_001, other), r("b", 40_002, other, me6)), own))
        assertEquals(40_003, OwnAdbService.pick(listOf(r("c", 40_003, me4)), own))
    }

    @Test fun theLastResolvedOwnEntryWins() {
        // adbd re-advertised on a new port: the newer resolution is the live one.
        assertEquals(40_005, OwnAdbService.pick(listOf(r("old", 40_004, me4), r("x", 40_009, other), r("new", 40_005, me4)), own))
    }

    @Test fun anImpossiblePortIsIgnored() {
        assertEquals(40_006, OwnAdbService.pick(listOf(r("ok", 40_006, me4), r("zero", 0, me4), r("big", 70_000, me4)), own))
        assertNull(OwnAdbService.pick(listOf(r("zero", 0, me4)), own))
    }
}
