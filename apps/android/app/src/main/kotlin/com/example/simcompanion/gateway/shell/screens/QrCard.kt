package com.example.simcompanion.gateway.shell.screens

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.view.WindowManager
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.SemanticsPropertyKey
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.LayoutDirection
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.ui.qrBitmap
import com.example.simcompanion.gateway.ui.theme.ShellColors
import com.example.simcompanion.gateway.ui.theme.ShellSpace

/**
 * The gateway shell's pairing code (QrCard; D17-UI-PLAN.md sections 5 and 9). It draws the development screen's own
 * bitmap ([qrBitmap] in PairingCard.kt: zxing, error correction M, a 4-module quiet zone, one pixel per module, pure
 * black on white), unchanged, on a pure white plate with 16 dp of padding and radius 20, at least 280 dp, scaled with
 * FilterQuality.None. The plate is laid out left to right in every language, so the code is never mirrored, and its
 * accessibility label never contains the payload (bootstrap material for the pairing). The plate is white in the dark
 * theme too (D37): the page around it follows the phone's colours, the code itself is always dark on light, as the
 * iPhone camera reads it.
 *
 * While it is composed the window is FLAG_SECURE (no screenshot, screen recording or non-secure display shows it),
 * always: the shell has no screenshot opt-in, and scripts keep reading the QR from MainActivity only
 * (DEV-UI-CONTRACT.md). It also keeps the screen on, as the development card does. Both flags are cleared when the
 * code leaves the screen (window expired, cancelled, the iPhone read it, paired). PairingCard.kt is not changed.
 */
@Composable
fun QrCard(text: String, modifier: Modifier = Modifier) {
    val window = LocalView.current.context.findActivity()?.window
    DisposableEffect(window) {
        window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        window?.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        onDispose {
            window?.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
            window?.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
    }
    val bitmap = remember(text) { qrCardBitmap(text) }
    val description = stringResource(R.string.shell_pair_qr_description)
    val plate = ShellColors.QrPlate
    CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
        val direction = LocalLayoutDirection.current
        Box(modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
            Box(
                Modifier
                    .clip(RoundedCornerShape(ShellSpace.qrPlateRadius))
                    .background(plate)
                    .padding(ShellSpace.qrPlatePadding),
            ) {
                Image(
                    bitmap = bitmap,
                    contentDescription = description,
                    filterQuality = FilterQuality.None,
                    modifier = Modifier.size(ShellSpace.qrMin).semantics {
                        this[QrLayoutDirection] = direction
                        this[QrPlateColor] = plate
                    },
                )
            }
        }
    }
}

/** The bitmap QrCard draws: the development screen's [qrBitmap], not a copy of its encoder settings. */
internal fun qrCardBitmap(text: String): ImageBitmap = qrBitmap(text)

/**
 * The layout direction the code is drawn in, on the image's semantics node (not mapped to any accessibility service):
 * ShellQrCardTest reads it under Arabic, Persian and Urdu to check the code is never mirrored.
 */
internal val QrLayoutDirection = SemanticsPropertyKey<LayoutDirection>("ShellQrLayoutDirection")

/**
 * The colour of the plate the code is drawn on, on the same node (test only, like [QrLayoutDirection]): ShellQrCardTest
 * reads it in the dark theme to check the plate stays white there, whatever the phone's colours are.
 */
internal val QrPlateColor = SemanticsPropertyKey<Color>("ShellQrPlateColor")

private tailrec fun Context.findActivity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.findActivity()
    else -> null
}
