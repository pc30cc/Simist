package com.example.simcompanion.gateway

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import com.example.simcompanion.core.capability.AndroidCapabilityEvaluator
import com.example.simcompanion.gateway.ui.DiagnosticsScreen

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val collector = PlatformFactsCollector(this)
        setContent {
            DiagnosticsScreen(
                loadFacts = { collector.collect() },
                evaluate = { AndroidCapabilityEvaluator.evaluate(it) },
                plannedPermissions = collector.plannedPermissions,
                buildLabel = "${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})",
            )
        }
    }
}
