package com.example.simcompanion.gateway.callaudio

import com.example.simcompanion.callaudio.CallAudioRuntime
import com.example.simcompanion.callaudio.SelfAdbClient
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.shell.model.StatusTone
import com.example.simcompanion.selfadb.enable.EnableGuide
import com.example.simcompanion.selfadb.enable.EnableGuide.Flag
import com.example.simcompanion.selfadb.pair.PairingFailure
import com.example.simcompanion.selfadb.service.CallAudioCapability
import com.example.simcompanion.selfadb.service.CallAudioCard
import com.example.simcompanion.selfadb.service.CallAudioState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** What the call-audio screens say (S5-d), decided on the JVM: honest status, the user's own steps, the code box. */
class CallAudioSetupPresenterTest {
    private val p = CallAudioSetupPresenter

    @Test
    fun `every card has its own status and only the serving card reads as ready`() {
        val cards = listOf(
            CallAudioCard.NeedsSetup to CallAudioSetupPresenter.Status.NEEDS_SETUP,
            CallAudioCard.Pairing to CallAudioSetupPresenter.Status.PAIRING,
            CallAudioCard.Connecting to CallAudioSetupPresenter.Status.CONNECTING,
            CallAudioCard.Active to CallAudioSetupPresenter.Status.READY,
            CallAudioCard.DownlinkOnly to CallAudioSetupPresenter.Status.ONE_WAY,
            CallAudioCard.Degraded to CallAudioSetupPresenter.Status.RECONNECTING,
            CallAudioCard.DisconnectedAfterReboot to CallAudioSetupPresenter.Status.OFF_AFTER_RESTART,
            CallAudioCard.NotSupported(CallAudioCapability.Reason.NO_ROUTE_OFFERED) to CallAudioSetupPresenter.Status.NO_ROUTE,
            CallAudioCard.NotSupported(CallAudioCapability.Reason.UNSUPPORTED_SDK) to CallAudioSetupPresenter.Status.ANDROID_TOO_OLD,
        )
        for ((card, status) in cards) assertEquals("$card", status, p.status(card))
        assertEquals(CallAudioSetupPresenter.Status.entries.toSet(), cards.map { it.second }.toSet())
        // The positive tone and the "ready" words belong to the serving card alone.
        assertEquals(
            listOf(CallAudioSetupPresenter.Status.READY),
            CallAudioSetupPresenter.Status.entries.filter { it.tone == StatusTone.POSITIVE },
        )
        assertEquals(1, CallAudioSetupPresenter.Status.entries.count { it.title == R.string.callaudio_status_ready })
    }

    @Test
    fun `the pill says in testing whatever the status, never works`() {
        assertEquals(R.string.callaudio_pill_in_testing, p.pill)
        assertTrue(p.pill != R.string.shell_pill_works)
    }

    @Test
    fun `the steps follow the guide and every button opens a Settings page`() {
        fun facts(dev: Flag, dbg: Flag, paired: Boolean = false, pairing: Boolean = false) =
            EnableGuide.SetupFacts(dev, dbg, paired, pairing)
        assertEquals(CallAudioSetupPresenter.Step.DEVELOPER_OPTIONS, p.step(facts(Flag.OFF, Flag.OFF)))
        assertEquals(EnableGuide.SettingsTarget.DEVICE_INFO, CallAudioSetupPresenter.Step.DEVELOPER_OPTIONS.action!!.target)
        assertEquals(CallAudioSetupPresenter.Step.WIRELESS_DEBUGGING, p.step(facts(Flag.ON, Flag.OFF)))
        assertEquals(CallAudioSetupPresenter.Step.WIRELESS_DEBUGGING, p.step(facts(Flag.ON, Flag.UNKNOWN)))
        assertEquals(CallAudioSetupPresenter.Step.PAIR, p.step(facts(Flag.ON, Flag.ON)))
        assertTrue(CallAudioSetupPresenter.Step.PAIR.codeEntry)
        // S7 F4: only the pairing step opens Settings beside 2Tell; the earlier steps open it full screen.
        assertEquals(
            listOf(CallAudioSetupPresenter.Step.PAIR),
            CallAudioSetupPresenter.Step.entries.filter { it.action?.beside == true },
        )
        assertEquals(CallAudioSetupPresenter.Step.PAIRING, p.step(facts(Flag.ON, Flag.ON, pairing = true)))
        assertNull(CallAudioSetupPresenter.Step.PAIRING.action)
        // A stored pairing ends setup even when a switch reads off for a moment.
        assertNull(p.step(facts(Flag.OFF, Flag.OFF, paired = true)))
        // Only the pairing step shows the code box.
        assertEquals(listOf(CallAudioSetupPresenter.Step.PAIR), CallAudioSetupPresenter.Step.entries.filter { it.codeEntry })
        assertEquals(
            setOf(EnableGuide.SettingsTarget.DEVICE_INFO, EnableGuide.SettingsTarget.DEVELOPER_OPTIONS),
            CallAudioSetupPresenter.Step.entries.mapNotNull { it.action?.target }.toSet(),
        )
    }

    @Test
    fun `the checklist names the three milestones with their state in words`() {
        val rows = p.checklist(EnableGuide.SetupFacts(Flag.ON, Flag.OFF, paired = false, pairingActive = false))
        assertEquals(
            listOf(R.string.callaudio_check_developer, R.string.callaudio_check_wireless, R.string.callaudio_check_paired),
            rows.map { it.title },
        )
        assertEquals(
            listOf(EnableGuide.MilestoneStatus.DONE, EnableGuide.MilestoneStatus.CURRENT, EnableGuide.MilestoneStatus.PENDING),
            rows.map { it.status },
        )
        assertEquals(
            listOf(R.string.callaudio_check_done, R.string.callaudio_check_current, R.string.callaudio_check_pending),
            rows.map { p.checklistState(it.status) },
        )
        assertEquals(StatusTone.POSITIVE, p.checklistTone(EnableGuide.MilestoneStatus.DONE))
    }

    @Test
    fun `each pairing answer has its own words and a pairing that went through has none`() {
        assertNull(p.pairMessage(SelfAdbClient.PairResult.Paired))
        assertEquals(R.string.callaudio_pair_bad_code, p.pairMessage(SelfAdbClient.PairResult.BadCode))
        assertEquals(R.string.callaudio_pair_no_dialog, p.pairMessage(SelfAdbClient.PairResult.NoPairingService))
        assertEquals(R.string.callaudio_pair_wrong_code, p.pairMessage(SelfAdbClient.PairResult.WrongCode))
        assertEquals(R.string.callaudio_pair_failed, p.pairMessage(SelfAdbClient.PairResult.Failed(null)))
        assertEquals(R.string.callaudio_pair_failed, p.pairMessage(SelfAdbClient.PairResult.Failed(PairingFailure.entries.first())))
    }

    @Test
    fun `pairing asks for notifications from Android 13 and the local network from Android 17, only if missing`() {
        val post = android.Manifest.permission.POST_NOTIFICATIONS
        val local = CallAudioSetupPresenter.LOCAL_NETWORK
        val none: (String) -> Boolean = { false }
        assertEquals(emptyList<String>(), CallAudioSetupPresenter.permissionsToAsk(32, none))
        assertEquals(listOf(post), CallAudioSetupPresenter.permissionsToAsk(33, none))
        assertEquals(listOf(post), CallAudioSetupPresenter.permissionsToAsk(36, none))
        assertEquals(listOf(post, local), CallAudioSetupPresenter.permissionsToAsk(37, none))
        assertEquals(listOf(local), CallAudioSetupPresenter.permissionsToAsk(37) { it == post })
        assertEquals(listOf(post), CallAudioSetupPresenter.permissionsToAsk(37) { it == local })
        assertEquals(emptyList<String>(), CallAudioSetupPresenter.permissionsToAsk(37) { true })
        assertEquals("android.permission.ACCESS_LOCAL_NETWORK", local)
    }

    @Test
    fun `a code is six digits, spaces and dashes allowed, nothing else`() {
        assertEquals("123456", p.code("123456"))
        assertEquals("123456", p.code("123 456"))
        assertEquals("123456", p.code(" 12-34-56 "))
        assertNull(p.code(null))
        assertNull(p.code(""))
        assertNull(p.code("12345"))
        assertNull(p.code("1234567"))
        assertNull(p.code("12345a"))
        assertNull(p.code("۱۲۳۴۵۶")) // Persian digits are not what the pairing screen shows; asked again, not guessed
    }

    @Test
    fun `the re-enable note never promises what the app may not do yet`() {
        fun snap(auto: Boolean, canWrite: Boolean) = CallAudioRuntime.Snapshot(
            state = CallAudioState.ACTIVE, card = CallAudioCard.Active, capability = CallAudioCapability.Unknown,
            confirmedOutcome = null, paired = true, autoReEnable = auto, canWriteSecureSettings = canWrite, serving = true,
        )
        assertEquals(R.string.callaudio_auto_on_note, p.autoReEnableNote(snap(auto = true, canWrite = true)))
        assertEquals(R.string.callaudio_auto_pending_note, p.autoReEnableNote(snap(auto = true, canWrite = false)))
        assertEquals(R.string.callaudio_auto_off_note, p.autoReEnableNote(snap(auto = false, canWrite = true)))
        assertEquals(R.string.callaudio_auto_off_note, p.autoReEnableNote(snap(auto = false, canWrite = false)))
    }
}
