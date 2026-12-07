package com.example.simcompanion.gateway.shell.screens

import android.os.SystemClock
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.shell.ShellActions
import com.example.simcompanion.gateway.shell.ShellFacts
import com.example.simcompanion.gateway.shell.model.GatewaySetupFlow
import com.example.simcompanion.gateway.ui.components.IconTile
import com.example.simcompanion.gateway.ui.components.PrimaryGradientButton
import com.example.simcompanion.gateway.ui.components.SecondaryButton
import com.example.simcompanion.gateway.ui.components.ShellCard
import com.example.simcompanion.gateway.ui.theme.ShellColors
import com.example.simcompanion.gateway.ui.theme.ShellSpace
import kotlinx.coroutines.delay

/**
 * Setup 3: Pair an iPhone. "Pair an iPhone" runs PairingLauncher (the development Pair button's sequence: the LK1
 * session on the stored key, then a pairing window). While the window is open the code is shown ([QrCard]: FLAG_SECURE
 * and keep-screen-on only while it is on screen) with the seconds left and Cancel; once the iPhone read it the code
 * goes and a line says the pairing is finishing. An expired code offers a new one; a pairing that could not be read
 * asks to pair again. When the pairing is stored the flow moves on to [PairedStep] (GatewaySetupFlow.settle).
 */
@Composable
fun PairStep(facts: ShellFacts, actions: ShellActions, onBack: (() -> Unit)?) {
    val step = GatewaySetupFlow.Step.PAIR
    val ui = facts.pairing
    val view = GatewaySetupFlow.pairView(ui?.state, ui?.verifying == true, hasCode = ui?.qrText != null)
    ShellPage(title = stringResource(step.title), onBack = onBack, step = step.number) {
        BodyText(stringResource(R.string.shell_pair_body))
        // The code sits outside the card, on the page's margins only, so that it keeps its 280 dp on a 360 dp phone.
        if (view == GatewaySetupFlow.PairView.CODE) ui?.qrText?.let { QrCard(it) }
        ShellCard {
            when (view) {
                GatewaySetupFlow.PairView.START, GatewaySetupFlow.PairView.PAIR_AGAIN -> {
                    if (view == GatewaySetupFlow.PairView.PAIR_AGAIN) BodyText(stringResource(R.string.shell_pair_again_body))
                    PrimaryGradientButton(stringResource(R.string.shell_pair_button), actions.pair, enabled = facts.nearbyGranted)
                    if (!facts.nearbyGranted) BodyText(stringResource(R.string.shell_pair_needs_nearby))
                }
                GatewaySetupFlow.PairView.CODE -> {
                    Text(
                        stringResource(R.string.shell_pair_scan_hint),
                        style = MaterialTheme.typography.bodyLarge,
                        color = ShellColors.TextPrimary,
                    )
                    SecondsLeft(ui?.deadline)
                    SecondaryButton(stringResource(R.string.shell_cancel), actions.cancelPairing)
                }
                GatewaySetupFlow.PairView.VERIFYING -> {
                    Text(
                        stringResource(R.string.shell_pair_verifying),
                        style = MaterialTheme.typography.bodyLarge,
                        color = ShellColors.TextPrimary,
                        modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                    )
                    SecondaryButton(stringResource(R.string.shell_cancel), actions.cancelPairing)
                }
                GatewaySetupFlow.PairView.EXPIRED -> {
                    BodyText(stringResource(R.string.shell_pair_expired))
                    PrimaryGradientButton(stringResource(R.string.shell_pair_new_code), actions.pair, enabled = facts.nearbyGranted)
                }
                GatewaySetupFlow.PairView.PAIRED -> PairedLine()
            }
        }
    }
}

/**
 * Setup 3, done: "Paired with an iPhone" (no device name: the authenticated Hello carries no label yet) and the link's
 * live status, read out politely (GatewayStatus: linked to your iPhone, or waiting for it, or why not).
 */
@Composable
fun PairedStep(facts: ShellFacts, onBack: (() -> Unit)?, onNext: () -> Unit) {
    val step = GatewaySetupFlow.Step.PAIRED
    ShellPage(
        title = stringResource(step.title),
        onBack = onBack,
        step = step.number,
        bottom = { PrimaryGradientButton(stringResource(R.string.shell_next), onNext) },
    ) {
        ShellCard {
            PairedLine()
            val status = facts.status
            Text(
                stringResource(status.title),
                style = MaterialTheme.typography.titleMedium,
                color = ShellColors.TextPrimary,
                modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
            )
            BodyText(stringResource(status.detail))
        }
    }
}

@Composable
private fun PairedLine() {
    Row(horizontalArrangement = Arrangement.spacedBy(ShellSpace.cardGap), verticalAlignment = Alignment.CenterVertically) {
        IconTile(R.drawable.ic_shell_check, ShellColors.TileCalls)
        Text(
            stringResource(R.string.shell_paired_body),
            style = MaterialTheme.typography.bodyLarge,
            color = ShellColors.TextPrimary,
            modifier = Modifier.weight(1f),
        )
    }
}

/** Seconds left of the pairing window, ticking once a second while the code is shown (the locale's digits). */
@Composable
private fun SecondsLeft(deadline: Long?) {
    if (deadline == null) return
    var now by remember { mutableLongStateOf(SystemClock.elapsedRealtime()) }
    LaunchedEffect(deadline) {
        while (true) {
            now = SystemClock.elapsedRealtime()
            delay(1_000)
        }
    }
    val seconds = ((deadline - now).coerceAtLeast(0) / 1000).toInt()
    Text(
        pluralStringResource(R.plurals.shell_pair_seconds_left, seconds, seconds),
        style = MaterialTheme.typography.bodyMedium,
        color = ShellColors.TextSecondary,
    )
}
