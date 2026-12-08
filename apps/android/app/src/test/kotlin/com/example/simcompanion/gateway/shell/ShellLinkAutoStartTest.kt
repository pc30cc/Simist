package com.example.simcompanion.gateway.shell

import com.example.simcompanion.gateway.shell.model.GatewayStatus
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * Owner handover 2026-12-08: with a stored pairing the shell turns the paired link on by itself when it shows and the
 * link is off, and only then (ShellActivity.turnOnLinkWhenOff). Every other status keeps its own button or state.
 */
class ShellLinkAutoStartTest {
    @Test
    fun onlyLinkOffTurnsTheLinkOn() {
        assertEquals(
            listOf(GatewayStatus.LINK_OFF),
            GatewayStatus.entries.filter { turnsLinkOnByItself(it) },
        )
    }
}
