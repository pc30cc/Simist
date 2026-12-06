package com.example.simcompanion.gateway.shell

import android.Manifest
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.gateway.pairing.GatewayPairing
import com.example.simcompanion.gateway.shell.model.GatewayStatus
import com.example.simcompanion.gateway.shell.model.PermissionChecklist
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
 * least 48 dp; call audio says "Not yet" with no switch; Forget this iPhone asks before it forgets. A tall window, so
 * that every card is on screen.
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
        val forget = r.clickables().single { it.texts() == listOf(s(R.string.shell_forget_iphone)) }
        assertTrue(forget.isButton())
        calls.clear()
        r.tap(forget)
        assertEquals("a tap opens the confirmation; nothing is forgotten yet", emptyList<String>(), calls)
    }
}
