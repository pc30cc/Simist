package com.example.simcompanion.gateway.shell

import androidx.activity.compose.BackHandler
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.gateway.pairing.GatewayPairing
import com.example.simcompanion.gateway.shell.model.GatewaySetupFlow
import com.example.simcompanion.gateway.shell.model.GatewayStatus
import com.example.simcompanion.gateway.shell.model.PermissionChecklist
import com.example.simcompanion.gateway.shell.screens.AccessStep
import com.example.simcompanion.gateway.shell.screens.BatteryStep
import com.example.simcompanion.gateway.shell.screens.BluetoothStep
import com.example.simcompanion.gateway.shell.screens.DiagnosticsPage
import com.example.simcompanion.gateway.shell.screens.HomeScreen
import com.example.simcompanion.gateway.shell.screens.LicencesScreen
import com.example.simcompanion.gateway.shell.screens.NearbyStep
import com.example.simcompanion.gateway.shell.screens.PairStep
import com.example.simcompanion.gateway.shell.screens.PairedStep
import com.example.simcompanion.gateway.shell.screens.SettingsScreen
import com.example.simcompanion.gateway.shell.screens.WelcomeScreen
import com.example.simcompanion.gateway.telephony.common.TelephonyPermission
import com.example.simcompanion.gateway.telephony.device.DeviceStatus

/**
 * What the gateway shell shows (D17 development preview, D21), read by [ShellActivity] from Android and from the
 * process-wide link controller. Plain values, so the screens can be rendered in host tests with any state.
 */
data class ShellFacts(
    /** `LinkTestController.state`. */
    val link: LinkTestController.State = LinkTestController.State(),
    /** `GatewayPairing.ui` of the controller's pairing; null while no pairing object exists (never paired). */
    val pairing: GatewayPairing.Ui? = null,
    /** `BluetoothAdapter.isEnabled`; false without an adapter. */
    val bluetoothOn: Boolean = false,
    /** Runtime permissions as Android reports them, plus whether the shell asked before. */
    val permissions: PermissionChecklist.Facts = PermissionChecklist.Facts({ false }, { false }, { false }),
    /** This app holds the default phone app role. */
    val holdsDialer: Boolean = false,
    /** `TelephonyGraph.ussdConsent` (always false: no consent screen exists). */
    val ussdConsent: Boolean = false,
    /** `telephonyGraph().deviceStatus.snapshot()`; null until read. */
    val device: DeviceStatus? = null,
    /** `PowerManager.isIgnoringBatteryOptimizations`; null when unknown. */
    val batteryUnrestricted: Boolean? = null,
    /** The app's own language (LocaleManager), named in that language; null when it follows the phone. */
    val language: String? = null,
    val versionName: String = "",
    val versionCode: Int = 0,
) {
    val nearbyGranted: Boolean get() = PermissionChecklist.requiredGranted(PermissionChecklist.Step.NEARBY, permissions.granted)

    val setup: GatewaySetupFlow.Facts get() = GatewaySetupFlow.Facts(nearbyGranted, bluetoothOn, pairing?.state)

    val status: GatewayStatus
        get() = GatewayStatus.of(
            GatewayStatus.Inputs(
                bluetoothPermissions = nearbyGranted,
                bluetoothOn = bluetoothOn,
                pairing = pairing?.state,
                verifying = pairing?.verifying == true,
                link = link,
            ),
        )

    /** The telephony permissions granted, as `ServedFeatures` and `CommandRouter` check them. */
    val telephonyGranted: Set<TelephonyPermission>
        get() = TelephonyPermission.entries.filter { permissions.granted(it.androidName) }.toSet()
}

/**
 * What the shell's buttons do; [ShellActivity] wires each one (the link controller, [PairingLauncher][com.example.
 * simcompanion.gateway.link.PairingLauncher], system settings pages). None of them is ever triggered by a launch extra.
 */
class ShellActions(
    val requestPermissions: (List<String>) -> Unit = {},
    val openAppSettings: () -> Unit = {},
    val turnOnBluetooth: () -> Unit = {},
    val pair: () -> Unit = {},
    val cancelPairing: () -> Unit = {},
    val forgetIphone: () -> Unit = {},
    val turnOnLink: () -> Unit = {},
    val restartLink: () -> Unit = {},
    val openDevelopmentScreens: () -> Unit = {},
    val openDialPad: () -> Unit = {},
    val openBatterySettings: () -> Unit = {},
    val openLanguageSettings: () -> Unit = {},
    val refresh: () -> Unit = {},
    val leave: () -> Unit = {},
)

/** Where the shell is: a setup step (Welcome and Home included), Settings, the licences or Diagnostics. */
sealed interface ShellRoute {
    data class Setup(val step: GatewaySetupFlow.Step) : ShellRoute
    data object Settings : ShellRoute
    data object Licences : ShellRoute
    data object Diagnostics : ShellRoute

    companion object {
        /** Kept across a recreation (saved state); never stored anywhere else, so every new start begins afresh. */
        val saver: Saver<ShellRoute, String> = Saver(
            save = {
                when (it) {
                    is Setup -> "setup:${it.step.name}"
                    Settings -> "settings"
                    Licences -> "licences"
                    Diagnostics -> "diagnostics"
                }
            },
            restore = { s ->
                when {
                    s.startsWith("setup:") -> GatewaySetupFlow.Step.entries.firstOrNull { it.name == s.removePrefix("setup:") }?.let(::Setup)
                    s == "settings" -> Settings
                    s == "licences" -> Licences
                    s == "diagnostics" -> Diagnostics
                    else -> null
                }
            },
        )
    }
}

/**
 * The gateway shell's navigation (no navigation library): route state and the system Back. A paired phone opens on
 * Home, any other on Welcome ([GatewaySetupFlow.start]). A pairing that completes moves the Pair step on to Paired, one
 * that is lost moves Paired back to Pair ([GatewaySetupFlow.settle]). Back walks the setup back ([GatewaySetupFlow.back])
 * and leaves the shell from Welcome and Home; Settings goes back to Home, its pages to Settings.
 */
@Composable
fun ShellApp(facts: ShellFacts, actions: ShellActions, diagnostics: @Composable () -> Unit = {}) {
    var route by rememberSaveable(stateSaver = ShellRoute.saver) {
        mutableStateOf<ShellRoute>(ShellRoute.Setup(GatewaySetupFlow.start(facts.setup)))
    }
    val current = route
    val shown = if (current is ShellRoute.Setup) {
        ShellRoute.Setup(GatewaySetupFlow.settle(current.step, facts.setup))
    } else {
        current
    }
    if (shown != current) SideEffect { route = shown }

    fun go(step: GatewaySetupFlow.Step) {
        route = ShellRoute.Setup(step)
    }

    fun next(step: GatewaySetupFlow.Step) = go(GatewaySetupFlow.next(step, facts.setup))

    BackHandler {
        when (val r = shown) {
            is ShellRoute.Setup -> GatewaySetupFlow.back(r.step, facts.setup)?.let(::go) ?: actions.leave()
            ShellRoute.Settings -> go(GatewaySetupFlow.Step.HOME)
            ShellRoute.Licences, ShellRoute.Diagnostics -> route = ShellRoute.Settings
        }
    }

    fun back(step: GatewaySetupFlow.Step): (() -> Unit)? = GatewaySetupFlow.back(step, facts.setup)?.let { { go(it) } }

    when (shown) {
        is ShellRoute.Setup -> when (val step = shown.step) {
            GatewaySetupFlow.Step.WELCOME -> WelcomeScreen(onStart = { next(step) }, onSettings = { route = ShellRoute.Settings })
            GatewaySetupFlow.Step.NEARBY -> NearbyStep(facts, actions, onBack = back(step), onNext = { next(step) })
            GatewaySetupFlow.Step.BLUETOOTH -> BluetoothStep(facts, actions, onBack = back(step), onNext = { next(step) })
            GatewaySetupFlow.Step.PAIR -> PairStep(facts, actions, onBack = back(step))
            GatewaySetupFlow.Step.PAIRED -> PairedStep(facts, onBack = back(step), onNext = { next(step) })
            GatewaySetupFlow.Step.ACCESS -> AccessStep(facts, actions, onBack = back(step), onNext = { next(step) })
            GatewaySetupFlow.Step.BATTERY -> BatteryStep(facts, actions, onBack = back(step), onNext = { next(step) })
            GatewaySetupFlow.Step.HOME -> HomeScreen(
                facts, actions,
                onSettings = { route = ShellRoute.Settings },
                onShowPairing = { go(GatewaySetupFlow.Step.PAIR) },
            )
        }
        ShellRoute.Settings -> SettingsScreen(
            facts, actions,
            onBack = { go(GatewaySetupFlow.Step.HOME) },
            onLicences = { route = ShellRoute.Licences },
            onDiagnostics = { route = ShellRoute.Diagnostics },
        )
        ShellRoute.Licences -> LicencesScreen(onBack = { route = ShellRoute.Settings })
        ShellRoute.Diagnostics -> DiagnosticsPage(onBack = { route = ShellRoute.Settings }, content = diagnostics)
    }
}
