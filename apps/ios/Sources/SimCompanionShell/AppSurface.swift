// Which root the debug app opens (D17 product UI, owner decision D21; docs/product/D17-UI-PLAN.md section 2,
// docs/product/DEV-UI-CONTRACT.md). The development screens stay the default on every plain or script launch: the
// device-run scripts and the owner's step texts open "the session tab" and quote its labels. The product shell opens
// only for an explicit DEBUG launch argument, and never while any argument the development screens or the run scripts
// use is present. The choice is never persisted; the app keeps it in memory (`@State`), so every relaunch, background
// relaunch or script launch starts on the development surface again.
//
// Pure: the app passes a lookup over its launch arguments (`UserDefaults.standard.string(forKey:)`, the same source the
// development screens read their `sc_*` arguments from).

/// What the product shell shows: the live Android phone, or the sample phone (made-up data, no command path).
public enum ShellMode: String, Sendable, CaseIterable {
    case live
    case sample
}

public enum AppSurface: Equatable, Sendable {
    /// Today's development `TabView` (LK1 session tab by default), unchanged.
    case development
    /// The D17 product shell, replacing the root (never overlaid on it).
    case shell(ShellMode)

    /// `-sc_ui product` opens the product shell on the live Android phone.
    public static let uiKey = "sc_ui"
    public static let productValue = "product"
    /// `-sc_ui_demo YES` opens the product shell as the sample phone.
    public static let sampleKey = "sc_ui_demo"

    /// Every launch argument the development screens read or a run script passes (`scripts/mac/*.sh`). Any of them
    /// present means a script or a lab procedure launched the app: the development surface opens, whatever else is set.
    /// A Linux test requires every `-sc_*` token in `scripts/mac/*.sh` to be here.
    public static let developmentKeys: Set<String> = [
        "sc_link_mode", "sc_lab_tools",
        "sc_pairing_scan", "sc_pairing_unpair", "sc_pairing_qr", "sc_pairing_autoconfirm",
        "sc_link_unauthenticated", "sc_replay_probe_after_pongs", "sc_session_max_age_ms",
        "sc_l2cap_probe_echo", "sc_l2cap_probe_stale",
        "sc_noise_static", "sc_noise_peer", "sc_noise_psk",
        "sc_lab_media",
        // Merge of main 257be67 (ADR-0009 option D): the DEBUG start-delay probe runs no link session, so the shell (whose
        // pair step starts one) must never open next to it (review R3-DEV-1).
        "sc_start_delay_probe",
    ]

    /// The surface for this launch. `argument` returns a launch argument's value, nil when it is absent.
    public static func initial(_ argument: (String) -> String?) -> AppSurface {
        if developmentKeys.contains(where: { argument($0) != nil }) { return .development }
        if isYes(argument(sampleKey)) { return .shell(.sample) }
        if argument(uiKey) == productValue { return .shell(.live) }
        return .development
    }

    /// Whether the development screens offer the Preview tab (tag 3) on this launch: only when no development argument
    /// is present (review R2-DEV-1). A script or lab launch (`-sc_link_mode lt1soak`, `-sc_lab_tools YES`, …) can then
    /// never reach the shell, whose root replaces the development `TabView`: that would free the LT1 tab's test with its
    /// view (no "LT1 stopped" line, the idle timer left off) and start the launch-only soak again on the way back.
    public static func offersPreview(_ argument: (String) -> String?) -> Bool {
        !developmentKeys.contains(where: { argument($0) != nil })
    }

    /// The development tab the root shows after leaving the shell: the LK1 session tab (tag 1), as on a plain launch.
    public static let sessionTab = 1

    /// A launch argument read as a Boolean the way the run texts write it (`YES`); anything else is no.
    static func isYes(_ value: String?) -> Bool {
        guard let v = value?.lowercased() else { return false }
        return v == "yes" || v == "true" || v == "1"
    }
}
