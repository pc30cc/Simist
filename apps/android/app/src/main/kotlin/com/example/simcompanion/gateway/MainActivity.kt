package com.example.simcompanion.gateway

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.PrimaryTabRow
import androidx.compose.material3.Surface
import androidx.compose.material3.Tab
import androidx.compose.material3.Text
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import com.example.simcompanion.core.capability.AndroidCapabilityEvaluator
import com.example.simcompanion.gateway.link.L2capBulkProbe
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.gateway.link.LinkTestService
import com.example.simcompanion.gateway.link.NoiseFixture
import com.example.simcompanion.gateway.ui.DiagnosticsScreen
import com.example.simcompanion.gateway.ui.LinkTestScreen
import com.example.simcompanion.gateway.ui.PairingActions

class MainActivity : ComponentActivity() {
    companion object {
        /**
         * `adb shell am start … --ez sc_link_test true` opens the link test and starts it (debug builds only:
         * [LaunchExtras], PRIVACY_DATA_MAP RG6; other builds start it from the screen's buttons): the LT1 echo test,
         * which a gateway with a pairing refuses unless a debug build also gets EXTRA_LINK_UNAUTHENTICATED.
         */
        const val EXTRA_LINK_TEST = "sc_link_test"

        /** With EXTRA_LINK_TEST: `--es sc_link_mode session` starts an LK1 session instead of the LT1 echo test. */
        const val EXTRA_LINK_MODE = "sc_link_mode"

        /**
         * Debug extras for unattended device runs (lk1-pairing-qa-run.sh; debug builds): open a pairing window as the Pair
         * button does (its QR is shown on screen and read from there), or press Cancel or Unpair. There is no extra that
         * confirms a pairing: only a PAIRING session's key confirmation stores one (ADR-0007 rev 2). Each acts once per
         * launch, never again when the activity is recreated ([applyLaunch]).
         */
        const val EXTRA_PAIRING_OPEN = "sc_pairing_open"
        const val EXTRA_PAIRING_UNPAIR = "sc_pairing_unpair"
        const val EXTRA_PAIRING_CANCEL = "sc_pairing_cancel"

        /**
         * Debug builds only, with EXTRA_LINK_TEST: `--ez sc_link_unauthenticated true` lets a gateway that has never set
         * up pairing run the LK1 session without authentication (lk1-reconnect-run.sh). Without it, it starts none. It
         * also lets a paired gateway run the LT1 echo test (no `sc_link_mode`), which never authenticates; without it a
         * paired gateway refuses that test (LinkTestController.startRefusal). A paired gateway's session authenticates
         * with or without it. Each `sc_link_test` launch sets the opt-in anew; it stays in the process until the next
         * one or until the process ends. A recreation of the activity (a configuration change, a restore after process
         * death) or a relaunch from Recents applies neither the opt-in nor the start again ([applyLaunch]).
         */
        const val EXTRA_LINK_UNAUTHENTICATED = "sc_link_unauthenticated"

        /**
         * Debug builds only, with EXTRA_LINK_TEST: `--es sc_l2cap_probe "count=20,sizes=16:1024:65000,stale=1"` runs the
         * BULK channel probe after the first authenticated READY (L2capBulkProbe; lk1-l2cap-run.sh).
         */
        const val EXTRA_L2CAP_PROBE = "sc_l2cap_probe"

        /**
         * Debug builds only (ADR-0009 decision 8): `am start --activity-single-top -n …/…MainActivity --ei
         * sc_synthetic_event N` sends N synthetic test events over the running authenticated LK1 session (one at a time,
         * each followed by a probe; `SYNTH queued …` then `SYNTH acked …` or `SYNTH not acknowledged …` under SCLinkTest).
         * Refused in release builds. Sent once per `am start`, never again when the activity is recreated ([applyLaunch]).
         */
        const val EXTRA_SYNTHETIC_EVENT = "sc_synthetic_event"

        /**
         * Debug builds only: let the QA run screenshot the pairing QR (lk1-pairing-qa-run.sh); otherwise FLAG_SECURE. A
         * setting of this activity, not a command: it lasts across a recreation (saved state), an `am start` into the
         * running activity without the extra leaves it as it is, and a new activity starts with FLAG_SECURE ([applyLaunch]).
         */
        const val EXTRA_PAIRING_ALLOW_SCREENSHOT = "sc_pairing_allow_screenshot"

        private const val STATE_TAB = "tab"
        private const val STATE_SECURE_QR = "secure_qr"

        /**
         * Whether this creation of the activity is a launch whose extras are to be acted on: a fresh start by an intent
         * (`am start` into no running activity, the launcher). Not a recreation, which has saved state: after a
         * configuration change (dark mode, font scale, locale; the activity has no configChanges) Android creates the
         * activity again with its current intent, the last one onNewIntent stored with setIntent; after process death
         * (a restore from Recents) with the intent that first launched it. Not a relaunch from Recents of a task that
         * has no activity left: Android starts the activity with no saved state and the task's base intent, marked
         * FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY. The base intent is the one that started the task, replaced by each
         * `am start --activity-single-top` delivered to the activity as the task's root (ActivityStarter), so it can be
         * the last run command, one with `sc_pairing_unpair` for example. A task has no activity left after the process
         * died while the activity was in the foreground (no saved state yet, so Android drops the activity), then a tap
         * on its card or the crash dialog's "Open app again"; after Back finished the activity (Android 14 and later
         * finish a task's root on Back unless the home screen launched it with its MAIN/LAUNCHER intent, which
         * `adb shell am start -n` does not; Android 13 moves the task to the back); after a reboot (Recents keeps the
         * task, but not its intent's extras). In each the extras are those of a launch that already acted.
         */
        internal fun isLaunch(savedInstanceState: Bundle?, intent: Intent): Boolean =
            savedInstanceState == null && (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) == 0

        /**
         * A launch extra for the link test or a pairing window shows the link test tab: debug builds only
         * ([LaunchExtras.opensLinkTest], PRIVACY_DATA_MAP RG6).
         */
        private fun opensLinkTab(intent: Intent): Boolean = LaunchExtras.opensLinkTest(BuildConfig.DEBUG, intent)

        fun modeOf(intent: Intent): LinkTestController.Mode =
            if (intent.getStringExtra(EXTRA_LINK_MODE) == "session") LinkTestController.Mode.SESSION else LinkTestController.Mode.ECHO
    }

    private var linkTest: LinkTestController? = null
    private var permissionsGranted by mutableStateOf(false)

    /**
     * False only after a debug build's QA extra: the pairing QR may then be screenshot. Kept in the saved state, so a
     * recreation keeps it (a release build never reads it back: always true there). Internal for host tests.
     */
    internal var secureQr by mutableStateOf(true)
        private set

    /**
     * 0 diagnostics, 1 link test; a launch extra for the link test or pairing selects 1 at that launch, a recreation
     * keeps the tab shown before it. Internal for host tests.
     */
    internal var tab by mutableIntStateOf(0)

    private val requestPermissions = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        permissionsGranted = linkTest?.hasPermissions() == true
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val collector = PlatformFactsCollector(this)
        // The controller is process-wide and runs inside LinkTestService (a foreground service), so
        // the link test keeps working when this activity is not on screen.
        val controller = if (BuildConfig.LINK_TEST_ENABLED) LinkTestController.get(applicationContext) else null
        linkTest = controller
        permissionsGranted = controller?.hasPermissions() == true
        // A recreation or a relaunch from Recents gets an earlier launch's intent again: it must not act on it again
        // (an unpair of the owner's pairing, a synthetic event the run did not trigger, the echo test on a paired debug
        // gateway; verifier findings on EV-B04-BG-2 F8). A launch acts once: here or in onNewIntent. What a launch may
        // ask depends on the build (applyLaunch: LaunchExtras, RG6, then the controller's start gate).
        val launch = isLaunch(savedInstanceState, intent)
        if (BuildConfig.DEBUG && savedInstanceState != null) secureQr = savedInstanceState.getBoolean(STATE_SECURE_QR, true)
        if (controller != null && launch) applyLaunch(controller, intent)

        tab = if (controller != null && launch && opensLinkTab(intent)) 1 else savedInstanceState?.getInt(STATE_TAB) ?: 0
        // Development debug builds only: an entry beside the two tabs opens customer sign-in (ADR-0013, D21); it is never
        // the selected tab, so the development screens stay the default on every launch.
        val account = AccountEntry.find(this)
        setContent {
            MaterialTheme(colorScheme = if (isSystemInDarkTheme()) darkColorScheme() else lightColorScheme()) {
                Surface(modifier = Modifier.fillMaxSize()) {
                    Column(modifier = Modifier.fillMaxSize().safeDrawingPadding()) {
                        if (controller != null) {
                            PrimaryTabRow(selectedTabIndex = tab) {
                                Tab(selected = tab == 0, onClick = { tab = 0 }, text = { Text(stringResource(R.string.tab_diagnostics)) })
                                Tab(selected = tab == 1, onClick = { tab = 1 }, text = { Text(stringResource(R.string.tab_link_test)) })
                                if (account != null) {
                                    Tab(selected = false, onClick = { startActivity(account.intent) }, text = { Text(account.label) })
                                }
                            }
                        }
                        Box(modifier = Modifier.weight(1f)) {
                            if (tab == 1 && controller != null) {
                                LinkTestScreen(
                                    state = controller.state,
                                    pairing = controller.pairingState,
                                    hasPermissions = permissionsGranted,
                                    onRequestPermissions = {
                                        requestPermissions.launch(LinkTestController.REQUIRED_PERMISSIONS + LinkTestController.NOTIFICATION_PERMISSION)
                                    },
                                    onStart = { LinkTestService.start(this@MainActivity) },
                                    onStartSession = { LinkTestService.start(this@MainActivity, LinkTestController.Mode.SESSION) },
                                    onStop = { LinkTestService.stop(this@MainActivity) },
                                    pairingActions = PairingActions(
                                        onPair = { beginPairing(controller) },
                                        onCancel = { controller.pairing?.cancel() },
                                        onUnpair = { controller.pairing?.unpair() },
                                    ),
                                    secureQr = secureQr,
                                )
                            } else {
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
            }
        }
    }

    // `am start … --ez sc_link_test true` on an activity that already exists arrives here, not in
    // onCreate (observed on the gateway phone after an `adb install -r`, TEST_RESULTS #70).
    // Each `am start` acts once here: setIntent makes it the intent a later recreation gets, which does not act on it.
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        linkTest?.let { applyLaunch(it, intent) }
        if (linkTest != null && opensLinkTab(intent)) tab = 1
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putInt(STATE_TAB, tab)
        outState.putBoolean(STATE_SECURE_QR, secureQr)
    }

    /**
     * Acts on a launch's extras, once per launch: from onCreate only at a launch ([isLaunch]), and from onNewIntent for
     * each `am start` into the running activity. Every extra but one is a command, which must not act again from the
     * same intent at a recreation or a relaunch from Recents:
     * - The noise fixture (`sc_noise_static`, `sc_noise_psk`, with `sc_noise_public` and `sc_pairing_attempt` a PB1
     *   window; [applyNoiseFixture]): a command. The controller keeps the keys for the process, so a running session
     *   loses nothing when a recreation in the same process skips it (NoiseFixture.read also removed the extras from
     *   the intent it read). After process death nothing runs (LinkTestService is START_NOT_STICKY) and the keys are
     *   gone, like the opt-in; applying the old launch's fixture then would open a PB1 window nobody asked for and make
     *   the next session use fixture keys instead of the stored pairing (start() prefers them). A run launches it again.
     * - `sc_link_test` (start the test), `sc_link_unauthenticated` and `sc_l2cap_probe` ([applyLinkExtras]): commands.
     *   The opt-in and the probe plan stay in the controller for the process; set again from an old intent, the opt-in
     *   restarted the unauthenticated echo test on a paired gateway (F8).
     * - `sc_pairing_open`, `sc_pairing_cancel`, `sc_pairing_unpair`: commands. Again from an old intent, Unpair would
     *   forget the owner's pairing outside the agreed steps, and Pair would open a window and restart the session.
     * - `sc_synthetic_event`: a command. Again from an old intent it would send an event the run did not trigger.
     * - `sc_pairing_allow_screenshot`: a setting of this activity ([secureQr]), not of the process. A recreation keeps
     *   it through the saved state instead of reading the old intent (which after a later `am start` without the extra
     *   no longer carries it); an `am start` without the extra leaves it as it is, as before, and a new activity (a
     *   fresh launch, a relaunch from Recents) starts with FLAG_SECURE.
     * Debug builds only, as before: the pairing extras and the screenshot setting ([applyPairingExtras]), the opt-in and
     * the probe plan ([applyLinkExtras]); the controller refuses synthetic events in a release build. Debug builds only
     * since PRIVACY_DATA_MAP RG6 ([LaunchExtras]; the activity is exported, so any installed app can send these): the
     * noise fixture (a release build removes its extras unread, NoiseFixture.discard), the `sc_link_test` start and the
     * link test tab. The two gates compose in that order: a release build's launch starts nothing, so the controller's
     * start gate (LinkTestController.startRefusal: no LT1 echo on a paired gateway without the opt-in) only ever sees a
     * launch's start in a debug build, where it applies as to a tap; a release build's echo test starts only from the
     * screen's button, which a paired phone greys out, and the same gate refuses it there too.
     */
    private fun applyLaunch(controller: LinkTestController, intent: Intent) {
        applyNoiseFixture(controller, intent)
        applyLinkExtras(controller, intent)
        val startMode = LaunchExtras.linkTestStart(BuildConfig.DEBUG, intent)
        if (startMode != null && controller.hasPermissions()) LinkTestService.start(this, startMode)
        applyPairingExtras(controller, intent)
        applySyntheticEvents(controller, intent)
    }

    /**
     * Pair (ADR-0007): open a window on the gateway's stored key and make sure an LK1 session that authenticates with
     * it is running (a running echo test or fixture-key session is restarted). Once the window is open, a running
     * session's idle pause after failed handshakes ends at once (LinkTestController.resumeDiscoveryNow, LINK.md 5.1 "Idle
     * restart"): this is the only caller, so only a person at the gateway, never a peer, ends that pause early. Host
     * test: MainActivityPairTest (through `sc_pairing_open`; mutation KB43).
     */
    private fun beginPairing(controller: LinkTestController) {
        if (!controller.hasPermissions()) {
            controller.reportError("Bluetooth permissions not granted")
            return
        }
        val p = controller.pairingForUse()
        when {
            !controller.isRunning -> LinkTestService.start(this, LinkTestController.Mode.SESSION)
            controller.sessionNeedsRestartForPairing() -> controller.restart(LinkTestController.Mode.SESSION)
        }
        p.begin { controller.resumeDiscoveryNow("pairing window opened") }
    }

    /**
     * A link-test launch says whether a debug gateway may run a test without authentication (a session without a
     * pairing, the echo test with one). Once per launch ([applyLaunch]).
     */
    private fun applyLinkExtras(controller: LinkTestController, intent: Intent) {
        if (!intent.getBooleanExtra(EXTRA_LINK_TEST, false)) return
        controller.allowUnauthenticated = BuildConfig.DEBUG && intent.getBooleanExtra(EXTRA_LINK_UNAUTHENTICATED, false)
        controller.l2capProbe = if (BuildConfig.DEBUG) L2capBulkProbe.Plan.parse(intent.getStringExtra(EXTRA_L2CAP_PROBE)) else null
    }

    /**
     * `--ei sc_synthetic_event N`: the controller refuses it in a release build and without an authenticated session.
     * Once per launch ([applyLaunch]; a recreation, which gets this intent back, does not call this).
     */
    private fun applySyntheticEvents(controller: LinkTestController, intent: Intent) {
        if (!intent.hasExtra(EXTRA_SYNTHETIC_EVENT)) return
        controller.sendSyntheticEvents(intent.getIntExtra(EXTRA_SYNTHETIC_EVENT, 0))
    }

    /** Debug builds only; once per launch ([applyLaunch]). */
    private fun applyPairingExtras(controller: LinkTestController, intent: Intent) {
        if (!BuildConfig.DEBUG) return
        if (intent.hasExtra(EXTRA_PAIRING_ALLOW_SCREENSHOT)) secureQr = !intent.getBooleanExtra(EXTRA_PAIRING_ALLOW_SCREENSHOT, false)
        if (intent.getBooleanExtra(EXTRA_PAIRING_CANCEL, false)) controller.cancelPairingForLaunch()
        if (intent.getBooleanExtra(EXTRA_PAIRING_UNPAIR, false)) controller.unpairForLaunch()
        if (intent.getBooleanExtra(EXTRA_PAIRING_OPEN, false)) beginPairing(controller)
    }

    override fun onResume() {
        super.onResume()
        permissionsGranted = linkTest?.hasPermissions() == true
    }

    /**
     * B02 spike debug fixture: Noise keys, or a PB1 pairing window, from launch extras (NoiseFixture), debug builds only
     * ([LaunchExtras]: other builds remove the extras unread). Once per launch ([applyLaunch]).
     */
    private fun applyNoiseFixture(controller: LinkTestController, intent: Intent) {
        when (val f = LaunchExtras.noiseFixture(BuildConfig.DEBUG, intent) { controller.note("LK1 pairing window $it") }) {
            NoiseFixture.Outcome.Absent -> Unit
            is NoiseFixture.Outcome.Invalid -> controller.reportError("Noise fixture refused: ${f.reason}")
            is NoiseFixture.Outcome.Keys -> controller.useNoise(f.keyring)
            is NoiseFixture.Outcome.Pairing -> {
                controller.useNoise(f.keyring, "pairing window keys")
                f.keyring.openWindow()
            }
        }
    }

    // No onDestroy stop: the service owns the test's lifetime; the user stops it with Stop.
}
