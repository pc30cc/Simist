package com.example.simcompanion.gateway.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.example.simcompanion.core.capability.AndroidPlatformFacts
import com.example.simcompanion.core.capability.CapabilityAssessment
import com.example.simcompanion.core.capability.CapabilityState
import com.example.simcompanion.gateway.R

/**
 * Diagnostics-only home (spec §14 "Gateway UI minimum", partial). States are shown as text,
 * never only as colour. Findings are stable diagnostic keys, deliberately untranslated so
 * they match support documentation; they contain no personal data.
 */
@Composable
fun DiagnosticsScreen(
    loadFacts: () -> AndroidPlatformFacts,
    evaluate: (AndroidPlatformFacts) -> List<CapabilityAssessment>,
    plannedPermissions: List<String>,
    buildLabel: String,
) {
    var facts by remember { mutableStateOf(loadFacts()) }
    val assessments = remember(facts) { evaluate(facts) }
    MaterialTheme(colorScheme = if (isSystemInDarkTheme()) darkColorScheme() else lightColorScheme()) {
        Scaffold { padding ->
            LazyColumn(
                modifier = Modifier.fillMaxSize(),
                contentPadding = PaddingValues(
                    start = 16.dp, end = 16.dp,
                    top = padding.calculateTopPadding() + 16.dp,
                    bottom = padding.calculateBottomPadding() + 16.dp,
                ),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                item {
                    Text(
                        stringResource(R.string.diagnostics_title),
                        style = MaterialTheme.typography.headlineSmall,
                        modifier = Modifier.semantics { heading() },
                    )
                    Text(stringResource(R.string.build_label, buildLabel), style = MaterialTheme.typography.bodySmall)
                }
                item {
                    Card(colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.secondaryContainer)) {
                        Text(stringResource(R.string.diagnostics_only_notice), modifier = Modifier.padding(12.dp))
                    }
                }
                item {
                    OutlinedButton(onClick = { facts = loadFacts() }) { Text(stringResource(R.string.refresh)) }
                }
                item { SectionHeader(stringResource(R.string.section_capabilities)) }
                items(assessments, key = { it.id.name }) { CapabilityRow(it) }
                item { SectionHeader(stringResource(R.string.section_platform)) }
                item { FactsBlock(facts, plannedPermissions) }
            }
        }
    }
}

@Composable
private fun SectionHeader(text: String) {
    Text(text, style = MaterialTheme.typography.titleMedium, modifier = Modifier.semantics { heading() })
}

@Composable
private fun CapabilityRow(a: CapabilityAssessment) {
    Card(modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(12.dp)) {
            Row(horizontalArrangement = Arrangement.SpaceBetween, modifier = Modifier.fillMaxWidth()) {
                Text(a.id.name.lowercase(), style = MaterialTheme.typography.bodyLarge)
                Text(stateLabel(a.state), style = MaterialTheme.typography.labelLarge)
            }
            if (a.findings.isNotEmpty()) {
                Text(a.findings.joinToString("\n"), style = MaterialTheme.typography.bodySmall)
            }
            if (a.sourceIds.isNotEmpty()) {
                Text(stringResource(R.string.sources_label, a.sourceIds.joinToString(", ")), style = MaterialTheme.typography.bodySmall)
            }
        }
    }
}

@Composable
private fun stateLabel(s: CapabilityState): String = stringResource(
    when (s) {
        CapabilityState.UNAVAILABLE -> R.string.state_unavailable
        CapabilityState.NOT_IMPLEMENTED -> R.string.state_not_implemented
        CapabilityState.NEEDS_USER_ACTION -> R.string.state_needs_user_action
        CapabilityState.NEEDS_ROLE -> R.string.state_needs_role
        CapabilityState.NEEDS_PERMISSION -> R.string.state_needs_permission
        CapabilityState.PREREQUISITES_PRESENT -> R.string.state_prerequisites_present
        CapabilityState.NOT_APPLICABLE_ON_THIS_DEVICE -> R.string.state_not_applicable
        CapabilityState.UNKNOWN -> R.string.state_unknown
    },
)

@Composable
private fun FactsBlock(f: AndroidPlatformFacts, planned: List<String>) {
    fun b(v: Boolean?) = when (v) { true -> "yes"; false -> "no"; null -> "unknown" }
    val lines = listOf(
        "sdk_int" to f.sdkInt.toString(),
        "feature.bluetooth_le" to b(f.hasBluetoothLe),
        "bluetooth.adapter_present" to b(f.bluetoothAdapterPresent),
        "bluetooth.enabled" to b(f.bluetoothEnabled),
        "bluetooth.multiple_advertisement" to b(f.bleMultipleAdvertisementSupported),
        "feature.telephony_calling" to b(f.hasTelephonyCalling),
        "feature.telephony_messaging" to b(f.hasTelephonyMessaging),
        "feature.telephony_subscription" to b(f.hasTelephonySubscription),
        "feature.wifi" to b(f.hasWifi),
        "feature.wifi_aware" to b(f.hasWifiAware),
        "role.dialer available/held" to "${b(f.dialerRoleAvailable)}/${b(f.dialerRoleHeld)}",
        "role.sms available/held" to "${b(f.smsRoleAvailable)}/${b(f.smsRoleHeld)}",
        "permission.CAPTURE_AUDIO_OUTPUT" to b(f.captureAudioOutputGranted),
    ) + planned.map { "permission.${it.substringAfterLast('.')}" to b(it in f.grantedPermissions) }
    Card(modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(12.dp)) {
            lines.forEach { (k, v) -> Text("$k: $v", style = MaterialTheme.typography.bodySmall) }
        }
    }
}
