package com.example.simcompanion.gateway.shell

import androidx.compose.runtime.saveable.SaverScope
import androidx.compose.ui.semantics.SemanticsProperties
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.gateway.pairing.GatewayPairing
import com.example.simcompanion.gateway.shell.model.GatewaySetupFlow
import com.example.simcompanion.gateway.shell.model.PermissionChecklist
import com.example.simcompanion.protocol.PairingState
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * The gateway shell's navigation (D17 step U6, ShellApp): Settings goes back to where it was opened. Opened from
 * Welcome on an unpaired phone, Back (the system's or the top bar's) returns to Welcome, not to Home outside the setup
 * (from where the next Back would leave the shell); opened from Home, it returns to Home. Its pages go back to Settings
 * and keep where Settings came from, also across a recreation (the route's saved state).
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w411dp-h2000dp")
class ShellNavigationTest {
    private val app get() = RuntimeEnvironment.getApplication()

    private fun s(id: Int) = app.getString(id)

    private var leaves = 0
    private val actions = ShellActions(leave = { leaves++ })

    private val unpaired = ShellFacts()

    private val paired = ShellFacts(
        pairing = GatewayPairing.Ui(state = PairingState.PAIRED),
        bluetoothOn = true,
        permissions = PermissionChecklist.Facts({ it in LinkTestController.REQUIRED_PERMISSIONS }, { false }, { false }),
    )

    /** The page's title: the one heading on screen. */
    private fun title(r: ShellRender): String =
        r.nodes(merged = false).single { SemanticsProperties.Heading in it.config }.texts().single()

    private fun tapDescribed(r: ShellRender, id: Int) = r.tap(r.clickables().single { it.descriptions() == listOf(s(id)) })

    private fun tapText(r: ShellRender, id: Int) = r.tap(r.clickables().first { s(id) in it.texts() })

    private fun systemBack(r: ShellRender) {
        r.activity.onBackPressedDispatcher.onBackPressed()
        r.layout()
    }

    @Test
    fun settingsOpenedFromWelcomeGoesBackToWelcome() {
        val r = ShellRender { ShellApp(unpaired, actions) }
        assertEquals(s(R.string.shell_welcome_title), title(r))

        tapDescribed(r, R.string.shell_settings_title)
        assertEquals(s(R.string.shell_settings_title), title(r))
        systemBack(r)
        assertEquals("system Back", s(R.string.shell_welcome_title), title(r))

        tapDescribed(r, R.string.shell_settings_title)
        tapDescribed(r, R.string.shell_back)
        assertEquals("the top bar's Back", s(R.string.shell_welcome_title), title(r))
        assertEquals("the shell is still open", 0, leaves)

        // A page of Settings goes back to Settings, which still goes back to Welcome.
        tapDescribed(r, R.string.shell_settings_title)
        tapText(r, R.string.shell_settings_licences)
        assertEquals(s(R.string.shell_settings_licences), title(r))
        systemBack(r)
        assertEquals(s(R.string.shell_settings_title), title(r))
        systemBack(r)
        assertEquals(s(R.string.shell_welcome_title), title(r))

        // Welcome is the first page: Back leaves the shell.
        systemBack(r)
        assertEquals(1, leaves)
    }

    @Test
    fun settingsOpenedFromHomeGoesBackToHome() {
        val r = ShellRender { ShellApp(paired, actions) }
        assertEquals(s(R.string.shell_home_title), title(r))
        tapDescribed(r, R.string.shell_settings_title)
        assertEquals(s(R.string.shell_settings_title), title(r))
        systemBack(r)
        assertEquals(s(R.string.shell_home_title), title(r))
        tapDescribed(r, R.string.shell_settings_title)
        tapDescribed(r, R.string.shell_back)
        assertEquals(s(R.string.shell_home_title), title(r))
        assertEquals(0, leaves)
    }

    @Test
    fun theRouteKeepsWhereSettingsCameFromAcrossARecreation() {
        val scope = SaverScope { true }
        val routes = GatewaySetupFlow.Step.entries.map { ShellRoute.Setup(it) } +
            listOf(GatewaySetupFlow.Step.WELCOME, GatewaySetupFlow.Step.HOME).flatMap {
                listOf(ShellRoute.Settings(it), ShellRoute.Licences(it), ShellRoute.Diagnostics(it))
            }
        for (route in routes) {
            val saved = with(ShellRoute.saver) { scope.save(route) }!!
            assertEquals(saved, route, ShellRoute.saver.restore(saved))
        }
        assertEquals(null, ShellRoute.saver.restore("settings"))
        assertEquals(null, ShellRoute.saver.restore("settings:NOWHERE"))
    }
}
