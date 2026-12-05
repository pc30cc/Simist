package com.example.simcompanion.gateway.ui

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.graphics.Bitmap
import android.graphics.Color
import android.os.SystemClock
import android.view.WindowManager
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.pairing.GatewayPairing
import com.example.simcompanion.protocol.PairingState
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.qrcode.QRCodeWriter
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel
import kotlinx.coroutines.delay

/**
 * The gateway's pairing (ADR-0007 rev 2, development UI): start a pairing, show the QR while the window is open, show
 * that the check is running once an iPhone used it, unpair (only after the person confirms it, [UnpairConfirmation]).
 * No code to compare: the pairing is stored when the secure session finished key confirmation. States are text, never
 * colour only. The QR's accessibility label never contains its text (bootstrap material). While the QR is shown the
 * window is FLAG_SECURE (no screenshot, screen recording or non-secure display shows it: it holds the pairing PSK)
 * unless [secureQr] is false, which only a debug build's QA intent extra sets
 * (MainActivity.EXTRA_PAIRING_ALLOW_SCREENSHOT).
 */
@Composable
fun PairingCard(
    ui: GatewayPairing.Ui?,
    enabled: Boolean,
    onPair: () -> Unit,
    onCancel: () -> Unit,
    onUnpair: () -> Unit,
    secureQr: Boolean = true,
) {
    Card(modifier = Modifier.fillMaxWidth()) {
        Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(stringResource(R.string.pairing_title), style = MaterialTheme.typography.titleMedium, modifier = Modifier.semantics { heading() })
            val state = ui?.state ?: PairingState.UNPAIRED
            Text(stringResource(R.string.pairing_state, stringResource(stateLabel(state))))
            ui?.keyStorage?.let { Text(stringResource(R.string.pairing_key_storage, it), style = MaterialTheme.typography.bodySmall) }
            when (state) {
                PairingState.PENDING_LOCAL_CONSENT -> {
                    KeepScreenOn()
                    if (ui?.verifying == true) {
                        Text(stringResource(R.string.pairing_verifying_hint))
                    } else {
                        if (secureQr) SecureWindow()
                        ui?.qrText?.let { QrImage(it) }
                        Text(stringResource(R.string.pairing_scan_hint))
                        Remaining(ui?.deadline)
                    }
                    OutlinedButton(onClick = onCancel) { Text(stringResource(R.string.pairing_cancel)) }
                }
                PairingState.PAIRED -> UnpairButton(onUnpair)
                else -> Button(onClick = onPair, enabled = enabled) { Text(stringResource(R.string.pairing_start)) }
            }
        }
    }
}

/**
 * The unpair confirmation's state. Unpair forgets the iPhone at once (the iPhone stays PAIRED and refuses a new QR, so
 * to pair again it must be unpaired too, which clears this phone's data held on it, and then scan a new QR) and its
 * button sits right below the Start/Stop buttons that test runs ask the owner to tap, so a tap on it only asks:
 * [request] opens the dialog, [dismiss] closes it and nothing happens, [confirm] closes it and runs the unpair once
 * (a second tap on the confirm button before the dialog has gone does nothing). The debug extra `sc_pairing_unpair`
 * (MainActivity) does not come through here.
 */
internal class UnpairConfirmation {
    var showing by mutableStateOf(false)
        private set

    fun request() {
        showing = true
    }

    fun dismiss() {
        showing = false
    }

    fun confirm(unpair: () -> Unit) {
        if (!showing) return
        showing = false
        unpair()
    }
}

/**
 * The PAIRED state's Unpair button and its confirmation dialog. The state is remembered inside the PAIRED branch, so
 * when the pairing leaves PAIRED some other way (the debug extra, an unreadable record) the dialog goes with it.
 */
@Composable
private fun UnpairButton(onUnpair: () -> Unit) {
    val confirmation = remember { UnpairConfirmation() }
    OutlinedButton(onClick = confirmation::request) { Text(stringResource(R.string.pairing_unpair)) }
    if (confirmation.showing) {
        AlertDialog(
            onDismissRequest = confirmation::dismiss,
            title = { Text(stringResource(R.string.pairing_unpair_dialog_title)) },
            text = { Text(stringResource(R.string.pairing_unpair_dialog_text)) },
            confirmButton = {
                TextButton(
                    onClick = { confirmation.confirm(onUnpair) },
                    colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error),
                ) { Text(stringResource(R.string.pairing_unpair_dialog_confirm)) }
            },
            dismissButton = {
                TextButton(onClick = confirmation::dismiss) {
                    Text(stringResource(R.string.pairing_unpair_dialog_keep))
                }
            },
        )
    }
}

private fun stateLabel(s: PairingState) = when (s) {
    PairingState.UNPAIRED -> R.string.pairing_state_unpaired
    PairingState.PENDING_LOCAL_CONSENT -> R.string.pairing_state_pending
    PairingState.PAIRED -> R.string.pairing_state_paired
    PairingState.EXPIRED_PAIRING_ATTEMPT -> R.string.pairing_state_expired
    PairingState.REPAIR_REQUIRED -> R.string.pairing_state_repair
    PairingState.REVOKED -> R.string.pairing_state_revoked
}

/** While the QR is shown, the screen stays on (it does not otherwise wake or unlock the phone). */
@Composable
private fun KeepScreenOn() {
    val view = LocalView.current
    DisposableEffect(view) {
        view.keepScreenOn = true
        onDispose { view.keepScreenOn = false }
    }
}

/** FLAG_SECURE on the activity's window while this is composed (the QR is on screen). */
@Composable
private fun SecureWindow() {
    val view = LocalView.current
    DisposableEffect(view) {
        val window = view.context.findActivity()?.window
        window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        onDispose { window?.clearFlags(WindowManager.LayoutParams.FLAG_SECURE) }
    }
}

private tailrec fun Context.findActivity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.findActivity()
    else -> null
}

@Composable
private fun Remaining(deadline: Long?) {
    if (deadline == null) return
    var now by remember { mutableLongStateOf(SystemClock.elapsedRealtime()) }
    LaunchedEffect(deadline) {
        while (true) {
            now = SystemClock.elapsedRealtime()
            delay(1_000)
        }
    }
    Text(stringResource(R.string.pairing_seconds_left, ((deadline - now).coerceAtLeast(0) / 1000).toInt()))
}

@Composable
private fun QrImage(text: String) {
    val bitmap = remember(text) { qrBitmap(text) }
    Image(
        bitmap = bitmap,
        contentDescription = stringResource(R.string.pairing_qr_description),
        filterQuality = FilterQuality.None,
        modifier = Modifier.size(280.dp),
    )
}

/** One pixel per module, with the standard 4-module quiet zone; error correction M (PAIRING.md section 1). */
internal fun qrBitmap(text: String): ImageBitmap {
    val hints = mapOf(EncodeHintType.ERROR_CORRECTION to ErrorCorrectionLevel.M, EncodeHintType.MARGIN to 4)
    val m = QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, 0, 0, hints)
    val px = IntArray(m.width * m.height) { i -> if (m.get(i % m.width, i / m.width)) Color.BLACK else Color.WHITE }
    return Bitmap.createBitmap(px, m.width, m.height, Bitmap.Config.ARGB_8888).asImageBitmap()
}
