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
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import com.example.simcompanion.core.capability.AndroidCapabilityEvaluator
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.gateway.link.LinkTestService
import com.example.simcompanion.gateway.link.NoiseFixture
import com.example.simcompanion.gateway.ui.DiagnosticsScreen
import com.example.simcompanion.gateway.ui.LinkTestScreen

class MainActivity : ComponentActivity() {
    companion object {
        /** `adb shell am start … --ez sc_link_test true` opens the link test and starts it (development builds). */
        const val EXTRA_LINK_TEST = "sc_link_test"

        /** With EXTRA_LINK_TEST: `--es sc_link_mode session` starts an LK1 session instead of the LT1 echo test. */
        const val EXTRA_LINK_MODE = "sc_link_mode"

        fun modeOf(intent: Intent): LinkTestController.Mode =
            if (intent.getStringExtra(EXTRA_LINK_MODE) == "session") LinkTestController.Mode.SESSION else LinkTestController.Mode.ECHO
    }

    private var linkTest: LinkTestController? = null
    private var permissionsGranted by mutableStateOf(false)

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
        val autoStart = controller != null && intent.getBooleanExtra(EXTRA_LINK_TEST, false)
        if (controller != null) applyNoiseFixture(controller, intent)
        if (autoStart && permissionsGranted) LinkTestService.start(this, modeOf(intent))

        setContent {
            var tab by rememberSaveable { mutableIntStateOf(if (autoStart) 1 else 0) }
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
                                    hasPermissions = permissionsGranted,
                                    onRequestPermissions = {
                                        requestPermissions.launch(LinkTestController.REQUIRED_PERMISSIONS + LinkTestController.NOTIFICATION_PERMISSION)
                                    },
                                    onStart = { LinkTestService.start(this@MainActivity) },
                                    onStartSession = { LinkTestService.start(this@MainActivity, LinkTestController.Mode.SESSION) },
                                    onStop = { LinkTestService.stop(this@MainActivity) },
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
        if (intent.getBooleanExtra(EXTRA_LINK_TEST, false) && linkTest?.hasPermissions() == true) {
            LinkTestService.start(this, modeOf(intent))
        }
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
