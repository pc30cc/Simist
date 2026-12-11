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
import com.example.simcompanion.gateway.media.CallAudioSetupUi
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
    /** The app's own language (LocaleManager), named in that language with no region; null when it follows the phone. */
    val language: String? = null,
    /** The same language as one of the app's four ([ShellLanguage]); null when it follows the phone. */
    val languageChoice: ShellLanguage? = null,
    val versionName: String = "",
    val versionCode: Int = 0,
    /**
     * The call-audio route's screens (`FlavorCallAudioPorts.setupUi`, WS-SELFADB S5-d): null in a build without the
     * route, where Welcome and Home keep the "Not yet" call-audio row.
     */
    val callAudio: CallAudioSetupUi? = null,
    /** Whether the build has the development screens (MainActivity): false in a product build, which has no Developer row. */
    val developmentScreens: Boolean = true,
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
 * simcompanion.gateway.link.PairingLauncher], system settings pages, the app's language). None of them is ever triggered by a launch extra.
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
    /** Sets the app's own language (null: the phone's); Android then recreates the activity in that language. */
    val chooseLanguage: (ShellLanguage?) -> Unit = {},
    val refresh: () -> Unit = {},
    val leave: () -> Unit = {},
)

/**
 * Where the shell is: a setup step (Welcome and Home included), Settings, the licences, Diagnostics or the call-audio
 * page. Settings and its pages remember the step Settings was opened from ([from]: Welcome or Home), so Back returns
 * there; the call-audio page remembers the step it was opened from the same way.
 */
sealed interface ShellRoute {
    data class Setup(val step: GatewaySetupFlow.Step) : ShellRoute
    data class Settings(val from: GatewaySetupFlow.Step) : ShellRoute
    data class Licences(val from: GatewaySetupFlow.Step) : ShellRoute
    data class Diagnostics(val from: GatewaySetupFlow.Step) : ShellRoute
    data class CallAudio(val from: GatewaySetupFlow.Step) : ShellRoute

    companion object {
        /** Kept across a recreation (saved state); never stored anywhere else, so every new start begins afresh. */
        val saver: Saver<ShellRoute, String> = Saver(
            save = {
                when (it) {
                    is Setup -> "setup:${it.step.name}"
                    is Settings -> "settings:${it.from.name}"
                    is Licences -> "licences:${it.from.name}"
                    is Diagnostics -> "diagnostics:${it.from.name}"
                    is CallAudio -> "callaudio:${it.from.name}"
                }
            },
            restore = { s ->
                val step = GatewaySetupFlow.Step.entries.firstOrNull { it.name == s.substringAfter(':') }
                if (step == null) {
                    null
                } else {
                    when (s.substringBefore(':')) {
                        "setup" -> Setup(step)
                        "settings" -> Settings(step)
                        "licences" -> Licences(step)
                        "diagnostics" -> Diagnostics(step)
                        "callaudio" -> CallAudio(step)
                        else -> null
                    }
                }
            },
        )
    }
}

/**
 * The gateway shell's navigation (no navigation library): route state and the system Back. A paired phone opens on
 * Home, any other on Welcome ([GatewaySetupFlow.start]). A pairing that completes moves the Pair step on to Paired, one
 * that is lost moves Paired back to Pair ([GatewaySetupFlow.settle]). Back walks the setup back ([GatewaySetupFlow.back])
 * and leaves the shell from Welcome and Home; Settings goes back to the step it was opened from (Welcome or Home, so an
 * unpaired phone is not dropped on Home outside the setup), its pages to Settings. The call-audio page (only in a build
 * that carries the route, [ShellFacts.callAudio]) goes back to the step it was opened from; restored in a build without
 * the route, it goes straight back there.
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

    fun settings(from: GatewaySetupFlow.Step) {
        route = ShellRoute.Settings(from)
    }

    fun callAudio(from: GatewaySetupFlow.Step) {
        route = ShellRoute.CallAudio(from)
    }

    BackHandler {
        when (val r = shown) {
            is ShellRoute.Setup -> GatewaySetupFlow.back(r.step, facts.setup)?.let(::go) ?: actions.leave()
            is ShellRoute.Settings -> go(r.from)
            is ShellRoute.Licences -> settings(r.from)
            is ShellRoute.Diagnostics -> settings(r.from)
            is ShellRoute.CallAudio -> go(r.from)
        }
    }

    fun back(step: GatewaySetupFlow.Step): (() -> Unit)? = GatewaySetupFlow.back(step, facts.setup)?.let { { go(it) } }

    when (shown) {
        is ShellRoute.Setup -> when (val step = shown.step) {
            GatewaySetupFlow.Step.WELCOME -> WelcomeScreen(
                onStart = { next(step) },
                onSettings = { settings(step) },
                callAudio = facts.callAudio,
                onCallAudio = { callAudio(step) },
            )
            GatewaySetupFlow.Step.NEARBY -> NearbyStep(facts, actions, onBack = back(step), onNext = { next(step) })
            GatewaySetupFlow.Step.BLUETOOTH -> BluetoothStep(facts, actions, onBack = back(step), onNext = { next(step) })
            GatewaySetupFlow.Step.PAIR -> PairStep(facts, actions, onBack = back(step))
            GatewaySetupFlow.Step.PAIRED -> PairedStep(facts, onBack = back(step), onNext = { next(step) })
            GatewaySetupFlow.Step.ACCESS -> AccessStep(facts, actions, onBack = back(step), onNext = { next(step) })
            GatewaySetupFlow.Step.BATTERY -> BatteryStep(facts, actions, onBack = back(step), onNext = { next(step) })
            GatewaySetupFlow.Step.HOME -> HomeScreen(
                facts, actions,
                onSettings = { settings(step) },
                onShowPairing = { go(GatewaySetupFlow.Step.PAIR) },
                onCallAudio = { callAudio(step) },
            )
        }
        is ShellRoute.Settings -> SettingsScreen(
            facts, actions,
            onBack = { go(shown.from) },
            onLicences = { route = ShellRoute.Licences(shown.from) },
            onDiagnostics = { route = ShellRoute.Diagnostics(shown.from) },
        )
        is ShellRoute.Licences -> LicencesScreen(onBack = { settings(shown.from) })
        is ShellRoute.Diagnostics -> DiagnosticsPage(onBack = { settings(shown.from) }, content = diagnostics)
        is ShellRoute.CallAudio -> {
            val ui = facts.callAudio
            if (ui != null) ui.Page(onBack = { go(shown.from) }) else SideEffect { go(shown.from) }
        }
    }
}
