package com.example.simcompanion.gateway.shell

import android.Manifest
import android.app.LocaleManager
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.annotation.VisibleForTesting
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.core.content.ContextCompat
import com.example.simcompanion.core.capability.AndroidCapabilityEvaluator
import com.example.simcompanion.gateway.BuildConfig
import com.example.simcompanion.gateway.MainActivity
import com.example.simcompanion.gateway.PlatformFactsCollector
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.gateway.link.LinkTestService
import com.example.simcompanion.gateway.link.PairingLauncher
import com.example.simcompanion.gateway.media.FlavorCallAudioPorts
import com.example.simcompanion.gateway.pairing.GatewayPairing
import com.example.simcompanion.gateway.shell.model.GatewayStatus
import com.example.simcompanion.gateway.shell.model.PermissionChecklist
import com.example.simcompanion.gateway.telephony.common.TelephonyPermission
import com.example.simcompanion.gateway.telephony.common.TelephonyRole
import com.example.simcompanion.gateway.telephony.device.DeviceStatus
import com.example.simcompanion.gateway.telephony.telephonyGraph
import com.example.simcompanion.gateway.telephony.ui.DialerActivity
import com.example.simcompanion.gateway.ui.DiagnosticsScreen
import com.example.simcompanion.gateway.ui.theme.ShellTheme
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/**
 * The gateway shell (D17 development preview, D21; docs/design/D17-UI-PLAN.md): setup, Home status board and Settings
 * over the same process-wide link controller and pairing as the development screens. Since WS-SELFADB S6 (owner D42)
 * it is the app in every product channel ([shellRuns]; src/product/AndroidManifest.xml: the alias is the only
 * launcher, MainActivity is removed, Settings has no Developer row). In development it is declared only in the
 * developmentDebug manifest: not exported itself, its own task. Since the owner's handover (2026-12-08: "why is Android
 * still in developer mode") the app's icon opens it, through the exported launcher alias `shell.ShellLauncher` that the
 * same manifest declares (MainActivity loses its LAUNCHER filter there and only there); the development screens open
 * from Settings' Developer row and the alias's static shortcut, and every run script's explicit `am start -n
 * …/MainActivity` still lands on MainActivity. Every other variant finishes it at once: the guard below checks the flavor
 * itself, not only the manifest (labDebug is a debug build with the link test on; review A4), and CI runs
 * ShellLauncherTest in labDebug too, where otherFlavorsHaveNoShell checks its merged manifest.
 *
 * It takes no command from its intent: no extra is read, there is no onNewIntent, and no service, pairing window or
 * synthetic event starts until a button is tapped, with one exception: with a stored pairing it turns the paired link
 * on by itself when it comes to the front and the link is off ([turnOnLinkWhenOff], GatewayStatus.LINK_OFF), the same
 * start as Turn on link (the launch extras of MainActivity stay MainActivity's;
 * ShellActivityExtrasTest). What it reads is refreshed when the screen comes back, after a permission answer, when
 * Bluetooth turns on or off, and by Refresh; it never polls.
 *
 * The SIM cards, battery, roles and the USSD flag come from the process-wide telephony graph ([telephonyGraph], the
 * data source D17-UI-PLAN.md names). Reading it builds the graph if nothing has yet, as the development dial pad, the
 * command router or a pairing's start-up clean-up (CommandHost.forgetPairing) would: the graph then keeps its own files
 * (no_backup/telephony: the operation journal and its fingerprint key), its two call notification channels and, once
 * READ_PHONE_STATE is granted, its SIM listeners, for the life of the process. The shell itself stores nothing (review
 * SEC-R2-2): which permissions Android's answers to its own requests refused (PermissionChecklist.Refusals, so that a
 * permanent denial offers app settings) is kept in memory for the life of the process ([ShellRefusals]).
 * ShellActivityExtrasTest pins it: a launch adds nothing outside the graph's files and channels, nothing at all once the
 * graph exists, and no shell preferences.
 */
/**
 * "Open development screens" (Settings' Developer row and the DEVELOPMENT_TEST hero action): an explicit intent for
 * MainActivity in a new task, with FLAG_ACTIVITY_REORDER_TO_FRONT (review R2-AND-1). It is no longer the launcher intent,
 * which opens this shell since the owner's handover (2026-12-08). A run script starts MainActivity's task with
 * `am start -n …/MainActivity`, a base intent with no action or category, as this one; the static shortcut starts it
 * with action VIEW, whose filter differs from this intent's, so without the flag Android could start a second
 * MainActivity on top (Diagnostics tab, none of the running test's screen state). With it the existing MainActivity is
 * moved to the front and gets onNewIntent with no extras, which acts on nothing and keeps its tab. Not seen on a device.
 */
internal fun developmentScreensIntent(context: Context, product: Boolean = BuildConfig.PRODUCT): Intent? =
    if (product) {
        null // A product build has no development screens (WS-SELFADB S6: MainActivity is not in its manifest).
    } else {
        Intent().setClassName(context, MainActivity::class.java.name).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            .addFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
    }

/**
 * Whether this build runs the shell (otherwise it finishes at once): every product channel build (WS-SELFADB S6, owner
 * D42), and development debug builds with the link test (the D17 preview, D21). Not lab builds (a debug build with the
 * link test on; review A4), not development release builds. Parameters, so the rule is host-tested for every build.
 */
internal fun shellRuns(product: Boolean, debug: Boolean, flavor: String, linkTest: Boolean): Boolean {
    if (product) return true
    return debug && flavor == "development" && linkTest
}

/**
 * Whether the shell turns the link on by itself (owner handover 2026-12-08): only from [GatewayStatus.LINK_OFF], the
 * status whose button is Turn on link (Bluetooth permissions granted, Bluetooth on, the stored pairing PAIRED, no link
 * thread). Never without a pairing, during a pairing, with Bluetooth off or a permission missing, after a failed start
 * (LINK_FAILED keeps its Try again button), while a development test runs, or while the session already runs.
 */
internal fun turnsLinkOnByItself(status: GatewayStatus): Boolean = status == GatewayStatus.LINK_OFF

/**
 * What Android's answers to the shell's own permission requests refused, in memory for the life of the process and
 * never stored (review SEC-R2-2; the shell adds no stored data, PRIVACY_DATA_MAP). It outlives a recreation of the
 * activity, not the process: after a process end a permission refused for good needs one more refused answer before the
 * shell offers app settings again (review A3: only a repeated refusal counts as permanent).
 */
internal object ShellRefusals {
    @Volatile
    var value = PermissionChecklist.Refusals()
}

class ShellActivity : ComponentActivity() {
    private var env by mutableStateOf(Env())

    /** What the shell reads from Android, as one value, so that each refresh recomposes once. */
    private data class Env(
        val bluetoothOn: Boolean = false,
        val permissions: PermissionChecklist.Facts = PermissionChecklist.Facts({ false }, { false }, { false }),
        val holdsDialer: Boolean = false,
        val ussdConsent: Boolean = false,
        val device: DeviceStatus? = null,
        val batteryUnrestricted: Boolean? = null,
        val language: String? = null,
        val languageChoice: ShellLanguage? = null,
    )

    /** The permissions Android offered a rationale for just before the pending request (PermissionChecklist.afterAnswer). */
    private var rationaleBeforeRequest: Set<String> = emptySet()
    private val requestPermissions = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { answers ->
        recordAnswers(answers)
        refresh()
    }
    private val enableBluetooth = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) {
        refresh()
    }
    private val bluetoothChanged = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            refresh()
            turnOnLinkWhenOff()
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (!shellRuns(BuildConfig.PRODUCT, BuildConfig.DEBUG, BuildConfig.FLAVOR, BuildConfig.LINK_TEST_ENABLED)) {
            finish()
            return
        }
        // Edge to edge with the system's own bar styles (D37): transparent bars whose icons follow light or dark, as
        // Android's own apps draw them; ShellPage keeps its content out of them.
        enableEdgeToEdge()
        val controller = LinkTestController.get(applicationContext)
        val collector = PlatformFactsCollector(this)
        val actions = actions(controller)
        refresh()
        setContent {
            val link by controller.state.collectAsState()
            val pairing by controller.pairingState.collectAsState()
            val pairingUi: StateFlow<GatewayPairing.Ui?> = remember(pairing) { pairing?.ui ?: MutableStateFlow(null) }
            val ui by pairingUi.collectAsState()
            val e = env
            val facts = ShellFacts(
                link = link,
                pairing = ui,
                bluetoothOn = e.bluetoothOn,
                permissions = e.permissions,
                holdsDialer = e.holdsDialer,
                ussdConsent = e.ussdConsent,
                device = e.device,
                batteryUnrestricted = e.batteryUnrestricted,
                language = e.language,
                languageChoice = e.languageChoice,
                versionName = BuildConfig.VERSION_NAME,
                versionCode = BuildConfig.VERSION_CODE,
                callAudio = FlavorCallAudioPorts.setupUi,
                developmentScreens = !BuildConfig.PRODUCT,
            )
            ShellTheme {
                ShellApp(facts, actions) {
                    DiagnosticsScreen(
                        loadFacts = { collector.collect() },
                        evaluate = { AndroidCapabilityEvaluator.evaluate(it) },
                        plannedPermissions = collector.plannedPermissions,
                        buildLabel = "${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})",
                    )
                }
            }
        }
    }

    override fun onStart() {
        super.onStart()
        if (isFinishing) return
        ContextCompat.registerReceiver(
            this, bluetoothChanged, IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED), ContextCompat.RECEIVER_NOT_EXPORTED,
        )
    }

    override fun onStop() {
        super.onStop()
        runCatching { unregisterReceiver(bluetoothChanged) }
    }

    override fun onResume() {
        super.onResume()
        if (isFinishing) return
        refresh()
        turnOnLinkWhenOff()
    }

    /**
     * With a stored pairing, turns the paired link on when the shell shows and the link is off ([turnsLinkOnByItself]):
     * opening the app is enough, as a reboot is (BootReceiver), and an update of the app no longer leaves the iPhone at
     * "Can't reach your Android phone" until someone taps Turn on link (owner handover 2026-12-08). Read from the same
     * inputs as the Home status (ShellApp), at this moment.
     */
    private fun turnOnLinkWhenOff() {
        val controller = LinkTestController.get(applicationContext)
        val ui = controller.pairing?.ui?.value
        val status = GatewayStatus.of(
            GatewayStatus.Inputs(
                bluetoothPermissions = controller.hasPermissions(),
                bluetoothOn = env.bluetoothOn,
                pairing = ui?.state,
                verifying = ui?.verifying == true,
                link = controller.state.value,
            ),
        )
        if (turnsLinkOnByItself(status)) LinkTestService.start(this, LinkTestController.Mode.SESSION)
    }

    /**
     * The buttons: the link controller, the pairing (PairingLauncher, as MainActivity's Pair) and system pages.
     * Internal only so ShellActivityActionsTest can press them on a real ShellActivity (review AND-R3-2).
     */
    @VisibleForTesting
    internal fun actions(controller: LinkTestController) = ShellActions(
        requestPermissions = { permissions ->
            if (permissions.isNotEmpty()) {
                rationaleBeforeRequest = permissions.filter { shouldShowRequestPermissionRationale(it) }.toSet()
                requestPermissions.launch(permissions.toTypedArray())
            }
        },
        openAppSettings = {
            open(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null)))
        },
        turnOnBluetooth = { turnOnBluetooth() },
        pair = { PairingLauncher.begin(this, controller) },
        cancelPairing = { controller.pairing?.cancel() },
        forgetIphone = { controller.pairing?.unpair() },
        turnOnLink = { LinkTestService.start(this, LinkTestController.Mode.SESSION) },
        restartLink = { controller.restart(LinkTestController.Mode.SESSION) },
        openDevelopmentScreens = { developmentScreensIntent(this)?.let(::open) },
        openDialPad = { open(Intent(this, DialerActivity::class.java)) },
        openBatterySettings = { open(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)) },
        chooseLanguage = { choice ->
            // The app's own list (ShellLanguage), not Android's per-app page: that page offers Persian as Iran and
            // Afghanistan (owner, 2026-12-08). Android recreates this activity in the new language by itself.
            runCatching { getSystemService(LocaleManager::class.java)?.applicationLocales = ShellLanguage.localesFor(choice) }
        },
        refresh = { refresh() },
        leave = { finish() },
    )

    /** The system's Turn on Bluetooth question; it needs BLUETOOTH_CONNECT, which the Nearby step asks for first. */
    private fun turnOnBluetooth() {
        if (checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) != PackageManager.PERMISSION_GRANTED) return
        runCatching { enableBluetooth.launch(Intent(BluetoothAdapter.ACTION_REQUEST_ENABLE)) }
    }

    /** A system page or another screen of this app; a phone without that page leaves the shell as it is. */
    private fun open(intent: Intent) {
        runCatching { startActivity(intent) }
    }

    /** Keeps what one request's answer refused (review A3: asking alone marks nothing; Back is no denial). */
    private fun recordAnswers(answers: Map<String, Boolean>) {
        if (answers.isEmpty()) return
        val before = refusals()
        val after = PermissionChecklist.afterAnswer(before, answers, rationaleBeforeRequest) {
            shouldShowRequestPermissionRationale(it)
        }
        rationaleBeforeRequest = emptySet()
        ShellRefusals.value = after
    }

    private fun refusals() = ShellRefusals.value

    /** Reads again what the shell shows from Android (not the link or the pairing, which it collects as they change). */
    private fun refresh() {
        val all = (PermissionChecklist.Item.entries.flatMap { it.permissions } + TelephonyPermission.entries.map { it.androidName })
            .toSet()
        val granted = all.filter { checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }.toSet()
        val rationale = all.filter { shouldShowRequestPermissionRationale(it) }.toSet()
        val forGood = refusals().forGood
        val graph = runCatching { telephonyGraph() }.getOrNull()
        val appLocale = runCatching {
            getSystemService(LocaleManager::class.java)?.applicationLocales?.takeUnless { it.isEmpty }?.get(0)
        }.getOrNull()
        env = Env(
            bluetoothOn = runCatching { getSystemService(BluetoothManager::class.java)?.adapter?.isEnabled == true }
                .getOrDefault(false),
            permissions = PermissionChecklist.Facts(granted::contains, forGood::contains, rationale::contains),
            holdsDialer = runCatching { graph?.access?.holds(TelephonyRole.DIALER) == true }.getOrDefault(false),
            ussdConsent = graph?.ussdConsent == true,
            device = runCatching { graph?.deviceStatus?.snapshot() }.getOrNull(),
            batteryUnrestricted = runCatching {
                getSystemService(PowerManager::class.java)?.isIgnoringBatteryOptimizations(packageName)
            }.getOrNull(),
            // The language's own name with no region (owner, 2026-12-08: «فارسی», not "فارسی (ایران)"): the four
            // shipped names (D34) as ShellLanguage writes them, otherwise the system's name of the language alone, with
            // no case change in code (docs/l10n/STYLE.md section 1; review L10N-R2-2).
            language = appLocale?.let { ShellLanguage.of(it.toLanguageTag())?.endonym ?: it.getDisplayLanguage(it) },
            languageChoice = appLocale?.let { ShellLanguage.of(it.toLanguageTag()) },
        )
    }
}
