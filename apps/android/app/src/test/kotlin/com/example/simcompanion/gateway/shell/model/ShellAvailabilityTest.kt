package com.example.simcompanion.gateway.shell.model

import com.example.simcompanion.gateway.shell.model.ShellAvailability.Availability
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * What the shell shows as available (D17 preview, D21; COPY-RULES sections 3 and 5). Call audio through the iPhone is
 * never available while G2-MEDIA is open: an entry changes only with its gate, in the same commit as this test.
 */
class ShellAvailabilityTest {
    @Test fun callAudioIsNeverAvailable() {
        assertEquals(Availability.NOT_YET, ShellAvailability.callAudio)
    }

    @Test fun nothingUnbuiltIsOffered() {
        assertEquals(Availability.NOT_YET, ShellAvailability.ussd)
        assertEquals(Availability.NOT_YET, ShellAvailability.defaultPhoneAppRequest)
        assertEquals("G2-CONTROL is not decided", Availability.IN_TESTING, ShellAvailability.messagesAndCalls)
        assertEquals(Availability.AVAILABLE, ShellAvailability.pairingAndLink)
    }

    @Test fun eachAvailabilityHasItsOwnPill() {
        assertEquals(Availability.entries.size, Availability.entries.map { it.pill }.toSet().size)
    }
}
