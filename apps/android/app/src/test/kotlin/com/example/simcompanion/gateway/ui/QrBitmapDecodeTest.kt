package com.example.simcompanion.gateway.ui

import androidx.compose.ui.graphics.asAndroidBitmap
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.RGBLuminanceSource
import com.google.zxing.Result
import com.google.zxing.ResultMetadataType
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/**
 * The gateway's pairing QR as `PairingCard.qrBitmap` draws it (D17 step U1; docs/product/DEV-UI-CONTRACT.md section 7):
 * the scripts read it from a screenshot with Vision (`scripts/mac/qr-decode.swift`) and accept only a 124-character
 * text that starts with `SCPB:`, and the D17 shell's own QR card will draw the same bitmap. This test reads the pixels
 * back (Robolectric, LEGACY graphics) and decodes them with zxing's reader: the same text, error correction M, a quiet
 * zone of at least 4 modules on every side, and nothing but pure black and pure white. PairingCard.kt is not changed.
 *
 * The fixtures are the synthetic PB1 texts of packages/test-vectors/pairing/pairing-v1.json ("typical": sequential
 * bytes in every field; "all-ff": every byte 0xff). They hold no real key.
 */
@RunWith(RobolectricTestRunner::class)
class QrBitmapDecodeTest {
    private val typical =
        "SCPB:AEAACAQDAQCQMBYIEAQSEIZEEUTCOKBJFIVSYLJOF4YDCMRTGQ2TMNZYHE5DWPB5HY7UAQKCINCEKRSHJBEUUS2MJVHE6UCRKJJVIVKWK5MFSWS3LROV4XY"
    private val allFf =
        "SCPB:AEAP777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777Y"

    private class Pixels(val width: Int, val height: Int, val argb: IntArray) {
        fun black(x: Int, y: Int): Boolean = argb[y * width + x] == BLACK
    }

    private fun draw(text: String): Pixels {
        val bitmap = qrBitmap(text).asAndroidBitmap()
        val px = IntArray(bitmap.width * bitmap.height)
        bitmap.getPixels(px, 0, bitmap.width, 0, 0, bitmap.width, bitmap.height)
        return Pixels(bitmap.width, bitmap.height, px)
    }

    /** Nearest-neighbour scaling, as the 280 dp image with FilterQuality.None shows the bitmap on the screen. */
    private fun scaled(p: Pixels, factor: Int): Pixels {
        val w = p.width * factor
        val h = p.height * factor
        return Pixels(w, h, IntArray(w * h) { i -> p.argb[(i / w / factor) * p.width + (i % w) / factor] })
    }

    private fun decode(p: Pixels): Result {
        val source = RGBLuminanceSource(p.width, p.height, p.argb)
        // No PURE_BARCODE hint: the reader has to find the symbol and its finder patterns, as on a screenshot.
        return QRCodeReader().decode(BinaryBitmap(HybridBinarizer(source)), mapOf(DecodeHintType.TRY_HARDER to true))
    }

    /** The module size in pixels, read from the top edge of the top-left finder pattern (7 modules of black). */
    private fun moduleSize(p: Pixels): Int {
        val top = (0 until p.height).first { y -> (0 until p.width).any { x -> p.black(x, y) } }
        val left = (0 until p.width).first { x -> p.black(x, top) }
        val run = (left until p.width).takeWhile { x -> p.black(x, top) }.count()
        assertEquals("the finder pattern's top edge is 7 modules wide", 0, run % 7)
        return run / 7
    }

    @Test
    fun theFixturesHaveTheShapeTheScriptsAccept() {
        for (text in listOf(typical, allFf)) {
            assertEquals(124, text.length)
            assertTrue(text.startsWith("SCPB:"))
        }
    }

    @Test
    fun theBitmapHasPixels() {
        // A LEGACY graphics shadow that kept no pixels would make every other test here meaningless.
        val p = draw(typical)
        assertTrue("width ${p.width}", p.width >= 21 + 8)
        assertEquals(p.width, p.height)
        assertTrue("no black module drawn", p.argb.any { it == BLACK })
        assertTrue("no white module drawn", p.argb.any { it == WHITE })
    }

    @Test
    fun decodesBackToTheSameText() {
        // One pixel per module is too small for the reader's finder-pattern search; the screen shows it scaled up
        // (280 dp, nearest neighbour), so the reader gets it scaled by whole factors.
        for (text in listOf(typical, allFf)) {
            for (factor in listOf(3, 4, 6)) assertEquals("×$factor", text, decode(scaled(draw(text), factor)).text)
        }
    }

    @Test
    fun errorCorrectionIsM() {
        for (text in listOf(typical, allFf)) {
            val r = decode(scaled(draw(text), 4))
            assertEquals("M", r.resultMetadata[ResultMetadataType.ERROR_CORRECTION_LEVEL])
        }
    }

    @Test
    fun theQuietZoneIsAtLeastFourModulesOnEverySide() {
        val p = draw(typical)
        val module = moduleSize(p)
        assertTrue(module >= 1)
        val rows = (0 until p.height).filter { y -> (0 until p.width).any { x -> p.black(x, y) } }
        val cols = (0 until p.width).filter { x -> (0 until p.height).any { y -> p.black(x, y) } }
        val top = rows.first()
        val bottom = p.height - 1 - rows.last()
        val left = cols.first()
        val right = p.width - 1 - cols.last()
        for ((side, px) in listOf("top" to top, "bottom" to bottom, "left" to left, "right" to right)) {
            assertTrue("$side quiet zone is ${px.toDouble() / module} modules", px >= 4 * module)
        }
        // The symbol itself is 17 + 4 × version modules wide (version 1–40).
        val symbol = (cols.last() - cols.first() + 1) / module
        assertTrue("symbol width $symbol modules", symbol in 21..177 && (symbol - 17) % 4 == 0)
    }

    @Test
    fun onlyPureBlackAndPureWhite() {
        for (text in listOf(typical, allFf)) {
            val other = draw(text).argb.filter { it != BLACK && it != WHITE }
            assertTrue("pixels that are neither black nor white: ${other.distinct().take(4)}", other.isEmpty())
        }
    }

    private companion object {
        const val BLACK = 0xFF000000.toInt()
        const val WHITE = 0xFFFFFFFF.toInt()
    }
}
