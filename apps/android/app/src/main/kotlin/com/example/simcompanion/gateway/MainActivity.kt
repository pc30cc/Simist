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
         * `adb shell am start … --ez sc_link_test true` opens the link test and starts it (development builds): the LT1
         * echo test, which a gateway with a pairing refuses unless a debug build also gets EXTRA_LINK_UNAUTHENTICATED.
         */
        const val EXTRA_LINK_TEST = "sc_link_test"

        /** With EXTRA_LINK_TEST: `--es sc_link_mode session` starts an LK1 session instead of the LT1 echo test. */
        const val EXTRA_LINK_MODE = "sc_link_mode"

        /**
         * Debug extras for unattended device runs (lk1-pairing-qa-run.sh; debug builds): open a pairing window as the Pair
         * button does (its QR is shown on screen and read from there), or press Cancel or Unpair. There is no extra that
         * confirms a pairing: only a PAIRING session's key confirmation stores one (ADR-0007 rev 2).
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
         * death) applies neither the opt-in nor the start again.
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
         * Refused in release builds.
         */
        const val EXTRA_SYNTHETIC_EVENT = "sc_synthetic_event"

        /** Debug builds only: let the QA run screenshot the pairing QR (lk1-pairing-qa-run.sh); otherwise FLAG_SECURE. */
        const val EXTRA_PAIRING_ALLOW_SCREENSHOT = "sc_pairing_allow_screenshot"

        private const val STATE_TAB = "tab"

        fun modeOf(intent: Intent): LinkTestController.Mode =
            if (intent.getStringExtra(EXTRA_LINK_MODE) == "session") LinkTestController.Mode.SESSION else LinkTestController.Mode.ECHO
    }

    private var linkTest: LinkTestController? = null
    private var permissionsGranted by mutableStateOf(false)

    /** False only after a debug build's QA extra: the pairing QR may then be screenshot. */
    private var secureQr by mutableStateOf(true)

    /** 0 diagnostics, 1 link test; a launch extra for the link test or pairing selects 1. */
    private var tab by mutableIntStateOf(0)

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
        val autoStart = controller != null &&
            (intent.getBooleanExtra(EXTRA_LINK_TEST, false) || intent.getBooleanExtra(EXTRA_PAIRING_OPEN, false))
        // A recreation (a configuration change, or a restore after process death) gets the launch intent again, with
        // saved state: it must not set the opt-in or start a test again (the echo test on a paired debug gateway with
        // nobody asking; verifier finding on EV-B04-BG-2 F8). A link-test launch acts once: here or in onNewIntent.
        val freshLaunch = savedInstanceState == null
        if (controller != null) applyNoiseFixture(controller, intent)
        if (controller != null && freshLaunch) applyLinkExtras(controller, intent)
        if (freshLaunch && autoStart && permissionsGranted && intent.getBooleanExtra(EXTRA_LINK_TEST, false)) {
            LinkTestService.start(this, modeOf(intent))
        }
        if (controller != null) applyPairingExtras(controller, intent)
        if (controller != null) applySyntheticEvents(controller, intent)

        tab = if (autoStart) 1 else savedInstanceState?.getInt(STATE_TAB) ?: 0
        setContent {
            MaterialTheme(colorScheme = if (isSystemInDarkTheme()) darkColorScheme() else lightColorScheme()) {
                Surface(modifier = Modifier.fillMaxSize()) {
                    Column(modifier = Modifier.fillMaxSize().safeDrawingPadding()) {
                        if (controller != null) {
                            PrimaryTabRow(selectedTabIndex = tab) {
                                Tab(selected = tab == 0, onClick = { tab = 0 }, text = { Text(stringResource(R.string.tab_diagnostics)) })
                                Tab(selected = tab == 1, onClick = { tab = 1 }, text = { Text(stringResource(R.string.tab_link_test)) })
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
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        linkTest?.let { applyNoiseFixture(it, intent) }
        linkTest?.let { applyLinkExtras(it, intent) }
        if (intent.getBooleanExtra(EXTRA_LINK_TEST, false) && linkTest?.hasPermissions() == true) {
            LinkTestService.start(this, modeOf(intent))
        }
        linkTest?.let { applyPairingExtras(it, intent) }
        linkTest?.let { applySyntheticEvents(it, intent) }
        if (linkTest != null && (intent.getBooleanExtra(EXTRA_LINK_TEST, false) || intent.getBooleanExtra(EXTRA_PAIRING_OPEN, false))) tab = 1
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putInt(STATE_TAB, tab)
    }

    /**
     * Pair (ADR-0007): open a window on the gateway's stored key and make sure an LK1 session that authenticates with
     * it is running (a running echo test or fixture-key session is restarted).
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
        p.begin()
    }

    /**
     * A link-test launch says whether a debug gateway may run a test without authentication (a session without a
     * pairing, the echo test with one). Only at a fresh launch or in onNewIntent, never at a recreation (onCreate).
     */
    private fun applyLinkExtras(controller: LinkTestController, intent: Intent) {
        if (!intent.getBooleanExtra(EXTRA_LINK_TEST, false)) return
        controller.allowUnauthenticated = BuildConfig.DEBUG && intent.getBooleanExtra(EXTRA_LINK_UNAUTHENTICATED, false)
        controller.l2capProbe = if (BuildConfig.DEBUG) L2capBulkProbe.Plan.parse(intent.getStringExtra(EXTRA_L2CAP_PROBE)) else null
    }

    /** `--ei sc_synthetic_event N`: the controller refuses it in a release build and without an authenticated session. */
    private fun applySyntheticEvents(controller: LinkTestController, intent: Intent) {
        if (!intent.hasExtra(EXTRA_SYNTHETIC_EVENT)) return
        controller.sendSyntheticEvents(intent.getIntExtra(EXTRA_SYNTHETIC_EVENT, 0))
        intent.removeExtra(EXTRA_SYNTHETIC_EVENT) // not again on a configuration change
    }

    private fun applyPairingExtras(controller: LinkTestController, intent: Intent) {
        if (!BuildConfig.DEBUG) return
        if (intent.hasExtra(EXTRA_PAIRING_ALLOW_SCREENSHOT)) secureQr = !intent.getBooleanExtra(EXTRA_PAIRING_ALLOW_SCREENSHOT, false)
        if (intent.getBooleanExtra(EXTRA_PAIRING_CANCEL, false)) controller.pairing?.cancel()
        if (intent.getBooleanExtra(EXTRA_PAIRING_UNPAIR, false)) controller.pairing?.unpair()
        if (intent.getBooleanExtra(EXTRA_PAIRING_OPEN, false)) beginPairing(controller)
    }

    override fun onResume() {
        super.onResume()
        permissionsGranted = linkTest?.hasPermissions() == true
    }

    /** B02 spike debug fixture: Noise keys, or a PB1 pairing window, from launch extras (NoiseFixture), development builds only. */
    private fun applyNoiseFixture(controller: LinkTestController, intent: Intent) {
        when (val f = NoiseFixture.read(intent) { controller.note("LK1 pairing window $it") }) {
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
