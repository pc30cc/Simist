package com.example.simcompanion.gateway.shell

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.BroadcastFrameClock
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Recomposer
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.platform.ViewRootForTest
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import com.example.simcompanion.gateway.ui.theme.ShellTheme
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.android.asCoroutineDispatcher
import kotlinx.coroutines.launch
import org.junit.Assert.assertTrue
import org.robolectric.Robolectric
import org.robolectric.Shadows.shadowOf
import org.robolectric.shadows.ShadowDialog
import java.time.Duration

/**
 * Renders shell UI in a Robolectric activity and reads it through Compose semantics, as LinkTestButtonsTest does (no
 * Compose UI test library in this build): the merged and unmerged trees, sizes in dp, and real touch events; [dialog]
 * reads a dialog the content shows (its own window) the same way.
 *
 * The content recomposes on its own [Recomposer] (a main-looper handler and a frame clock that [idle] ticks), as the
 * Compose test library does, not on the window's default one: that one runs on Compose's process-wide main-thread
 * dispatcher, which a test elsewhere in the run can leave stuck (a dispatch it scheduled is dropped when Robolectric
 * resets the looper, so nothing on it runs again), and a tap's state change would then never show.
 */
internal class ShellRender(content: @Composable () -> Unit) {
    val activity: ComponentActivity = Robolectric.buildActivity(ComponentActivity::class.java).setup().get()
    val root: ViewRootForTest
    private val frames = BroadcastFrameClock()

    init {
        val context = Handler(Looper.getMainLooper()).asCoroutineDispatcher() + frames + Job()
        val recomposer = Recomposer(context)
        CoroutineScope(context).launch { recomposer.runRecomposeAndApplyChanges() }
        activity.setContent(recomposer) { ShellTheme { content() } }
        idle()
        root = findRoot(activity.window.decorView) ?: throw AssertionError("no Compose root view")
        layout()
    }

    val density: Float get() = activity.resources.displayMetrics.density

    /**
     * Lets the content settle for about 100 ms: state written outside a composition (by a tap) is announced to it, the
     * main looper runs, and a frame is sent whenever the content waits for one.
     */
    fun idle() {
        repeat(6) {
            Snapshot.sendApplyNotifications()
            shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(16))
            if (frames.hasAwaiters) frames.sendFrame(SystemClock.uptimeMillis() * 1_000_000L)
        }
        Snapshot.sendApplyNotifications()
        shadowOf(Looper.getMainLooper()).idle()
    }

    fun layout() {
        idle()
        root.measureAndLayoutForTest()
    }

    fun nodes(merged: Boolean = true): List<SemanticsNode> = root.semanticsNodes(merged)

    fun clickables(): List<SemanticsNode> = nodes().filter { SemanticsActions.OnClick in it.config }

    /** A finger down and up in the middle of [node], dispatched to the Compose view. */
    fun tap(node: SemanticsNode) = tap(root, node)

    /** The Compose root of the dialog on screen (Compose's Dialog shows its own window), or null when none is. */
    fun dialog(): ViewRootForTest? {
        idle()
        val d = ShadowDialog.getLatestDialog()?.takeIf { it.isShowing } ?: return null
        return findRoot(d.window!!.decorView)?.also {
            idle()
            it.measureAndLayoutForTest()
        }
    }

    /** A finger down and up in the middle of [node] of [window] (this content's root or a [dialog]'s). */
    fun tap(window: ViewRootForTest, node: SemanticsNode) {
        val b = node.boundsInRoot
        assertTrue("$b", b.width > 0 && b.height > 0)
        val t = SystemClock.uptimeMillis()
        window.view.dispatchTouchEvent(MotionEvent.obtain(t, t, MotionEvent.ACTION_DOWN, b.center.x, b.center.y, 0))
        window.view.dispatchTouchEvent(MotionEvent.obtain(t, t + 50, MotionEvent.ACTION_UP, b.center.x, b.center.y, 0))
        idle()
    }

    private fun findRoot(v: View): ViewRootForTest? = when (v) {
        is ViewRootForTest -> v
        is ViewGroup -> (0 until v.childCount).firstNotNullOfOrNull { findRoot(v.getChildAt(it)) }
        else -> null
    }
}

/** Every semantics node of this Compose root, merged (as TalkBack reads them) or not. */
internal fun ViewRootForTest.semanticsNodes(merged: Boolean = true): List<SemanticsNode> {
    val top = if (merged) semanticsOwner.rootSemanticsNode else semanticsOwner.unmergedRootSemanticsNode
    fun walk(n: SemanticsNode): List<SemanticsNode> = listOf(n) + n.children.flatMap(::walk)
    return walk(top)
}

internal fun SemanticsNode.texts(): List<String> = config.getOrNull(SemanticsProperties.Text).orEmpty().map { it.text }

internal fun SemanticsNode.descriptions(): List<String> = config.getOrNull(SemanticsProperties.ContentDescription).orEmpty()

internal fun SemanticsNode.isButton(): Boolean = config.getOrNull(SemanticsProperties.Role) == Role.Button

/** Width and height of the node's layout, in dp (unclipped, so a node below the fold counts too). */
internal fun SemanticsNode.sizeDp(density: Float): Pair<Float, Float> = size.width / density to size.height / density
