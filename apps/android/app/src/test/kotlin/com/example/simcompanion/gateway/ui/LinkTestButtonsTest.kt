package com.example.simcompanion.gateway.ui

import android.app.Application
import android.os.Looper
import android.os.SystemClock
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.material3.MaterialTheme
import androidx.compose.ui.platform.ViewRootForTest
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import com.example.simcompanion.gateway.R
import com.example.simcompanion.protocol.PairingState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import java.time.Duration

/**
 * The link test's start buttons (EV-B04-BG-2 F8): on a paired phone the echo test's Start is disabled, a tap on it
 * starts nothing, and a note says why; "Start LK1 session" and Stop stay. Rendered under Robolectric and read through
 * Compose semantics (no Compose UI test library in this build); taps are real touch events on the Compose view.
 * LinkTestScreen passes the stored pairing's state in; that it does is not tested here (a Keystore-sealed pairing).
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w900dp-h1200dp")
class LinkTestButtonsTest {
    private val app: Application get() = RuntimeEnvironment.getApplication()
    private val start get() = app.getString(R.string.link_test_start)
    private val startSession get() = app.getString(R.string.link_session_start)
    private val stop get() = app.getString(R.string.link_test_stop)
    private val note get() = app.getString(R.string.link_test_echo_off_paired)

    private val taps = mutableListOf<String>()
    private lateinit var root: ViewRootForTest

    private fun render(hasPermissions: Boolean, pairingState: PairingState?) {
        val activity = Robolectric.buildActivity(ComponentActivity::class.java).setup().get()
        activity.setContent {
            MaterialTheme {
                LinkTestButtons(
                    hasPermissions = hasPermissions,
                    pairingState = pairingState,
                    onRequestPermissions = { taps += "grant" },
                    onStart = { taps += "echo" },
                    onStartSession = { taps += "session" },
                    onStop = { taps += "stop" },
                )
            }
        }
        idle()
        root = findRoot(activity.window.decorView) ?: throw AssertionError("no Compose root view")
        root.measureAndLayoutForTest()
    }

    private fun findRoot(v: View): ViewRootForTest? = when {
        v is ViewRootForTest -> v
        v is ViewGroup -> (0 until v.childCount).firstNotNullOfOrNull { findRoot(v.getChildAt(it)) }
        else -> null
    }

    private fun idle() = shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(100))

    private fun nodes(n: SemanticsNode = root.semanticsOwner.rootSemanticsNode): List<SemanticsNode> =
        listOf(n) + n.children.flatMap { nodes(it) }

    private fun SemanticsNode.texts() = config.getOrNull(SemanticsProperties.Text).orEmpty().map { it.text }

    private fun button(label: String): SemanticsNode =
        nodes().single { it.config.getOrNull(SemanticsProperties.Role) == Role.Button && it.texts() == listOf(label) }

    private fun SemanticsNode.enabled() = SemanticsProperties.Disabled !in config

    private fun noteShown() = nodes().any { it.texts() == listOf(note) }

    /** A finger down and up in the middle of [node], dispatched to the Compose view. */
    private fun tap(node: SemanticsNode) {
        val b = node.boundsInRoot
        assertTrue("$b", b.width > 0 && b.height > 0)
        val x = b.center.x
        val y = b.center.y
        val t = SystemClock.uptimeMillis()
        root.view.dispatchTouchEvent(MotionEvent.obtain(t, t, MotionEvent.ACTION_DOWN, x, y, 0))
        root.view.dispatchTouchEvent(MotionEvent.obtain(t, t + 50, MotionEvent.ACTION_UP, x, y, 0))
        idle()
    }

    @Test
    fun onAPairedPhoneTheEchoStartIsDisabledAndATapStartsNothing() {
        render(hasPermissions = true, pairingState = PairingState.PAIRED)
        assertFalse("echo Start", button(start).enabled())
        assertTrue("Start LK1 session", button(startSession).enabled())
        assertTrue("Stop", button(stop).enabled())
        assertTrue("the note says why", noteShown())
        tap(button(start))
        assertEquals(emptyList<String>(), taps)
        tap(button(startSession))
        assertEquals(listOf("session"), taps)
    }

    @Test
    fun anUnpairedPhoneOffersTheEchoStartAsBefore() {
        for (state in listOf(null) + PairingState.entries.filter { it != PairingState.PAIRED }) {
            taps.clear()
            render(hasPermissions = true, pairingState = state)
            assertTrue("$state", button(start).enabled())
            assertFalse("$state", noteShown())
            tap(button(start))
            assertEquals("$state", listOf("echo"), taps)
        }
    }

    @Test
    fun withoutPermissionsNeitherStartIsOffered() {
        for (state in listOf(null, PairingState.PAIRED)) {
            render(hasPermissions = false, pairingState = state)
            assertFalse("$state", button(start).enabled())
            assertFalse("$state", button(startSession).enabled())
            assertTrue("$state", button(app.getString(R.string.link_test_grant)).enabled())
            assertEquals("$state", state == PairingState.PAIRED, noteShown())
        }
    }
}
