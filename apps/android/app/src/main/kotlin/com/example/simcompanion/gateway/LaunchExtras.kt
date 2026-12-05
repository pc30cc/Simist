package com.example.simcompanion.gateway

import android.content.Intent
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.gateway.link.NoiseFixture
import com.example.simcompanion.protocol.PairingWindow

/**
 * The launch extras of [MainActivity] that only debug builds honour (PRIVACY_DATA_MAP RG6). The activity is exported
 * (it is the launcher), so in any other build any installed app could send them: debug fixture keys would take the
 * paired session's commands and media away, and `sc_link_test` would start the unauthenticated LT1 echo service.
 * [debug] is `BuildConfig.DEBUG` (a parameter so the release rule is host-tested). The paired session never depends on
 * these extras: it starts from the screen's buttons, a pairing, or the boot receiver, in every build.
 */
object LaunchExtras {
    /** The link test a launch asks to start (`--ez sc_link_test true`, `--es sc_link_mode session`), or null. */
    fun linkTestStart(debug: Boolean, intent: Intent): LinkTestController.Mode? =
        if (debug && intent.getBooleanExtra(MainActivity.EXTRA_LINK_TEST, false)) MainActivity.modeOf(intent) else null

    /** A launch that opens the link-test tab (a link test or a debug pairing extra). */
    fun opensLinkTest(debug: Boolean, intent: Intent): Boolean = debug && (
        intent.getBooleanExtra(MainActivity.EXTRA_LINK_TEST, false) ||
            intent.getBooleanExtra(MainActivity.EXTRA_PAIRING_OPEN, false)
        )

    /** The debug fixture keys of a launch ([NoiseFixture]); outside debug builds they are removed unread (Absent). */
    fun noiseFixture(
        debug: Boolean,
        intent: Intent,
        onWindowChange: (PairingWindow.State) -> Unit = {},
    ): NoiseFixture.Outcome {
        if (!debug) {
            NoiseFixture.discard(intent)
            return NoiseFixture.Outcome.Absent
        }
        return NoiseFixture.read(intent, onWindowChange)
    }
}
