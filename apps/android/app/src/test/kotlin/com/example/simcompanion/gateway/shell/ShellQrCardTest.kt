package com.example.simcompanion.gateway.shell

import android.os.SystemClock
import android.view.View
import android.view.WindowManager
import androidx.compose.material3.MaterialTheme
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.unit.LayoutDirection
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.pairing.GatewayPairing
import com.example.simcompanion.gateway.shell.model.PermissionChecklist
import com.example.simcompanion.gateway.shell.screens.PairStep
import com.example.simcompanion.gateway.shell.screens.QrLayoutDirection
import com.example.simcompanion.gateway.shell.screens.QrPlateColor
import com.example.simcompanion.gateway.shell.screens.qrCardBitmap
import com.example.simcompanion.gateway.ui.theme.ShellColors
import com.example.simcompanion.gateway.ui.theme.ShellSurfaces
import com.example.simcompanion.protocol.PairingState
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.RGBLuminanceSource
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * The shell's pairing code (QrCard, D17 step U6): while a code is on screen in PENDING_LOCAL_CONSENT the window is
 * FLAG_SECURE and keeps the screen on, and both flags go when the code goes (the iPhone read it, the window expired,
 * the pairing is stored); no accessibility text holds the payload; the code is laid out left to right under Arabic,
 * Persian and Urdu; it is at least 280 dp on a 360 dp phone; zxing reads back the bitmap it draws; and in the dark
 * theme it stays black on a white plate. Rendered with
 * PairStep under Robolectric (ShellRender). The fixture is the synthetic "typical" PB1 text of
 * packages/test-vectors/pairing/pairing-v1.json (QrBitmapDecodeTest); it holds no real key.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h1600dp")
class ShellQrCardTest {
    private val typical =
        "SCPB:AEAACAQDAQCQMBYIEAQSEIZEEUTCOKBJFIVSYLJOF4YDCMRTGQ2TMNZYHE5DWPB5HY7UAQKCINCEKRSHJBEUUS2MJVHE6UCRKJJVIVKWK5MFSWS3LROV4XY"

    private fun code() = GatewayPairing.Ui(
        state = PairingState.PENDING_LOCAL_CONSENT,
        qrText = typical,
        deadline = SystemClock.elapsedRealtime() + 120_000,
    )

    private fun facts(ui: GatewayPairing.Ui?) = ShellFacts(pairing = ui, permissions = granted)

    private fun render(ui: GatewayPairing.Ui?): ShellRender = ShellRender { PairStep(facts(ui), ShellActions(), onBack = {}) }

    private fun ShellRender.flags() = activity.window.attributes.flags

    private fun ShellRender.secure() = flags() and WindowManager.LayoutParams.FLAG_SECURE != 0

    private fun ShellRender.keepOn() = flags() and WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0

    private fun ShellRender.qrNodes() = nodes(merged = false).filter { it.config.getOrNull(QrLayoutDirection) != null }

    /**
     * Each pairing state rendered on its own: the flags are set exactly when a code is on screen. Then the code leaves
     * the screen (the composition is disposed with its view, as when the step moves on) and both flags are cleared.
     * Each state gets a fresh window: under Robolectric a recomposition after a state change did not always run once
     * other tests had run in the same sandbox, so the test does not depend on one.
     */
    @Test
    fun theWindowIsSecureAndKeptOnOnlyWhileTheCodeIsShown() {
        val states = listOf(
            "no pairing yet" to null,
            "not paired" to GatewayPairing.Ui(state = PairingState.UNPAIRED),
            "code" to code(),
            "the iPhone read it" to code().copy(qrText = null, verifying = true),
            "expired" to GatewayPairing.Ui(state = PairingState.EXPIRED_PAIRING_ATTEMPT),
            "pair again" to GatewayPairing.Ui(state = PairingState.REPAIR_REQUIRED),
            "paired" to GatewayPairing.Ui(state = PairingState.PAIRED),
        )
        for ((what, ui) in states) {
            val r = render(ui)
            val shown = ui?.qrText != null
            assertEquals("$what: codes on screen", if (shown) 1 else 0, r.qrNodes().size)
            assertEquals("$what: FLAG_SECURE", shown, r.secure())
            assertEquals("$what: FLAG_KEEP_SCREEN_ON", shown, r.keepOn())
            r.activity.setContentView(View(r.activity)) // the code leaves the screen
            r.idle()
            assertFalse("$what, then gone: FLAG_SECURE", r.secure())
            assertFalse("$what, then gone: FLAG_KEEP_SCREEN_ON", r.keepOn())
        }
    }

    @Test
    fun noAccessibilityTextHoldsThePayload() {
        val r = render(code())
        assertEquals(1, r.qrNodes().size)
        val description = RuntimeEnvironment.getApplication().getString(R.string.shell_pair_qr_description)
        assertEquals(listOf(description), r.qrNodes().single().descriptions())
        val body = typical.removePrefix("SCPB:")
        val pieces = listOf(typical, body) + body.chunked(12)
        for (merged in listOf(true, false)) for (node in r.nodes(merged)) for ((key, value) in node.config) {
            val text = value.toString()
            for (p in pieces) assertFalse("${key.name} of node ${node.id} holds the payload", p in text)
        }
    }

    @Test
    fun theCodeKeepsItsSizeOnA360DpPhone() {
        val r = render(code())
        val (w, h) = r.qrNodes().single().sizeDp(r.density)
        assertTrue("QR $w x $h dp", w >= 280f && h >= 280f)
        assertTrue("square", w == h)
    }

    @Test
    fun zxingReadsTheBitmapTheCardDraws() {
        val bitmap = qrCardBitmap(typical).asAndroidBitmap()
        val w = bitmap.width
        val px = IntArray(w * bitmap.height).also { bitmap.getPixels(it, 0, w, 0, 0, w, bitmap.height) }
        // Scaled up by nearest neighbour, as the 280 dp image with FilterQuality.None shows it.
        val f = 6
        val scaled = IntArray(w * f * bitmap.height * f) { i -> px[(i / (w * f) / f) * w + (i % (w * f)) / f] }
        val source = RGBLuminanceSource(w * f, bitmap.height * f, scaled)
        val result = QRCodeReader().decode(BinaryBitmap(HybridBinarizer(source)), mapOf(DecodeHintType.TRY_HARDER to true))
        assertEquals(typical, result.text)
    }

    /**
     * In the dark theme (D37: the shell follows the phone's light or dark setting) the page around the code is dark, but
     * the code stays dark on light: the plate under it is still pure white and the bitmap only pure black and white, as
     * the iPhone camera reads it.
     */
    @Test
    @Config(qualifiers = "w360dp-h1600dp-night")
    fun theCodeStaysDarkOnAWhitePlateInTheDarkTheme() {
        var page: Color? = null
        val r = ShellRender {
            page = ShellSurfaces.page(MaterialTheme.colorScheme)
            PairStep(facts(code()), ShellActions(), onBack = {})
        }
        assertTrue("the page is dark: $page", page!!.luminance() < 0.2f)
        assertEquals("the plate", Color.White, r.qrNodes().single().config[QrPlateColor])
        assertEquals(Color.White, ShellColors.QrPlate)
        val bitmap = qrCardBitmap(typical).asAndroidBitmap()
        val px = IntArray(bitmap.width * bitmap.height).also { bitmap.getPixels(it, 0, bitmap.width, 0, 0, bitmap.width, bitmap.height) }
        assertEquals(setOf(android.graphics.Color.BLACK, android.graphics.Color.WHITE), px.toSet())
    }

    @Test
    @Config(qualifiers = "ar-w360dp-h1600dp")
    fun theCodeIsNotMirroredInArabic() = assertLeftToRight()

    @Test
    @Config(qualifiers = "fa-w360dp-h1600dp")
    fun theCodeIsNotMirroredInPersian() = assertLeftToRight()

    @Test
    @Config(qualifiers = "ur-w360dp-h1600dp")
    fun theCodeIsNotMirroredInUrdu() = assertLeftToRight()

    @Test
    fun theCodeIsLeftToRightInEnglishToo() = assertLeftToRight(rtl = false)

    private fun assertLeftToRight(rtl: Boolean = true) {
        val r = render(code())
        assertEquals("the page's direction", if (rtl) View.LAYOUT_DIRECTION_RTL else View.LAYOUT_DIRECTION_LTR,
            r.activity.resources.configuration.layoutDirection)
        assertEquals(LayoutDirection.Ltr, r.qrNodes().single().config[QrLayoutDirection])
    }

    private companion object {
        val granted = PermissionChecklist.Facts({ true }, { false }, { false })
    }
}
