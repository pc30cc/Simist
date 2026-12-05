package com.example.simcompanion.gateway.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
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
import com.example.simcompanion.gateway.pairing.GatewayPairing
import com.example.simcompanion.protocol.PairingState
import kotlinx.coroutines.flow.StateFlow

/** The pairing card's index in the list: title, notice, buttons (with the echo test note), pairing. */
private const val PAIRING_ITEM = 3

/** The pairing card's actions (ADR-0007). */
class PairingActions(
    val onPair: () -> Unit,
    val onCancel: () -> Unit,
    val onUnpair: () -> Unit,
)

/**
 * Development-only BLE link test and pairing (gateway side). States are text, never colour-only. The notice says
 * which tests are unauthenticated and that only synthetic test data is carried.
 */
@Composable
fun LinkTestScreen(
    state: StateFlow<LinkTestController.State>,
    pairing: StateFlow<GatewayPairing?>,
    hasPermissions: Boolean,
    onRequestPermissions: () -> Unit,
    onStart: () -> Unit,
    onStartSession: () -> Unit,
    onStop: () -> Unit,
    pairingActions: PairingActions,
    secureQr: Boolean = true,
) {
    val s by state.collectAsState()
    val p by pairing.collectAsState()
    val pairingUi = p?.ui?.collectAsState()?.value
    val list = rememberLazyListState()
    // While a QR is shown, bring the pairing card into view.
    LaunchedEffect(pairingUi?.state) {
        if (pairingUi?.state == PairingState.PENDING_LOCAL_CONSENT) {
            list.animateScrollToItem(PAIRING_ITEM)
        }
    }
    LazyColumn(
        state = list,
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
            LinkTestButtons(
                hasPermissions = hasPermissions,
                pairingState = pairingUi?.state,
                onRequestPermissions = onRequestPermissions,
                onStart = onStart,
                onStartSession = onStartSession,
                onStop = onStop,
            )
        }
        item {
            PairingCard(
                ui = pairingUi,
                enabled = hasPermissions,
                onPair = pairingActions.onPair,
                onCancel = pairingActions.onCancel,
                onUnpair = pairingActions.onUnpair,
                secureQr = secureQr,
            )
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
                        stringResource(
                            R.string.link_session_status,
                            s.linkState ?: "–", s.readySessions, s.agreed ?: "–",
                            stringResource(
                                when (s.auth) {
                                    LinkTestController.Auth.NONE -> R.string.link_auth_none
                                    LinkTestController.Auth.NOISE_FIXTURE_KEYS -> R.string.link_auth_fixture
                                    LinkTestController.Auth.NOISE_PAIRED_KEYS -> R.string.link_auth_paired
                                },
                            ),
                        ),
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

/**
 * The link test's start buttons, in [LinkTestScreen]. On a paired phone ([LinkTestController.isPaired] of
 * [pairingState]) the echo test's Start is disabled in place, with a note below the row (EV-B04-BG-2 F8: tapped by
 * mistake next to "Start LK1 session"); the controller refuses it too. Stop and "Start LK1 session" do not move.
 */
@Composable
internal fun LinkTestButtons(
    hasPermissions: Boolean,
    pairingState: PairingState?,
    onRequestPermissions: () -> Unit,
    onStart: () -> Unit,
    onStartSession: () -> Unit,
    onStop: () -> Unit,
) {
    val echoOffered = !LinkTestController.isPaired(pairingState)
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            if (!hasPermissions) {
                Button(onClick = onRequestPermissions) { Text(stringResource(R.string.link_test_grant)) }
            }
            Button(onClick = onStart, enabled = hasPermissions && echoOffered) { Text(stringResource(R.string.link_test_start)) }
            Button(onClick = onStartSession, enabled = hasPermissions) { Text(stringResource(R.string.link_session_start)) }
            OutlinedButton(onClick = onStop) { Text(stringResource(R.string.link_test_stop)) }
        }
        if (!echoOffered) {
            Text(stringResource(R.string.link_test_echo_off_paired), style = MaterialTheme.typography.bodySmall)
        }
    }
}
