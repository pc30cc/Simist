package com.example.simcompanion.gateway.shell

import android.view.View
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.style.TextOverflow
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.shell.model.GatewayStatus
import com.example.simcompanion.gateway.shell.screens.HomeScreen
import com.example.simcompanion.gateway.shell.screens.StatusHero
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * Right-to-left and large text in the gateway shell (D17 step U6): Arabic, Persian and Urdu lay the shell out right to
 * left (Settings, at the top bar's end, sits on the left), English left to right; at font scale 2.0 on a 360 dp phone
 * no hero text can be clipped or cut short (it wraps within the screen: no line limit, no fixed height), for every
 * GatewayStatus.
 */
@RunWith(RobolectricTestRunner::class)
class ShellRtlFontScaleTest {
    private val app get() = RuntimeEnvironment.getApplication()

    private fun settingsButton(r: ShellRender): SemanticsNode =
        r.clickables().single { it.descriptions() == listOf(app.getString(R.string.shell_settings_title)) }

    private fun assertDirection(rtl: Boolean) {
        val r = ShellRender { HomeScreen(ShellFacts(), ShellActions(), onSettings = {}, onShowPairing = {}) }
        assertEquals(if (rtl) View.LAYOUT_DIRECTION_RTL else View.LAYOUT_DIRECTION_LTR, r.activity.resources.configuration.layoutDirection)
        val width = r.root.view.width
        val settings = settingsButton(r).boundsInRoot
        if (rtl) {
            assertTrue("Settings on the left: $settings in $width", settings.right < width / 2f)
        } else {
            assertTrue("Settings on the right: $settings in $width", settings.left > width / 2f)
        }
    }

    @Test
    @Config(qualifiers = "ar-w360dp-h800dp")
    fun arabicIsRightToLeft() = assertDirection(rtl = true)

    @Test
    @Config(qualifiers = "fa-w360dp-h800dp")
    fun persianIsRightToLeft() = assertDirection(rtl = true)

    @Test
    @Config(qualifiers = "ur-w360dp-h800dp")
    fun urduIsRightToLeft() = assertDirection(rtl = true)

    @Test
    @Config(qualifiers = "en-w360dp-h800dp")
    fun englishIsLeftToRight() = assertDirection(rtl = false)

    private fun textLayouts(r: ShellRender): List<Pair<String, TextLayoutResult>> =
        r.nodes(merged = false).mapNotNull { n ->
            val get = n.config.getOrNull(SemanticsActions.GetTextLayoutResult)?.action ?: return@mapNotNull null
            val out = mutableListOf<TextLayoutResult>()
            if (get(out) && out.isNotEmpty()) n.texts().joinToString() to out.first() else null
        }

    /**
     * Robolectric's LEGACY graphics (robolectric.properties; the native graphics bundle is not available here) measures
     * text with stand-in metrics, so pixel widths say nothing. What is checked is what decides clipping on a phone:
     * the text is laid out at the font scale, may wrap (soft wrap, no line limit, no ellipsis), gets a width no wider
     * than the screen, and is not cut in height.
     */
    private fun assertHeroUnclipped() {
        assertEquals(2.0f, app.resources.configuration.fontScale)
        for (status in GatewayStatus.entries) {
            val r = ShellRender { StatusHero(status) {} }
            val width = r.root.view.width
            val layouts = textLayouts(r)
            val expected = listOfNotNull(status.title, status.detail, status.action?.label).map(app::getString)
            assertEquals("$status: every text laid out", expected.sorted(), layouts.map { it.first }.sorted())
            for ((text, layout) in layouts) {
                val input = layout.layoutInput
                assertEquals("$status: \"$text\" font scale", 2.0f, input.density.fontScale)
                assertTrue("$status: \"$text\" may wrap", input.softWrap)
                assertEquals("$status: \"$text\" has a line limit", Int.MAX_VALUE, input.maxLines)
                assertEquals("$status: \"$text\" is cut short", TextOverflow.Clip, input.overflow)
                assertTrue("$status: \"$text\" gets ${input.constraints.maxWidth} px of $width", input.constraints.maxWidth <= width)
                assertFalse("$status: \"$text\" is cut in height", layout.didOverflowHeight)
                assertFalse("$status: \"$text\" has a fixed height", input.constraints.hasFixedHeight)
            }
        }
    }

    @Test
    @Config(qualifiers = "w360dp-h1600dp", fontScale = 2.0f)
    fun largeTextKeepsTheHeroWhole() = assertHeroUnclipped()

    @Test
    @Config(qualifiers = "fa-w360dp-h1600dp", fontScale = 2.0f)
    fun largeTextKeepsThePersianHeroWhole() = assertHeroUnclipped()
}
