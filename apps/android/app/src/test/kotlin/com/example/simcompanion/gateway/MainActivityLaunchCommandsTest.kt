package com.example.simcompanion.gateway

import android.app.Application
import android.content.Intent
import android.os.Bundle
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.gateway.link.NoiseFixture
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.ParameterizedRobolectricTestRunner
import org.robolectric.Robolectric
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ActivityController
import org.robolectric.shadows.ShadowLog

/**
 * Every launch command of MainActivity acts exactly once per launch: at a fresh launch, and for each `am start` into the
 * running activity (onNewIntent), never again from the same intent when the activity is recreated (a configuration
 * change; the same after a launch into the running activity, whose intent setIntent made the current one; a restore
 * after process death) or relaunched from Recents once its task has no activity left (with the task's base intent: the
 * first launch's, or the last `am start --activity-single-top` into the activity). Otherwise a recreation after a QA
 * launch with `sc_pairing_unpair` unpairs the owner's pairing again, and one after a synthetic trigger sends an event
 * the background run did not trigger (verifier finding on EV-B04-BG-2 F8, after MainActivityLinkExtrasTest's link-test
 * case).
 *
 * Each command (the parameter, named by its extra) is counted where a host test can see it:
 * - `sc_link_test`: the LinkTestService starts.
 * - `sc_link_unauthenticated`, `sc_l2cap_probe` (each with `sc_link_test`): the controller's opt-in and probe plan,
 *   cleared after each look so that setting them again shows.
 * - `sc_noise_static` (keys) and `sc_pairing_attempt` (a PB1 window: with `sc_noise_public`): the controller's log line
 *   for the fixture. The secure-session library is not loaded on the JVM, so the fixture is refused at that check,
 *   after its extras were read (`error: Noise fixture refused: secure-session library not available …`); on a phone
 *   the line is `LK1 Noise … set`. Either counts as one application. Synthetic keys made for this test.
 * - `sc_pairing_open`: without Bluetooth permissions, so Pair stops at its first check with
 *   `error: Bluetooth permissions not granted` (with them it makes the Keystore-sealed pairing, which a host test
 *   cannot).
 * - `sc_pairing_cancel`, `sc_pairing_unpair`: through the controller's seams [LinkTestController.cancelPairingForLaunch]
 *   and [LinkTestController.unpairForLaunch], which count the presses (no Keystore-sealed pairing here). That the
 *   default seams call the stored pairing is not tested.
 * - `sc_synthetic_event`: the controller's `SYNTH refused: no LK1 session running` line (no session runs here).
 * - `sc_synthetic_history_new` (BAT-1, read by the debug build's history only, src/debug DebugSyntheticRun): its own
 *   `SYNTH history new prev=N` line under SCLinkTest (Robolectric's log; the history logs it past the controller's log).
 * - `sc_synthetic_series`, `sc_synthetic_series_stop` (the BAT-1 timed series, debug builds only): the series' own
 *   `SYNTH series refused: no LK1 session running` and `SYNTH series stop: no series active` lines (no session runs
 *   here, so no series is armed; MainActivitySeriesExtrasTest arms one).
 * The tests run the development debug variant, so BuildConfig.DEBUG is true and the debug-only extras are honoured.
 */
@RunWith(ParameterizedRobolectricTestRunner::class)
class MainActivityLaunchCommandsTest(private val extra: String) {
    companion object {
        @JvmStatic
        @ParameterizedRobolectricTestRunner.Parameters(name = "{0}")
        fun commands(): List<Array<Any>> = listOf(
            MainActivity.EXTRA_LINK_TEST,
            MainActivity.EXTRA_LINK_UNAUTHENTICATED,
            MainActivity.EXTRA_L2CAP_PROBE,
            NoiseFixture.EXTRA_STATIC,
            NoiseFixture.EXTRA_ATTEMPT,
            MainActivity.EXTRA_PAIRING_OPEN,
            MainActivity.EXTRA_PAIRING_CANCEL,
            MainActivity.EXTRA_PAIRING_UNPAIR,
            MainActivity.EXTRA_SYNTHETIC_EVENT,
            HISTORY_NEW,
            SERIES,
            SERIES_STOP,
        ).map { arrayOf<Any>(it) }

        /** DebugSyntheticRun.EXTRA_HISTORY_NEW, spelled out: that class exists in debug variants only. */
        private const val HISTORY_NEW = "sc_synthetic_history_new"

        /** DebugSyntheticRun.EXTRA_SERIES and EXTRA_SERIES_STOP, spelled out (debug variants only). */
        private const val SERIES = "sc_synthetic_series"
        private const val SERIES_STOP = "sc_synthetic_series_stop"

        // Synthetic fixture values, made for this test only.
        private val STATIC_HEX = "11".repeat(32)
        private val PSK_HEX = "22".repeat(32)
        private val PUBLIC_HEX = "33".repeat(32)
        private val ATTEMPT_HEX = "44".repeat(8)
    }

    /** A launch command: the extras of its `am start`, and how many times it acted since the last call. */
    private class Command(val extras: Intent.() -> Unit, val permissions: Boolean = true, val taken: () -> Int)

    private val app: Application get() = RuntimeEnvironment.getApplication()
    private val controller: LinkTestController get() = LinkTestController.get(app)
    private var cancels = 0
    private var unpairs = 0

    /** Robolectric keeps static state between tests: no controller left from another test or process. */
    private fun noProcess() {
        LinkTestController::class.java.getDeclaredField("instance").apply { isAccessible = true }.set(null, null)
    }

    /** A new process: a new process-wide controller, whose pairing seams count the presses. */
    private fun newProcess() {
        noProcess()
        controller.cancelPairingForLaunch = { cancels++ }
        controller.unpairForLaunch = { unpairs++ }
    }

    /** Lines of the current process's log that [match], each counted once. */
    private inner class LogLines(private val match: (String) -> Boolean) : () -> Int {
        private var owner: LinkTestController? = null
        private var seen = 0

        override fun invoke(): Int {
            val c = controller
            if (c !== owner) {
                owner = c
                seen = 0
            }
            val n = c.state.value.log.count(match)
            return (n - seen).also { seen = n }
        }
    }

    /**
     * The debug run's own lines that start with [prefix] (`SYNTH history new prev=`, `SYNTH series …`) in Robolectric's
     * log since the last call (it persists across processes).
     */
    private inner class HistoryLines(private val prefix: String = "SYNTH history new prev=") : () -> Int {
        private var seen = 0

        override fun invoke(): Int {
            val n = ShadowLog.getLogsForTag(LinkTestController.TAG).count { it.msg.startsWith(prefix) }
            return (n - seen).also { seen = n }
        }
    }

    private fun serviceStarts(): Int = generateSequence { shadowOf(app).nextStartedService }.count()

    private val command: Command = when (extra) {
        MainActivity.EXTRA_LINK_TEST -> Command({ putExtra(MainActivity.EXTRA_LINK_TEST, true) }) { serviceStarts() }
        MainActivity.EXTRA_LINK_UNAUTHENTICATED -> Command({
            putExtra(MainActivity.EXTRA_LINK_TEST, true).putExtra(MainActivity.EXTRA_LINK_UNAUTHENTICATED, true)
        }) {
            if (controller.allowUnauthenticated) 1.also { controller.allowUnauthenticated = false } else 0
        }
        MainActivity.EXTRA_L2CAP_PROBE -> Command({
            putExtra(MainActivity.EXTRA_LINK_TEST, true).putExtra(MainActivity.EXTRA_L2CAP_PROBE, "count=20,sizes=16:1024,stale=1")
        }) {
            if (controller.l2capProbe != null) 1.also { controller.l2capProbe = null } else 0
        }
        NoiseFixture.EXTRA_STATIC -> Command(
            { putExtra(NoiseFixture.EXTRA_STATIC, STATIC_HEX).putExtra(NoiseFixture.EXTRA_PSK, PSK_HEX) },
            taken = LogLines(::isFixtureLine),
        )
        NoiseFixture.EXTRA_ATTEMPT -> Command(
            {
                putExtra(NoiseFixture.EXTRA_STATIC, STATIC_HEX).putExtra(NoiseFixture.EXTRA_PSK, PSK_HEX)
                    .putExtra(NoiseFixture.EXTRA_PUBLIC, PUBLIC_HEX).putExtra(NoiseFixture.EXTRA_ATTEMPT, ATTEMPT_HEX)
            },
            taken = LogLines(::isFixtureLine),
        )
        MainActivity.EXTRA_PAIRING_OPEN -> Command(
            { putExtra(MainActivity.EXTRA_PAIRING_OPEN, true) },
            permissions = false,
            taken = LogLines { it == "error: Bluetooth permissions not granted" },
        )
        MainActivity.EXTRA_PAIRING_CANCEL -> Command({ putExtra(MainActivity.EXTRA_PAIRING_CANCEL, true) }) {
            cancels.also { cancels = 0 }
        }
        MainActivity.EXTRA_PAIRING_UNPAIR -> Command({ putExtra(MainActivity.EXTRA_PAIRING_UNPAIR, true) }) {
            unpairs.also { unpairs = 0 }
        }
        MainActivity.EXTRA_SYNTHETIC_EVENT -> Command(
            { putExtra(MainActivity.EXTRA_SYNTHETIC_EVENT, 1) },
            taken = LogLines { it.startsWith("SYNTH ") },
        )
        HISTORY_NEW -> Command({ putExtra(HISTORY_NEW, true) }, taken = HistoryLines())
        SERIES -> Command(
            { putExtra(SERIES, "settle=120;gaps=60") },
            taken = HistoryLines("SYNTH series refused: no LK1 session running"),
        )
        SERIES_STOP -> Command({ putExtra(SERIES_STOP, true) }, taken = HistoryLines("SYNTH series stop: no series active"))
        else -> error("no command $extra")
    }

    private fun isFixtureLine(line: String) = line.startsWith("LK1 Noise ") || line.startsWith("error: Noise fixture refused")

    @Before
    fun setUp() {
        // The development screens' launch extras and link test: development and lab builds only, never a product
        // channel (D21, D42; the product shell has its own tests).
        assumeTrue(!BuildConfig.PRODUCT)
        newProcess()
        if (command.permissions) shadowOf(app).grantPermissions(*LinkTestController.REQUIRED_PERMISSIONS)
        else shadowOf(app).denyPermissions(*LinkTestController.REQUIRED_PERMISSIONS)
    }

    @After
    fun tearDown() = noProcess()

    /** The command's `am start`: a new intent each time, as each adb command is. */
    private fun launch() = Intent(app, MainActivity::class.java).apply(command.extras)

    /** A launch without any extra (the launcher). */
    private fun plain() = Intent(app, MainActivity::class.java)

    /** Android's relaunch of [ac] in the same process, with [intent] and the saved state (see the test below). */
    private fun relaunch(ac: ActivityController<MainActivity>, intent: Intent): ActivityController<MainActivity> {
        val saved = Bundle()
        ac.pause().saveInstanceState(saved).stop().destroy()
        return Robolectric.buildActivity(MainActivity::class.java, intent).setup(saved)
    }

    @Test
    fun aFreshLaunchAppliesItOnce() {
        Robolectric.buildActivity(MainActivity::class.java, launch()).setup()
        assertEquals(1, command.taken())
    }

    @Test
    fun eachLaunchIntoTheRunningActivityAppliesItOnce() {
        val ac = Robolectric.buildActivity(MainActivity::class.java, plain()).setup()
        assertEquals("a launch without the extra", 0, command.taken())
        ac.newIntent(launch()) // am start --activity-single-top
        assertEquals(1, command.taken())
        ac.newIntent(launch()) // the next am start
        assertEquals(1, command.taken())
    }

    @Test
    fun aConfigurationChangeDoesNotRepeatIt() {
        val ac = Robolectric.buildActivity(MainActivity::class.java, launch()).setup()
        assertEquals(1, command.taken())
        ac.recreate() // dark mode, font scale, locale: the activity has no configChanges
        assertEquals("nothing again from the launch's intent", 0, command.taken())
    }

    @Test
    fun aConfigurationChangeAfterALaunchIntoTheRunningActivityDoesNotRepeatIt() {
        val ac = Robolectric.buildActivity(MainActivity::class.java, plain()).setup()
        val launch = launch()
        ac.newIntent(launch) // am start --activity-single-top; onNewIntent calls setIntent
        assertEquals(1, command.taken())
        // Android relaunches a recreated activity with its current intent (the one setIntent stored), while
        // Robolectric's recreate() attaches the first launch's intent again: relaunch by hand, same process.
        assertSame(launch, ac.get().intent)
        relaunch(ac, ac.get().intent)
        assertEquals("nothing again from the current intent", 0, command.taken())
    }

    @Test
    fun aRestoreAfterProcessDeathDoesNotRepeatIt() {
        val first = Robolectric.buildActivity(MainActivity::class.java, launch()).setup()
        assertEquals(1, command.taken())
        val saved = Bundle()
        first.pause().saveInstanceState(saved).stop().destroy()
        newProcess() // the process dies; the service is START_NOT_STICKY
        // The task is restored from Recents: the intent that launched the activity, with the saved state.
        Robolectric.buildActivity(MainActivity::class.java, launch()).setup(saved)
        assertEquals("nothing from the restore", 0, command.taken())
    }

    @Test
    fun aRelaunchFromRecentsDoesNotRepeatIt() {
        val first = Robolectric.buildActivity(MainActivity::class.java, launch()).setup()
        assertEquals(1, command.taken())
        // The activity ends without saved state and its task stays in Recents. Here Back finishes it: Android 14 and
        // later do so for a task's root that the home screen did not launch with its MAIN/LAUNCHER intent (one that
        // adb's `am start -n` launched, for example); Android 13 moves the task to the back instead.
        first.get().finish()
        first.pause().stop().destroy()
        // A tap on the task's card starts the activity again with no saved state and the task's base intent, here the
        // first launch's, marked FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY.
        val again = launch().addFlags(Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY)
        Robolectric.buildActivity(MainActivity::class.java, again).setup()
        assertEquals("nothing from the relaunch", 0, command.taken())
    }

    @Test
    fun aRelaunchFromRecentsWithTheLastCommandDoesNotRepeatIt() {
        val ac = Robolectric.buildActivity(MainActivity::class.java, plain()).setup()
        assertEquals("a launch without the extra", 0, command.taken())
        val last = launch()
        // `am start --activity-single-top` into the activity, the root of its task: onNewIntent acts on it, and
        // Android's ActivityStarter also makes it the task's base intent. That is the system's own copy, which
        // NoiseFixture.read's removeExtra on the activity's intent does not reach.
        val base = Intent(last)
        ac.newIntent(last)
        assertEquals(1, command.taken())
        // The process dies while the activity is in the foreground (a crash, for example): it has no saved state yet,
        // so Android drops the activity and keeps its task in Recents. Nothing of the old process runs again.
        newProcess()
        // A tap on the task's card, or the crash dialog's "Open app again", starts the activity with no saved state and
        // the task's base intent, now that last command, marked FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY.
        val again = base.addFlags(Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY)
        Robolectric.buildActivity(MainActivity::class.java, again).setup()
        assertEquals("nothing again from the last command", 0, command.taken())
    }
}
