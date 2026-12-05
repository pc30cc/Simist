package com.example.simcompanion.gateway.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The gateway's Unpair button only asks; the pairing goes only when the person confirms, and only once. */
class UnpairConfirmationTest {
    private var unpairs = 0
    private val unpair: () -> Unit = { unpairs++ }

    @Test
    fun aTapOnUnpairOnlyOpensTheDialog() {
        val c = UnpairConfirmation()
        assertFalse(c.showing)
        c.request()
        assertTrue(c.showing)
        assertEquals(0, unpairs)
    }

    @Test
    fun keepPairingClosesTheDialogAndUnpairsNothing() {
        val c = UnpairConfirmation()
        c.request()
        c.dismiss()
        assertFalse(c.showing)
        assertEquals(0, unpairs)
        // A confirm tap that arrives after the dialog closed (already on its way) does nothing either.
        c.confirm(unpair)
        assertEquals(0, unpairs)
    }

    @Test
    fun confirmUnpairsExactlyOnce() {
        val c = UnpairConfirmation()
        c.request()
        c.confirm(unpair)
        assertFalse(c.showing)
        assertEquals(1, unpairs)
        // A second tap on the confirm button before the dialog has left the screen.
        c.confirm(unpair)
        assertEquals(1, unpairs)
    }

    @Test
    fun confirmWithoutTheDialogDoesNothing() {
        UnpairConfirmation().confirm(unpair)
        assertEquals(0, unpairs)
    }

    @Test
    fun theDialogCanBeOpenedAgainAfterKeepPairing() {
        val c = UnpairConfirmation()
        c.request()
        c.dismiss()
        c.request()
        assertTrue(c.showing)
        c.confirm(unpair)
        assertEquals(1, unpairs)
    }
}
