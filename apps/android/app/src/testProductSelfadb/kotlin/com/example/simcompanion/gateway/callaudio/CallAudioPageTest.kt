package com.example.simcompanion.gateway.callaudio

import android.view.View
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.ViewRootForTest
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.text.AnnotatedString
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.example.simcompanion.callaudio.CallAudioRuntime
import com.example.simcompanion.callaudio.SelfAdbClient
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.shell.ShellRender
import com.example.simcompanion.gateway.shell.semanticsNodes
import com.example.simcompanion.gateway.shell.sizeDp
import com.example.simcompanion.gateway.shell.texts
import com.example.simcompanion.selfadb.enable.EnableGuide
import com.example.simcompanion.selfadb.enable.EnableGuide.Flag
import com.example.simcompanion.selfadb.service.CallAudioCapability
import com.example.simcompanion.selfadb.service.CallAudioCard
import com.example.simcompanion.selfadb.service.CallAudioState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * The call-audio page and row (S5-d) over a fake route: the disclosure before setup, the person's own steps (every
 * button only opens a Settings page), the code box and the notification, the honest status with "In testing", the
 * re-enable switch, Forget with a confirmation, and the route held only while shown.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w411dp-h4000dp")
class CallAudioPageTest {
    private val app get() = RuntimeEnvironment.getApplication()
    private val POST = android.Manifest.permission.POST_NOTIFICATIONS

    private fun s(id: Int) = app.getString(id)

    private class FakeModel(var snap: CallAudioRuntime.Snapshot, var setup: EnableGuide.SetupFacts) : CallAudioPageModel {
        var holds = 0
        val opened = mutableListOf<EnableGuide.SettingsTarget>()
        val codes = mutableListOf<String>()
        var notices = 0
        var notificationsOn = true
        val autos = mutableListOf<Boolean>()
        var unpairs = 0
        var pairResult: SelfAdbClient.PairResult = SelfAdbClient.PairResult.Paired
        val listeners = mutableListOf<(CallAudioRuntime.Snapshot) -> Unit>()

        override val snapshot get() = snap

        override fun hold(): AutoCloseable {
            holds++
            return AutoCloseable { holds-- }
        }

        override fun observe(listener: (CallAudioRuntime.Snapshot) -> Unit): AutoCloseable {
            listeners += listener
            return AutoCloseable { listeners -= listener }
        }

        fun emit(s: CallAudioRuntime.Snapshot) {
            snap = s
            listeners.toList().forEach { it(s) }
        }

        override fun facts() = setup

        override fun open(target: EnableGuide.SettingsTarget): Boolean {
            events += "open"
            return opened.add(target)
        }

        val beside = mutableListOf<EnableGuide.SettingsTarget>()

        override fun openBeside(target: EnableGuide.SettingsTarget): Boolean {
            events += "beside"
            return beside.add(target)
        }

        override fun pair(code: String, done: (SelfAdbClient.PairResult) -> Unit) {
            codes += code
            done(pairResult)
        }

        override fun showCodeNotification(): Boolean {
            notices++
            events += "notice"
            return notificationsOn
        }

        var missing = emptyList<String>()
        val events = mutableListOf<String>()

        override fun missingPermissions() = missing

        override fun setAutoReEnable(on: Boolean) {
            autos += on
            emit(snap.copy(autoReEnable = on))
        }

        override fun unpair() {
            unpairs++
        }
    }

    private fun snap(
        card: CallAudioCard,
        state: CallAudioState,
        paired: Boolean,
        auto: Boolean = true,
        canWrite: Boolean = false,
    ) = CallAudioRuntime.Snapshot(
        state = state, card = card, capability = CallAudioCapability.Unknown, confirmedOutcome = null,
        paired = paired, autoReEnable = auto, canWriteSecureSettings = canWrite,
        serving = state == CallAudioState.ACTIVE,
    )

    private val notSetUp = snap(CallAudioCard.NeedsSetup, CallAudioState.NEEDS_SETUP, paired = false)
    private val ready = snap(CallAudioCard.Active, CallAudioState.ACTIVE, paired = true, canWrite = true)
    private fun facts(dev: Flag, dbg: Flag, paired: Boolean = false) = EnableGuide.SetupFacts(dev, dbg, paired, false)

    private fun texts(r: ShellRender) = r.nodes(merged = false).flatMap { it.texts() }

    private fun button(r: ShellRender, id: Int): SemanticsNode =
        r.clickables().first { s(id) in it.texts() && it.config.getOrNull(SemanticsProperties.Role) == Role.Button }

    private fun tap(r: ShellRender, id: Int) {
        r.tap(button(r, id))
        r.layout()
    }

    /** What the page asked Android for, and the step it runs after the dialog (held until the test answers). */
    private val asked = mutableListOf<List<String>>()
    private var afterAsk: (() -> Unit)? = null

    /** The page's lifecycle, moved by the test: STARTED/RESUMED while it shows, CREATED once Settings covers it. */
    private class Screen : LifecycleOwner {
        val registry = LifecycleRegistry.createUnsafe(this).apply { currentState = Lifecycle.State.RESUMED }
        override val lifecycle: Lifecycle get() = registry
    }

    private val screen = Screen()

    private fun page(model: FakeModel) = ShellRender {
        CompositionLocalProvider(LocalLifecycleOwner provides screen) {
            CallAudioPage(model, onBack = {}) { permissions, then ->
                asked += permissions
                afterAsk = then
            }
        }
    }

    private fun covered(r: ShellRender) {
        screen.registry.currentState = Lifecycle.State.CREATED
        r.layout()
    }

    private fun shown(r: ShellRender) {
        screen.registry.currentState = Lifecycle.State.RESUMED
        r.layout()
    }

    @Test
    fun `before setup the page first says what the route is and uses, then the checklist and one step`() {
        val model = FakeModel(notSetUp, facts(Flag.OFF, Flag.OFF))
        val r = page(model)
        val first = texts(r)
        for (id in listOf(
            R.string.callaudio_how_helper, R.string.callaudio_how_local, R.string.callaudio_how_switch,
            R.string.callaudio_how_paired_devices, R.string.callaudio_status_needs_setup, R.string.callaudio_pill_in_testing,
        )) assertTrue(s(id), s(id) in first)
        assertFalse("no step before Continue", s(R.string.callaudio_check_developer) in first)
        assertEquals("the route runs while the page shows", 1, model.holds)

        tap(r, R.string.callaudio_continue)
        val steps = texts(r)
        for (id in listOf(
            R.string.callaudio_check_developer, R.string.callaudio_check_wireless, R.string.callaudio_check_paired,
            R.string.callaudio_step_developer_title, R.string.callaudio_open_about_phone,
        )) assertTrue(s(id), s(id) in steps)
        // The disclosure stays on the page, below the steps.
        assertTrue(s(R.string.callaudio_how_local) in steps)

        tap(r, R.string.callaudio_open_about_phone)
        assertEquals("the button only opens About phone", listOf(EnableGuide.SettingsTarget.DEVICE_INFO), model.opened)
        assertEquals(0, model.notices)
    }

    @Test
    fun `at the pairing step Settings opens beside the page, no notification while it shows, and the code box pairs`() {
        val model = FakeModel(notSetUp, facts(Flag.ON, Flag.ON))
        model.pairResult = SelfAdbClient.PairResult.WrongCode
        val r = page(model)
        tap(r, R.string.callaudio_continue)
        assertTrue(s(R.string.callaudio_step_pair_title) in texts(r))
        tap(r, R.string.callaudio_open_beside)
        assertEquals(listOf(EnableGuide.SettingsTarget.DEVELOPER_OPTIONS), model.beside)
        assertEquals("never full screen at this step", emptyList<EnableGuide.SettingsTarget>(), model.opened)
        assertEquals("split screen: the page still shows, so no notification (S7 F4)", 0, model.notices)
        assertFalse(s(R.string.callaudio_no_notification) in texts(r))

        assertTrue("Pair waits for six digits", SemanticsProperties.Disabled in button(r, R.string.callaudio_pair).config)
        val field = r.nodes(merged = false).first { SemanticsActions.SetText in it.config }
        field.config[SemanticsActions.SetText].action!!.invoke(AnnotatedString("12 34-56x7"))
        r.layout()
        assertFalse(SemanticsProperties.Disabled in button(r, R.string.callaudio_pair).config)
        tap(r, R.string.callaudio_pair)
        assertEquals("only the digits, at most six", listOf("123456"), model.codes)
        assertTrue(s(R.string.callaudio_pair_wrong_code) in texts(r))
    }

    @Test
    fun `at the pairing step the missing permissions are asked first, then Settings beside the page`() {
        val model = FakeModel(notSetUp, facts(Flag.ON, Flag.ON))
        model.missing = listOf(POST, CallAudioSetupPresenter.LOCAL_NETWORK)
        val r = page(model)
        tap(r, R.string.callaudio_continue)
        tap(r, R.string.callaudio_open_beside)
        assertEquals(listOf(listOf(POST, CallAudioSetupPresenter.LOCAL_NETWORK)), asked)
        assertTrue("nothing before the person answers", model.events.isEmpty())

        model.notificationsOn = false // the person said no to notifications
        afterAsk!!.invoke()
        r.layout()
        assertEquals("then Settings beside the page", listOf("beside"), model.events)
        covered(r) // this phone opened Settings full screen
        assertEquals(listOf("beside", "notice"), model.events)
        shown(r)
        assertTrue("a refusal leaves the page's own code box", s(R.string.callaudio_no_notification) in texts(r))
        assertTrue(s(R.string.callaudio_code_split_screen) in texts(r))
    }

    /**
     * S7 F4: the notification is the fallback for a phone that opened Settings full screen over the page, posted when
     * the page stops after the button, once per press; never without the press, never while the page shows beside it.
     */
    @Test
    fun `the code notification goes up only when Settings covers the page after the button, once per press`() {
        val model = FakeModel(notSetUp, facts(Flag.ON, Flag.ON))
        val r = page(model)
        tap(r, R.string.callaudio_continue)
        covered(r)
        shown(r)
        assertEquals("no press, no notification", 0, model.notices)

        tap(r, R.string.callaudio_open_beside)
        assertEquals(0, model.notices)
        covered(r)
        assertEquals(1, model.notices)
        shown(r)
        covered(r)
        assertEquals("once per press", 1, model.notices)
        shown(r)
        tap(r, R.string.callaudio_open_beside)
        covered(r)
        assertEquals(2, model.notices)
        assertEquals(listOf("beside", "notice", "beside", "notice"), model.events)
    }

    @Test
    fun `only the pairing step asks, and never once everything is granted`() {
        val model = FakeModel(notSetUp, facts(Flag.ON, Flag.OFF))
        model.missing = listOf(POST)
        val r = page(model)
        tap(r, R.string.callaudio_continue)
        tap(r, R.string.callaudio_open_developer_options)
        assertEquals("the Wireless debugging step opens Settings without asking", emptyList<List<String>>(), asked)
        assertEquals(listOf("open"), model.events)

        val granted = FakeModel(notSetUp, facts(Flag.ON, Flag.ON))
        val r2 = page(granted)
        tap(r2, R.string.callaudio_continue)
        tap(r2, R.string.callaudio_open_beside)
        assertEquals(emptyList<List<String>>(), asked)
        assertEquals(listOf("beside"), granted.events)
    }

    @Test
    fun `with notifications off the page says so and keeps its own code box`() {
        val model = FakeModel(notSetUp, facts(Flag.ON, Flag.ON)).apply { notificationsOn = false }
        val r = page(model)
        tap(r, R.string.callaudio_continue)
        tap(r, R.string.callaudio_open_beside)
        covered(r)
        shown(r)
        val t = texts(r)
        assertTrue(s(R.string.callaudio_no_notification) in t)
        assertTrue(s(R.string.callaudio_code_split_screen) in t)
    }

    @Test
    fun `once serving it reads ready with in testing, never works, and has the switch and Forget`() {
        val model = FakeModel(ready, facts(Flag.ON, Flag.ON, paired = true))
        val r = page(model)
        val t = texts(r)
        for (id in listOf(
            R.string.callaudio_status_ready, R.string.callaudio_pill_in_testing, R.string.callaudio_testing_note,
            R.string.callaudio_auto_title, R.string.callaudio_auto_on_note, R.string.callaudio_how_header,
        )) assertTrue(s(id), s(id) in t)
        assertFalse(s(R.string.shell_pill_works) in t)
        assertFalse("no Continue once paired", s(R.string.callaudio_continue) in t)
        assertFalse("no setup steps once paired", s(R.string.callaudio_check_developer) in t)

        val switch = r.nodes().single { it.config.getOrNull(SemanticsProperties.Role) == Role.Switch }
        r.tap(switch)
        r.layout()
        assertEquals(listOf(false), model.autos)
        assertTrue(s(R.string.callaudio_auto_off_note) in texts(r))

        assertNull(r.dialog())
        tap(r, R.string.callaudio_forget)
        assertEquals("a tap only asks", 0, model.unpairs)
        fun confirmation(): ViewRootForTest = r.dialog() ?: throw AssertionError("no confirmation")
        val dialogTexts = confirmation().semanticsNodes(merged = false).flatMap { it.texts() }
        assertTrue(s(R.string.callaudio_forget_confirm_body) in dialogTexts)
        fun dialogButton(id: Int) = confirmation().semanticsNodes()
            .single { it.texts() == listOf(s(id)) && SemanticsActions.OnClick in it.config }
        r.tap(confirmation(), dialogButton(R.string.callaudio_cancel))
        assertEquals(0, model.unpairs)
        tap(r, R.string.callaudio_forget)
        r.tap(confirmation(), dialogButton(R.string.callaudio_forget_confirm))
        assertEquals(1, model.unpairs)
        assertNull(r.dialog())
    }

    @Test
    fun `the switch on without Android's permission yet says when it will work`() {
        val model = FakeModel(ready.copy(canWriteSecureSettings = false), facts(Flag.ON, Flag.ON, paired = true))
        val r = page(model)
        assertTrue(s(R.string.callaudio_auto_pending_note) in texts(r))
        assertFalse(s(R.string.callaudio_auto_on_note) in texts(r))
    }

    @Test
    fun `turned off after a restart, the page offers Developer options and the status follows the route`() {
        val off = snap(CallAudioCard.DisconnectedAfterReboot, CallAudioState.DISCONNECTED_AFTER_REBOOT, paired = true, auto = false)
        val model = FakeModel(off, facts(Flag.ON, Flag.OFF, paired = true))
        val r = page(model)
        assertTrue(s(R.string.callaudio_status_off_after_restart) in texts(r))
        tap(r, R.string.callaudio_open_developer_options)
        assertEquals(listOf(EnableGuide.SettingsTarget.DEVELOPER_OPTIONS), model.opened)

        model.emit(ready)
        r.layout()
        assertTrue(s(R.string.callaudio_status_ready) in texts(r))
        assertFalse(s(R.string.callaudio_open_developer_options) in texts(r))
    }

    @Test
    fun `the route is held and watched only while the page or the row shows`() {
        val model = FakeModel(notSetUp, facts(Flag.OFF, Flag.OFF))
        var show by mutableStateOf(0)
        var opens = 0
        val r = ShellRender {
            when (show) {
                0 -> CallAudioPage(model, onBack = {}) { _, then -> then() }
                1 -> CallAudioRow(model, onOpen = { opens++ })
                else -> Unit
            }
        }
        assertEquals(1, model.holds)
        assertEquals(1, model.listeners.size)
        show = 1
        r.layout()
        assertEquals(1, model.holds)
        val row = r.clickables().single { s(R.string.callaudio_title) in it.texts() }
        assertTrue(s(R.string.callaudio_status_needs_setup) in row.texts())
        assertTrue(s(R.string.callaudio_pill_in_testing) in row.texts())
        r.tap(row)
        assertEquals(1, opens)
        show = 2
        r.layout()
        assertEquals("released", 0, model.holds)
        assertEquals("no longer watched", 0, model.listeners.size)
    }

    @Test
    @Config(qualifiers = "fa-w411dp-h4000dp")
    fun `in Persian the page is right to left and every text comes from the Persian table`() {
        RuntimeEnvironment.setFontScale(2f)
        val model = FakeModel(notSetUp, facts(Flag.ON, Flag.ON))
        val r = page(model)
        assertEquals(View.LAYOUT_DIRECTION_RTL, r.activity.resources.configuration.layoutDirection)
        assertEquals("صدای تماس", s(R.string.callaudio_title))
        tap(r, R.string.callaudio_continue)
        val t = texts(r)
        for (id in listOf(
            R.string.callaudio_title, R.string.callaudio_pill_in_testing, R.string.callaudio_step_pair_title,
            R.string.callaudio_step_pair_body, R.string.callaudio_how_local,
        )) assertTrue(s(id), s(id) in t)
        val (w, h) = button(r, R.string.callaudio_open_beside).sizeDp(r.density)
        assertTrue("$w x $h", w >= 48f && h >= 48f)
    }
}
