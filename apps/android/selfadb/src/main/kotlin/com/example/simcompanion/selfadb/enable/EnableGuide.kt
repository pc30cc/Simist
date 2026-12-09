package com.example.simcompanion.selfadb.enable

/**
 * Component 1 of the product route (docs/lab/CALL-AUDIO-2-product-route.md §4): the enablement guide as a pure state
 * machine. Given what the app can read about the phone's own setup state ([SetupFacts]), it decides the single next
 * [SetupStep] to put in front of the user and which Settings page to open for it, plus an iTell-style [plan] checklist
 * of the setup milestones. Nothing here is Android: [SettingsTarget] is a plain description that a thin `:app` adapter
 * turns into an Intent, and each step names its copy by a stable key the UI localises (CALL-AUDIO-2 §7 / COPY-RULES).
 *
 * First-enablement rule (ADR-0011 R9, §5): the app **never** flips a switch for the first enablement. Every "on" step
 * ([ENABLE_DEVELOPER_OPTIONS], [ENABLE_WIRELESS_DEBUGGING]) is the user's own action on their own phone; the guide only
 * opens the right page and reads the result. No phone is judged by its model (D41): the guide reads the live settings,
 * not a device list.
 *
 * Boundary with the lifecycle: the guide's job is to reach a **stored pairing**. Once [SetupFacts.paired] is true the
 * guide is done ([SetupStep.READY]) and [com.example.simcompanion.selfadb.service.CallAudioLifecycle] owns
 * connect / serve / reconnect, including the automatic re-enable after a reboot or Wi-Fi loss. Re-enabling by hand
 * (card state `DISCONNECTED_AFTER_REBOOT`) reuses [SettingsTarget.DEVELOPER_OPTIONS] but is not a first-run step.
 */
object EnableGuide {

    /** A tri-state for a setting the app may not be able to read. */
    enum class Flag { ON, OFF, UNKNOWN }

    /** What the app has observed about its own setup state on this phone. */
    data class SetupFacts(
        /** Developer options (`Settings.Global.DEVELOPMENT_SETTINGS_ENABLED`); world-readable. */
        val developerOptions: Flag = Flag.UNKNOWN,
        /** Wireless debugging (`Settings.Global.adb_wifi_enabled`); world-readable (writing needs WRITE_SECURE_SETTINGS). */
        val wirelessDebugging: Flag = Flag.UNKNOWN,
        /** A pairing record for this phone's own adbd exists (our key is paired). */
        val paired: Boolean = false,
        /** The app is running the pairing handshake right now. */
        val pairingActive: Boolean = false,
    )

    /** A Settings page to open, as a plain action string the `:app` adapter builds an Intent from. */
    enum class SettingsTarget(val action: String) {
        /** About phone — where "Build number" is tapped seven times to reveal Developer options. */
        DEVICE_INFO("android.settings.DEVICE_INFO_SETTINGS"),

        /** Developer options — where the Wireless debugging switch and "Pair device with pairing code" both live. */
        DEVELOPER_OPTIONS("android.settings.APPLICATION_DEVELOPMENT_SETTINGS"),
    }

    /**
     * The single next thing to show. [target] is the page the step's button opens (null when the app is working or
     * done); [waitingOnUser] is true while the user must act (so the UI shows a button, not a spinner).
     */
    enum class SetupStep(val copyKey: String, val target: SettingsTarget?, val waitingOnUser: Boolean) {
        ENABLE_DEVELOPER_OPTIONS("setup_enable_developer_options", SettingsTarget.DEVICE_INFO, true),
        ENABLE_WIRELESS_DEBUGGING("setup_enable_wireless_debugging", SettingsTarget.DEVELOPER_OPTIONS, true),
        OPEN_PAIRING("setup_open_pairing", SettingsTarget.DEVELOPER_OPTIONS, true),
        PAIRING("setup_pairing", null, false),
        READY("setup_ready", null, false),
    }

    /**
     * The next step. A stored pairing wins outright, so a momentary read failure on the switches never undoes setup;
     * a running handshake shows [SetupStep.PAIRING]; otherwise the switches are walked in order. Wireless debugging is
     * treated as "not yet on" whenever it is not [Flag.ON] (OFF or UNKNOWN), so the user is never skipped past the
     * developer-options page — both the switch and the Pair action are on it, so landing there is right either way.
     */
    fun step(f: SetupFacts): SetupStep = when {
        f.paired -> SetupStep.READY
        f.pairingActive -> SetupStep.PAIRING
        f.developerOptions == Flag.OFF -> SetupStep.ENABLE_DEVELOPER_OPTIONS
        f.wirelessDebugging != Flag.ON -> SetupStep.ENABLE_WIRELESS_DEBUGGING
        else -> SetupStep.OPEN_PAIRING
    }

    /** A setup milestone, for the iTell-style checklist. */
    enum class Milestone(val copyKey: String) {
        DEVELOPER_OPTIONS("setup_milestone_developer_options"),
        WIRELESS_DEBUGGING("setup_milestone_wireless_debugging"),
        PAIRED("setup_milestone_paired"),
    }

    enum class MilestoneStatus { DONE, CURRENT, PENDING }

    data class PlanItem(val milestone: Milestone, val status: MilestoneStatus)

    /**
     * The three setup milestones with their status. A milestone reads [MilestoneStatus.DONE] from evidence a later
     * state is reached (wireless debugging on, or paired, implies developer options on even when it reads
     * [Flag.UNKNOWN]); the milestone that matches the current [step] reads [MilestoneStatus.CURRENT]; the rest are
     * [MilestoneStatus.PENDING].
     */
    fun plan(f: SetupFacts): List<PlanItem> {
        val cur = step(f)
        val devDone = f.developerOptions == Flag.ON || f.wirelessDebugging == Flag.ON || f.paired
        val dbgDone = f.wirelessDebugging == Flag.ON || f.paired
        val pairedDone = f.paired
        return listOf(
            PlanItem(Milestone.DEVELOPER_OPTIONS, statusFor(devDone, cur == SetupStep.ENABLE_DEVELOPER_OPTIONS)),
            PlanItem(Milestone.WIRELESS_DEBUGGING, statusFor(dbgDone, cur == SetupStep.ENABLE_WIRELESS_DEBUGGING)),
            PlanItem(Milestone.PAIRED, statusFor(pairedDone, cur == SetupStep.OPEN_PAIRING || cur == SetupStep.PAIRING)),
        )
    }

    private fun statusFor(done: Boolean, current: Boolean): MilestoneStatus = when {
        done -> MilestoneStatus.DONE
        current -> MilestoneStatus.CURRENT
        else -> MilestoneStatus.PENDING
    }
}
