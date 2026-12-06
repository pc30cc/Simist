package com.example.simcompanion.gateway.shell

import android.os.Looper
import android.os.SystemClock
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.Composable
import androidx.compose.ui.platform.ViewRootForTest
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import com.example.simcompanion.gateway.ui.theme.ShellTheme
import org.junit.Assert.assertTrue
import org.robolectric.Robolectric
import org.robolectric.Shadows.shadowOf
import java.time.Duration

/**
 * Renders shell UI in a Robolectric activity and reads it through Compose semantics, as LinkTestButtonsTest does (no
 * Compose UI test library in this build): the merged and unmerged trees, sizes in dp, and real touch events.
 */
internal class ShellRender(content: @Composable () -> Unit) {
    val activity: ComponentActivity = Robolectric.buildActivity(ComponentActivity::class.java).setup().get()
    val root: ViewRootForTest

    init {
        activity.setContent { ShellTheme { content() } }
        idle()
        root = findRoot(activity.window.decorView) ?: throw AssertionError("no Compose root view")
        layout()
    }

    val density: Float get() = activity.resources.displayMetrics.density

    fun idle() = shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(100))

    fun layout() {
        idle()
        root.measureAndLayoutForTest()
    }

    fun nodes(merged: Boolean = true): List<SemanticsNode> {
        val top = if (merged) root.semanticsOwner.rootSemanticsNode else root.semanticsOwner.unmergedRootSemanticsNode
        fun walk(n: SemanticsNode): List<SemanticsNode> = listOf(n) + n.children.flatMap(::walk)
        return walk(top)
    }

    fun clickables(): List<SemanticsNode> = nodes().filter { SemanticsActions.OnClick in it.config }

    /** A finger down and up in the middle of [node], dispatched to the Compose view. */
    fun tap(node: SemanticsNode) {
        val b = node.boundsInRoot
        assertTrue("$b", b.width > 0 && b.height > 0)
        val t = SystemClock.uptimeMillis()
        root.view.dispatchTouchEvent(MotionEvent.obtain(t, t, MotionEvent.ACTION_DOWN, b.center.x, b.center.y, 0))
        root.view.dispatchTouchEvent(MotionEvent.obtain(t, t + 50, MotionEvent.ACTION_UP, b.center.x, b.center.y, 0))
        idle()
    }

    private fun findRoot(v: View): ViewRootForTest? = when (v) {
        is ViewRootForTest -> v
        is ViewGroup -> (0 until v.childCount).firstNotNullOfOrNull { findRoot(v.getChildAt(it)) }
        else -> null
    }
}

internal fun SemanticsNode.texts(): List<String> = config.getOrNull(SemanticsProperties.Text).orEmpty().map { it.text }

internal fun SemanticsNode.descriptions(): List<String> = config.getOrNull(SemanticsProperties.ContentDescription).orEmpty()

internal fun SemanticsNode.isButton(): Boolean = config.getOrNull(SemanticsProperties.Role) == Role.Button

/** Width and height of the node's layout, in dp (unclipped, so a node below the fold counts too). */
internal fun SemanticsNode.sizeDp(density: Float): Pair<Float, Float> = size.width / density to size.height / density
