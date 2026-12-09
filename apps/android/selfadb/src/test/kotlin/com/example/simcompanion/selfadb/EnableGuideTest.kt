package com.example.simcompanion.selfadb

import com.example.simcompanion.selfadb.enable.EnableGuide
import com.example.simcompanion.selfadb.enable.EnableGuide.Flag
import com.example.simcompanion.selfadb.enable.EnableGuide.Milestone
import com.example.simcompanion.selfadb.enable.EnableGuide.MilestoneStatus
import com.example.simcompanion.selfadb.enable.EnableGuide.SettingsTarget
import com.example.simcompanion.selfadb.enable.EnableGuide.SetupFacts
import com.example.simcompanion.selfadb.enable.EnableGuide.SetupStep
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

/** Component 1 (§4): the enablement guide state machine + intent targets + the setup checklist, all host-pure. */
class EnableGuideTest {

    private fun status(f: SetupFacts, m: Milestone): MilestoneStatus =
        EnableGuide.plan(f).first { it.milestone == m }.status

    @Test fun `developer options off sends the user to About phone`() {
        val step = EnableGuide.step(SetupFacts(developerOptions = Flag.OFF))
        assertEquals(SetupStep.ENABLE_DEVELOPER_OPTIONS, step)
        assertEquals(SettingsTarget.DEVICE_INFO, step.target)
        assertTrue(step.waitingOnUser)
    }

    @Test fun `developer options on but debugging off sends the user to developer options`() {
        val step = EnableGuide.step(SetupFacts(developerOptions = Flag.ON, wirelessDebugging = Flag.OFF))
        assertEquals(SetupStep.ENABLE_WIRELESS_DEBUGGING, step)
        assertEquals(SettingsTarget.DEVELOPER_OPTIONS, step.target)
    }

    @Test fun `an unreadable debugging switch never skips the debugging page`() {
        // Settings unreadable (UNKNOWN) and not paired: treat debugging as not-on and land on the page that has both
        // the switch and the Pair action, rather than assuming it is already on.
        assertEquals(
            SetupStep.ENABLE_WIRELESS_DEBUGGING,
            EnableGuide.step(SetupFacts(developerOptions = Flag.UNKNOWN, wirelessDebugging = Flag.UNKNOWN)),
        )
    }

    @Test fun `debugging on but not paired asks the user to open pairing`() {
        val step = EnableGuide.step(SetupFacts(developerOptions = Flag.ON, wirelessDebugging = Flag.ON, paired = false))
        assertEquals(SetupStep.OPEN_PAIRING, step)
        assertEquals(SettingsTarget.DEVELOPER_OPTIONS, step.target)
    }

    @Test fun `a running handshake shows pairing, with the app working not the user`() {
        val step = EnableGuide.step(
            SetupFacts(developerOptions = Flag.ON, wirelessDebugging = Flag.ON, pairingActive = true),
        )
        assertEquals(SetupStep.PAIRING, step)
        assertEquals(null, step.target)
        assertFalse(step.waitingOnUser)
    }

    @Test fun `a stored pairing is READY even if the switches momentarily read off`() {
        // paired wins outright: a transient read failure on the switches must never undo completed setup.
        val step = EnableGuide.step(
            SetupFacts(developerOptions = Flag.OFF, wirelessDebugging = Flag.OFF, paired = true),
        )
        assertEquals(SetupStep.READY, step)
        assertEquals(null, step.target)
    }

    @Test fun `a fresh phone's checklist has developer options current and the rest pending`() {
        val f = SetupFacts(developerOptions = Flag.OFF, wirelessDebugging = Flag.OFF)
        assertEquals(MilestoneStatus.CURRENT, status(f, Milestone.DEVELOPER_OPTIONS))
        assertEquals(MilestoneStatus.PENDING, status(f, Milestone.WIRELESS_DEBUGGING))
        assertEquals(MilestoneStatus.PENDING, status(f, Milestone.PAIRED))
    }

    @Test fun `with debugging on the checklist marks both switches done and pairing current`() {
        val f = SetupFacts(developerOptions = Flag.ON, wirelessDebugging = Flag.ON, paired = false)
        assertEquals(MilestoneStatus.DONE, status(f, Milestone.DEVELOPER_OPTIONS))
        assertEquals(MilestoneStatus.DONE, status(f, Milestone.WIRELESS_DEBUGGING))
        assertEquals(MilestoneStatus.CURRENT, status(f, Milestone.PAIRED))
    }

    @Test fun `a paired phone's checklist is all done`() {
        val f = SetupFacts(paired = true)
        assertEquals(MilestoneStatus.DONE, status(f, Milestone.DEVELOPER_OPTIONS))
        assertEquals(MilestoneStatus.DONE, status(f, Milestone.WIRELESS_DEBUGGING))
        assertEquals(MilestoneStatus.DONE, status(f, Milestone.PAIRED))
    }

    @Test fun `debugging on implies developer options done even when it reads unknown`() {
        // You can't have Wireless debugging on without Developer options on, so an UNKNOWN read is inferred DONE.
        val f = SetupFacts(developerOptions = Flag.UNKNOWN, wirelessDebugging = Flag.ON, paired = false)
        assertEquals(MilestoneStatus.DONE, status(f, Milestone.DEVELOPER_OPTIONS))
        assertEquals(MilestoneStatus.CURRENT, status(f, Milestone.PAIRED))
    }
}
