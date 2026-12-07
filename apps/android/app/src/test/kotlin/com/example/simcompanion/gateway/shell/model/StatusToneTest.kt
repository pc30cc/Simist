package com.example.simcompanion.gateway.shell.model

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * Which Material 3 colour role marks each shell state (D37; StatusTone, docs/product/ANDROID-MATERIAL-SHELL.md): what
 * works is POSITIVE (primary), what is under way INFO (secondary), what needs the person ATTENTION (tertiary), what
 * failed ERROR, the rest NEUTRAL. Every value of every state enum is listed, so a new state fails here until it is
 * given a tone on purpose. JVM only.
 */
class StatusToneTest {
    @Test fun everyLinkStatusHasItsTone() {
        val expected = mapOf(
            GatewayStatus.PERMISSIONS_NEEDED to StatusTone.ATTENTION,
            GatewayStatus.BLUETOOTH_OFF to StatusTone.ATTENTION,
            GatewayStatus.PAIRING to StatusTone.INFO,
            GatewayStatus.PAIRING_VERIFYING to StatusTone.INFO,
            GatewayStatus.PAIR_AGAIN to StatusTone.ATTENTION,
            GatewayStatus.NOT_PAIRED to StatusTone.NEUTRAL,
            GatewayStatus.DEVELOPMENT_TEST to StatusTone.INFO,
            GatewayStatus.LINK_OFF to StatusTone.ATTENTION,
            GatewayStatus.LINK_FAILED to StatusTone.ERROR,
            GatewayStatus.WAITING to StatusTone.INFO,
            GatewayStatus.LINKED to StatusTone.POSITIVE,
        )
        assertEquals(GatewayStatus.entries.toSet(), expected.keys)
        for ((status, tone) in expected) assertEquals("$status", tone, StatusTone.of(status))
    }

    @Test fun onlyLinkedIsPositiveAndOnlyAFailedLinkIsAnError() {
        assertEquals(listOf(GatewayStatus.LINKED), GatewayStatus.entries.filter { StatusTone.of(it) == StatusTone.POSITIVE })
        assertEquals(listOf(GatewayStatus.LINK_FAILED), GatewayStatus.entries.filter { StatusTone.of(it) == StatusTone.ERROR })
    }

    @Test fun everyFeatureStateHasItsTone() {
        val expected = mapOf(
            ServedFeatures.State.SHARED to StatusTone.POSITIVE,
            ServedFeatures.State.NEEDS_PERMISSION to StatusTone.NEUTRAL,
            ServedFeatures.State.NEEDS_DEFAULT_PHONE_APP to StatusTone.NEUTRAL,
            ServedFeatures.State.NOT_OFFERED_YET to StatusTone.ATTENTION,
        )
        assertEquals(ServedFeatures.State.entries.toSet(), expected.keys)
        for ((state, tone) in expected) assertEquals("$state", tone, StatusTone.of(state))
    }

    @Test fun worksInTestingAndNotYetHaveTheirTones() {
        val expected = mapOf(
            ShellAvailability.Availability.AVAILABLE to StatusTone.POSITIVE,
            ShellAvailability.Availability.IN_TESTING to StatusTone.INFO,
            ShellAvailability.Availability.NOT_YET to StatusTone.ATTENTION,
        )
        assertEquals(ShellAvailability.Availability.entries.toSet(), expected.keys)
        for ((a, tone) in expected) assertEquals("$a", tone, StatusTone.of(a))
        // Call audio is "Not yet": never shown in the colour of something that works.
        assertEquals(StatusTone.ATTENTION, StatusTone.of(ShellAvailability.callAudio))
    }

    @Test fun everyPermissionRowStateHasItsTone() {
        val expected = mapOf(
            PermissionChecklist.RowState.GRANTED to StatusTone.POSITIVE,
            PermissionChecklist.RowState.ASK to StatusTone.NEUTRAL,
            PermissionChecklist.RowState.OPEN_SETTINGS to StatusTone.ATTENTION,
        )
        assertEquals(PermissionChecklist.RowState.entries.toSet(), expected.keys)
        for ((state, tone) in expected) assertEquals("$state", tone, StatusTone.of(state))
    }
}
