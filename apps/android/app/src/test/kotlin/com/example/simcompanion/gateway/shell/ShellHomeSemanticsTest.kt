package com.example.simcompanion.gateway.shell

import android.Manifest
import androidx.compose.ui.platform.ViewRootForTest
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.gateway.pairing.GatewayPairing
import com.example.simcompanion.gateway.shell.model.GatewayStatus
import com.example.simcompanion.gateway.shell.model.PermissionChecklist
import com.example.simcompanion.gateway.shell.model.ServedFeatures
import com.example.simcompanion.gateway.shell.screens.HomeScreen
import com.example.simcompanion.gateway.shell.screens.StatusHero
import com.example.simcompanion.gateway.shell.screens.heroAction
import com.example.simcompanion.gateway.telephony.common.TelephonyPermission
import com.example.simcompanion.gateway.telephony.device.BatteryBucket
import com.example.simcompanion.gateway.telephony.device.DeviceStatus
import com.example.simcompanion.gateway.telephony.device.ServiceBucket
import com.example.simcompanion.gateway.telephony.device.SignalBucket
import com.example.simcompanion.gateway.telephony.device.SimStatus
import com.example.simcompanion.protocol.LinkState
import com.example.simcompanion.protocol.PairingState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * The gateway shell's Home (D17 step U6), read through Compose semantics as LinkTestButtonsTest does: for every
 * GatewayStatus the hero shows its title and detail in one polite live region (TalkBack reads a change without moving
 * focus) and at most one action, a Button of at least 48 dp that does that state's job; every clickable on Home is at
 * least 48 dp; call audio says "Not yet" with no switch; Forget this iPhone asks before it forgets (Keep forgets
 * nothing, Forget forgets once); the SIM card asks for phone access only (READ_PHONE_STATE, never CALL_PHONE, so
 * showing the SIM cards never shares Place calls); status parts are joined by each language's separator. A tall window,
 * so that every card is on screen.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w411dp-h4000dp")
class ShellHomeSemanticsTest {
    private val app get() = RuntimeEnvironment.getApplication()

    private fun s(id: Int) = app.getString(id)

    private val calls = mutableListOf<String>()

    private val actions = ShellActions(
        requestPermissions = { calls += "request ${it.sorted()}" },
        openAppSettings = { calls += "app settings" },
        turnOnBluetooth = { calls += "bluetooth" },
        pair = { calls += "pair" },
        cancelPairing = { calls += "cancel" },
        forgetIphone = { calls += "forget" },
        turnOnLink = { calls += "link on" },
        restartLink = { calls += "restart link" },
        openDevelopmentScreens = { calls += "development screens" },
        refresh = { calls += "refresh" },
    )

    private val allGranted = PermissionChecklist.Facts({ true }, { false }, { false })

    /** Everything granted, Bluetooth on, paired, an LK1 session on the pairing's keys that is READY. */
    private val linked = ShellFacts(
        link = LinkTestController.State(
            mode = LinkTestController.Mode.SESSION,
            auth = LinkTestController.Auth.NOISE_PAIRED_KEYS,
            phase = LinkTestController.Phase.SUBSCRIBED,
            linkState = LinkState.READY.name,
        ),
        pairing = GatewayPairing.Ui(state = PairingState.PAIRED),
        bluetoothOn = true,
        permissions = allGranted,
        // A synthetic phone: one SIM with a fictional carrier name.
        device = DeviceStatus(
            sims = listOf(
                SimStatus(
                    subscriptionId = 1, slotIndex = 0, displayName = null, carrierName = "Example Mobile",
                    countryIso = null, embedded = false, signal = SignalBucket.GOOD, network = "LTE",
                    service = ServiceBucket.IN_SERVICE, roaming = false,
                ),
            ),
            defaultVoiceSubscriptionId = 1,
            defaultSmsSubscriptionId = 1,
            battery = BatteryBucket.HIGH,
            charging = false,
            rolesHeld = emptySet(),
            permissionsGranted = TelephonyPermission.entries.toSet(),
        ),
    )

    @Test
    fun everyStatusIsReadOutPolitelyWithAtMostOneButton() {
        for (status in GatewayStatus.entries) {
            val taps = mutableListOf<GatewayStatus.Action>()
            val r = ShellRender { StatusHero(status) { taps += it } }
            val live = r.nodes().filter { it.config.getOrNull(SemanticsProperties.LiveRegion) == LiveRegionMode.Polite }
            assertEquals("$status: one live region", 1, live.size)
            assertEquals("$status", listOf(s(status.title), s(status.detail)), live.single().texts())
            val action = status.action
            val clickables = r.clickables()
            if (action == null) {
                assertTrue("$status: no button", clickables.isEmpty())
                continue
            }
            val button = clickables.single()
            assertTrue("$status: Role.Button", button.isButton())
            assertEquals("$status", listOf(s(action.label)), button.texts())
            val (w, h) = button.sizeDp(r.density)
            assertTrue("$status: $w x $h dp", w >= 48f && h >= 48f)
            r.tap(button)
            assertEquals("$status", listOf(action), taps)
        }
    }

    @Test
    fun eachHeroActionDoesItsJob() {
        fun run(action: GatewayStatus.Action, facts: ShellFacts = ShellFacts()): List<String> {
            calls.clear()
            heroAction(action, facts, actions) { calls += "show pairing" }
            return calls.toList()
        }
        val nearby = LinkTestController.REQUIRED_PERMISSIONS.sorted()
        assertEquals(listOf("request $nearby"), run(GatewayStatus.Action.ALLOW_NEARBY))
        // After a permanent denial Android shows no question: app settings instead.
        val denied = ShellFacts(permissions = PermissionChecklist.Facts({ false }, { true }, { false }))
        assertEquals(listOf("app settings"), run(GatewayStatus.Action.ALLOW_NEARBY, denied))
        assertEquals(listOf("bluetooth"), run(GatewayStatus.Action.TURN_ON_BLUETOOTH))
        assertEquals(listOf("show pairing"), run(GatewayStatus.Action.SHOW_CODE))
        assertEquals(listOf("pair", "show pairing"), run(GatewayStatus.Action.PAIR))
        assertEquals(listOf("development screens"), run(GatewayStatus.Action.OPEN_DEVELOPMENT_SCREENS))
        assertEquals(listOf("link on"), run(GatewayStatus.Action.TURN_ON_LINK))
        assertEquals(listOf("restart link"), run(GatewayStatus.Action.RESTART_LINK))
    }

    @Test
    fun homeShowsTheStatusOfItsFacts() {
        val r = ShellRender { HomeScreen(ShellFacts(), actions, onSettings = {}, onShowPairing = {}) }
        val hero = r.nodes().single { it.config.getOrNull(SemanticsProperties.LiveRegion) == LiveRegionMode.Polite }
        assertEquals(listOf(s(R.string.shell_status_permissions_title), s(R.string.shell_status_permissions_detail)), hero.texts())
        r.tap(r.clickables().first { it.texts() == listOf(s(R.string.shell_allow)) })
        assertEquals(listOf("request ${listOf(Manifest.permission.BLUETOOTH_ADVERTISE, Manifest.permission.BLUETOOTH_CONNECT).sorted()}"), calls)

        val linkedHome = ShellRender { HomeScreen(linked, actions, onSettings = {}, onShowPairing = {}) }
        val linkedHero = linkedHome.nodes().single { it.config.getOrNull(SemanticsProperties.LiveRegion) == LiveRegionMode.Polite }
        assertEquals(listOf(s(R.string.shell_status_linked_title), s(R.string.shell_status_linked_detail)), linkedHero.texts())
    }

    @Test
    fun everyClickableOnHomeIsAtLeast48Dp() {
        for (facts in listOf(ShellFacts(), linked, linked.copy(device = linked.device!!.copy(permissionsGranted = emptySet())))) {
            var settings = 0
            val r = ShellRender { HomeScreen(facts, actions, onSettings = { settings++ }, onShowPairing = {}) }
            val clickables = r.clickables()
            assertTrue(clickables.isNotEmpty())
            for (c in clickables) {
                val (w, h) = c.sizeDp(r.density)
                assertTrue("${c.texts()}${c.descriptions()}: $w x $h dp", w >= 48f && h >= 48f)
                val role = c.config.getOrNull(SemanticsProperties.Role)
                assertTrue("${c.texts()}${c.descriptions()}: role $role", role == Role.Button)
            }
            r.tap(clickables.single { it.descriptions() == listOf(s(R.string.shell_settings_title)) })
            assertEquals(1, settings)
        }
    }

    @Test
    fun callAudioSaysNotYetAndHasNoSwitch() {
        val r = ShellRender { HomeScreen(linked, actions, onSettings = {}, onShowPairing = {}) }
        val texts = r.nodes(merged = false).flatMap { it.texts() }
        val title = texts.indexOf(s(R.string.shell_card_call_audio))
        assertTrue("call audio card", title >= 0)
        assertEquals(s(R.string.shell_pill_not_yet), texts[title + 1])
        assertTrue(s(R.string.shell_call_audio_body) in texts)
        assertTrue(s(R.string.shell_call_audio_why) in texts)
        for (n in r.nodes(merged = false)) {
            assertTrue("no toggle", SemanticsProperties.ToggleableState !in n.config)
            val role = n.config.getOrNull(SemanticsProperties.Role)
            assertTrue("role $role", role != Role.Switch && role != Role.Checkbox && role != Role.RadioButton)
        }
    }

    @Test
    fun forgetThisIphoneAsksFirst() {
        val r = ShellRender { HomeScreen(linked, actions, onSettings = {}, onShowPairing = {}) }
        fun forget() = r.clickables().single { it.texts() == listOf(s(R.string.shell_forget_iphone)) }
        assertTrue(forget().isButton())
        assertNull("no confirmation before the tap", r.dialog())
        calls.clear()
        r.tap(forget())
        assertEquals("a tap opens the confirmation; nothing is forgotten yet", emptyList<String>(), calls)

        // The confirmation: our title and text (the iPhone must forget this phone too), Forget and Keep, as buttons.
        fun confirmation(): ViewRootForTest = r.dialog() ?: throw AssertionError("the confirmation is not showing")
        val texts = confirmation().semanticsNodes(merged = false).flatMap { it.texts() }
        assertTrue("$texts", s(R.string.shell_forget_title) in texts && s(R.string.shell_forget_body) in texts)
        fun button(id: Int) = confirmation().semanticsNodes()
            .single { it.texts() == listOf(s(id)) && SemanticsActions.OnClick in it.config }
            .also { assertTrue(it.isButton()) }

        // Keep: nothing is forgotten and the confirmation closes.
        r.tap(confirmation(), button(R.string.shell_forget_keep))
        assertEquals("Keep forgets nothing", emptyList<String>(), calls)
        assertNull("Keep closes the confirmation", r.dialog())

        // Asked again, Forget forgets once and closes it.
        r.tap(forget())
        r.tap(confirmation(), button(R.string.shell_forget_confirm))
        assertEquals("Forget forgets once", listOf("forget"), calls)
        assertNull("Forget closes the confirmation", r.dialog())
    }

    /** Home on a phone that has not granted phone access: the SIM card asks for it. */
    private val noPhoneAccess = linked.copy(
        permissions = PermissionChecklist.Facts(
            granted = { it in LinkTestController.REQUIRED_PERMISSIONS },
            refusedForGood = { false },
            rationale = { false },
        ),
        device = linked.device!!.copy(permissionsGranted = emptySet()),
    )

    @Test
    fun theSimCardAsksForPhoneAccessOnly() {
        val r = ShellRender { HomeScreen(noPhoneAccess, actions, onSettings = {}, onShowPairing = {}) }
        val texts = r.nodes(merged = false).flatMap { it.texts() }
        val title = texts.indexOf(s(R.string.shell_sim_needs_access))
        assertTrue("$texts", title >= 0)
        assertEquals("its own reason, not Place calls'", s(R.string.shell_sim_access_body), texts[title + 1])
        assertTrue(s(R.string.shell_access_place_calls_body) !in texts)

        // Its Allow is the first one on Home (the SIM card comes before what the iPhone can use).
        calls.clear()
        r.tap(r.clickables().first { it.texts() == listOf(s(R.string.shell_allow)) })
        assertEquals("READ_PHONE_STATE alone", listOf("request ${listOf(Manifest.permission.READ_PHONE_STATE)}"), calls)
        assertEquals(listOf(TelephonyPermission.READ_PHONE_STATE.androidName), PermissionChecklist.SIM_CARDS)
        // Granting it shares no catalogue feature (placing calls needs CALL_PHONE, which only its own Fix asks for).
        assertEquals(emptyList<Any>(), ServedFeatures.from(setOf(TelephonyPermission.READ_PHONE_STATE), false, false))
        calls.clear()
        val fix = r.clickables().filter { it.texts() == listOf(s(R.string.shell_feature_fix)) }
        r.tap(fix.last()) // Place calls is the last family with a Fix (ServedFeatures.Feature order)
        val placeCallsAsk = listOf(Manifest.permission.CALL_PHONE, Manifest.permission.READ_PHONE_STATE).sorted()
        assertEquals(listOf("request $placeCallsAsk"), calls)

        // After a permanent denial of READ_PHONE_STATE: app settings, never the question again.
        val denied = noPhoneAccess.copy(
            permissions = PermissionChecklist.Facts(
                granted = { it in LinkTestController.REQUIRED_PERMISSIONS },
                refusedForGood = { it == Manifest.permission.READ_PHONE_STATE },
                rationale = { false },
            ),
        )
        val d = ShellRender { HomeScreen(denied, actions, onSettings = {}, onShowPairing = {}) }
        calls.clear()
        d.tap(d.clickables().first { it.texts() == listOf(s(R.string.shell_open_app_settings)) })
        assertEquals(listOf("app settings"), calls)
    }

    private fun statusLines(r: ShellRender): List<String> = r.nodes(merged = false).flatMap { it.texts() }

    @Test
    fun statusPartsAreJoinedByTheLanguagesSeparator() {
        val r = ShellRender { HomeScreen(linked, actions, onSettings = {}, onShowPairing = {}) }
        val signal = s(R.string.shell_signal_bars).format(SignalBucket.GOOD.ordinal, 4)
        val join = s(R.string.shell_status_join)
        val line = join.format(join.format(signal, s(R.string.shell_signal_good)), s(R.string.shell_service_in))
        assertTrue("${statusLines(r)}", line in statusLines(r))
        assertTrue(join.format(s(R.string.shell_battery_high), s(R.string.shell_battery_not_charging)) in statusLines(r))
    }

    @Test
    @Config(qualifiers = "fa-w411dp-h4000dp")
    fun persianStatusPartsUseTheArabicCommaInIsolates() {
        val r = ShellRender { HomeScreen(linked, actions, onSettings = {}, onShowPairing = {}) }
        val battery = "\u200F\u2068${s(R.string.shell_battery_high)}\u2069\u060C \u2068${s(R.string.shell_battery_not_charging)}\u2069"
        assertTrue("$battery in ${statusLines(r)}", battery in statusLines(r))
        assertTrue(statusLines(r).none { " · " in it })
    }

    @Test
    @Config(qualifiers = "ar-w411dp-h4000dp")
    fun arabicStatusPartsUseTheArabicCommaInIsolates() {
        val r = ShellRender { HomeScreen(linked, actions, onSettings = {}, onShowPairing = {}) }
        val battery = "\u200F\u2068${s(R.string.shell_battery_high)}\u2069\u060C \u2068${s(R.string.shell_battery_not_charging)}\u2069"
        assertTrue("$battery in ${statusLines(r)}", battery in statusLines(r))
        assertTrue(statusLines(r).none { " · " in it })
    }
}
