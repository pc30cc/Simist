package com.example.simcompanion.gateway.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.link.LinkTestController
import kotlinx.coroutines.flow.StateFlow

/**
 * Development-only BLE link test (gateway side). States are text, never colour-only. The notice
 * says plainly that this link is unauthenticated and carries only synthetic test bytes.
 */
@Composable
fun LinkTestScreen(
    state: StateFlow<LinkTestController.State>,
    hasPermissions: Boolean,
    onRequestPermissions: () -> Unit,
    onStart: () -> Unit,
    onStartSession: () -> Unit,
    onStop: () -> Unit,
) {
    val s by state.collectAsState()
    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        item {
            Text(
                stringResource(R.string.link_test_title),
                style = MaterialTheme.typography.headlineSmall,
                modifier = Modifier.semantics { heading() },
            )
        }
        item {
            Card(colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.errorContainer)) {
                Text(stringResource(R.string.link_test_notice), modifier = Modifier.padding(12.dp))
            }
        }
        item {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (!hasPermissions) {
                    Button(onClick = onRequestPermissions) { Text(stringResource(R.string.link_test_grant)) }
                }
                Button(onClick = onStart, enabled = hasPermissions) { Text(stringResource(R.string.link_test_start)) }
                Button(onClick = onStartSession, enabled = hasPermissions) { Text(stringResource(R.string.link_session_start)) }
                OutlinedButton(onClick = onStop) { Text(stringResource(R.string.link_test_stop)) }
            }
        }
        item {
            Card(modifier = Modifier.fillMaxWidth()) {
                Text(
                    stringResource(
                        R.string.link_test_status,
                        s.phase.name, s.mtu, s.maxUnitBytes, s.connections, s.recordsEchoed, s.bytesEchoed,
                    ),
                    modifier = Modifier.padding(12.dp),
                )
            }
        }
        if (s.mode == LinkTestController.Mode.SESSION) {
            item {
                Card(modifier = Modifier.fillMaxWidth()) {
                    Text(
                        stringResource(R.string.link_session_status, s.linkState ?: "–", s.readySessions, s.agreed ?: "–"),
                        modifier = Modifier.padding(12.dp),
                    )
                }
            }
        }
        s.lastError?.let { err ->
            item { Text(stringResource(R.string.link_test_last_error, err), color = MaterialTheme.colorScheme.error) }
        }
        item { Text(stringResource(R.string.link_test_log), style = MaterialTheme.typography.titleSmall) }
        items(s.log.asReversed()) { line ->
            Text(line, fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodySmall)
        }
    }
}
