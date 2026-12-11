package com.example.simcompanion.gateway.shell

import androidx.compose.runtime.Composable
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.shell.model.GatewaySetupFlow
import com.example.simcompanion.gateway.shell.model.PermissionChecklist
import com.example.simcompanion.gateway.shell.screens.AccessStep
import com.example.simcompanion.gateway.shell.screens.BatteryStep
import com.example.simcompanion.gateway.shell.screens.BluetoothStep
import com.example.simcompanion.gateway.shell.screens.HomeScreen
import com.example.simcompanion.gateway.shell.screens.LicencesScreen
import com.example.simcompanion.gateway.shell.screens.NearbyStep
import com.example.simcompanion.gateway.shell.screens.PairStep
import com.example.simcompanion.gateway.shell.screens.PairedStep
import com.example.simcompanion.gateway.shell.screens.SettingsScreen
import com.example.simcompanion.gateway.shell.screens.WelcomeScreen
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * Every page of the gateway shell as Material 3 draws it (owner decision D37), read through Compose semantics: one
 * heading, the page's title; every clickable a button (Role.Button, the list rows included) of at least 48 dp; no
 * switch, checkbox or radio button anywhere; and the numbered steps say "Setup n of 5" as a state description, the
 * other pages not. A tall window, so that every row is on screen.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w411dp-h4000dp")
class ShellPagesSemanticsTest {
    private val app get() = RuntimeEnvironment.getApplication()

    private fun s(id: Int) = app.getString(id)

    private val actions = ShellActions()

    /** Nothing granted yet, Bluetooth off: every row of the steps offers its Allow. */
    private val fresh = ShellFacts()

    private val nearbyOnly = ShellFacts(
        permissions = PermissionChecklist.Facts(
            granted = { it in PermissionChecklist.Item.NEARBY.permissions },
            refusedForGood = { false },
            rationale = { false },
        ),
    )

    private class Page(val title: Int, val step: Int, val content: @Composable () -> Unit)

    private val pages = listOf(
        Page(R.string.shell_welcome_title, 0) { WelcomeScreen(onStart = {}, onSettings = {}) },
        Page(R.string.shell_nearby_title, 1) { NearbyStep(fresh, actions, onBack = {}, onNext = {}) },
        Page(R.string.shell_bluetooth_title, 2) { BluetoothStep(nearbyOnly, actions, onBack = {}, onNext = {}) },
        Page(R.string.shell_pair_title, 3) { PairStep(nearbyOnly, actions, onBack = {}) },
        Page(R.string.shell_paired_title, 3) { PairedStep(nearbyOnly, onBack = {}, onNext = {}) },
        Page(R.string.shell_access_title, 4) { AccessStep(nearbyOnly, actions, onBack = {}, onNext = {}) },
        Page(R.string.shell_battery_title, 5) { BatteryStep(nearbyOnly, actions, onBack = {}, onNext = {}) },
        Page(R.string.shell_home_title, 0) { HomeScreen(fresh, actions, onSettings = {}, onShowPairing = {}) },
        Page(R.string.shell_settings_title, 0) { SettingsScreen(fresh, actions, onBack = {}, onLicences = {}, onDiagnostics = {}) },
        Page(R.string.shell_settings_licences, 0) { LicencesScreen(onBack = {}) },
    )

    @Test
    fun everyPageHasOneHeadingItsTitle() {
        for (page in pages) {
            val r = ShellRender(page.content)
            val headings = r.nodes(merged = false).filter { SemanticsProperties.Heading in it.config }
            assertEquals(s(page.title), listOf(s(page.title)), headings.map { it.texts().single() })
        }
    }

    @Test
    fun everyClickableIsAButtonOfAtLeast48Dp() {
        for (page in pages) {
            val r = ShellRender(page.content)
            val clickables = r.clickables()
            assertTrue(s(page.title), clickables.isNotEmpty())
            for (c in clickables) {
                val what = "${s(page.title)}: ${c.texts()}${c.descriptions()}"
                val (w, h) = c.sizeDp(r.density)
                assertTrue("$what: $w x $h dp", w >= 48f && h >= 48f)
                assertEquals("$what: role", Role.Button, c.config.getOrNull(SemanticsProperties.Role))
            }
            for (n in r.nodes(merged = false)) {
                assertTrue("${s(page.title)}: no toggle", SemanticsProperties.ToggleableState !in n.config)
                val role = n.config.getOrNull(SemanticsProperties.Role)
                assertTrue("${s(page.title)}: role $role", role != Role.Switch && role != Role.Checkbox && role != Role.RadioButton)
            }
        }
    }

    /** A product build has no development screens: Settings shows no Developer section and no row that opens them. */
    @Test
    fun settingsInAProductBuildHasNoDeveloperSection() {
        var opened = 0
        val r = ShellRender {
            SettingsScreen(fresh.copy(developmentScreens = false), ShellActions(openDevelopmentScreens = { opened++ }),
                onBack = {}, onLicences = {}, onDiagnostics = {})
        }
        val texts = r.nodes(merged = false).flatMap { it.texts() }
        assertFalse(s(R.string.shell_settings_developer) in texts)
        assertFalse(s(R.string.shell_settings_open_dev) in texts)
        for (id in listOf(R.string.shell_settings_language, R.string.shell_settings_diagnostics, R.string.shell_settings_licences)) {
            assertTrue(s(id), r.clickables().any { s(id) in it.texts() })
        }
        assertEquals(0, opened)
    }

    /** Settings' rows are buttons themselves (Language, Diagnostics, Licences, Open development screens); About is not. */
    @Test
    fun settingsRowsAreButtonsAndAboutIsNot() {
        val r = ShellRender { SettingsScreen(fresh, actions, onBack = {}, onLicences = {}, onDiagnostics = {}) }
        val rows = listOf(
            R.string.shell_settings_language,
            R.string.shell_settings_diagnostics,
            R.string.shell_settings_licences,
            R.string.shell_settings_open_dev,
        )
        for (id in rows) {
            val row = r.clickables().single { s(id) in it.texts() }
            assertEquals(s(id), Role.Button, row.config.getOrNull(SemanticsProperties.Role))
        }
        assertTrue(r.clickables().none { s(R.string.shell_settings_about) in it.texts() })
    }

    @Test
    fun numberedStepsSayWhichStepTheyAre() {
        for (page in pages) {
            val r = ShellRender(page.content)
            val states = r.nodes(merged = false).mapNotNull { it.config.getOrNull(SemanticsProperties.StateDescription) }
            if (page.step == 0) {
                assertEquals(s(page.title), emptyList<String>(), states)
            } else {
                val label = app.getString(R.string.shell_setup_step, page.step, GatewaySetupFlow.NUMBERED)
                assertEquals(s(page.title), listOf(label), states)
            }
        }
    }
}
