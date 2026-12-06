// The sample phone as the app builds it (D17-UI-PLAN.md section 8, "Sample phone"; COPY-RULES.md section 6; step U11):
// `DemoShellSource` with its made-up data in the app's language (the Shell table's `demo.*` keys) and times relative to
// when it opens, and the in-app sample call preview it can show. Everything the sample phone needs from the app goes
// through here, inside the sample phone's own code: scripts/check-shell-ui.sh (class demo) fails on any live path,
// call screen, CallKit, sound, notification or log writer named in Shell/Demo/** (a name check: it sees what this code
// names, not what the types it calls do), so nothing here names the Android phone's command path, `PhoneCenter`,
// CallKit, a sound, a notification or a log line. Whether a live call is shown (which refuses the preview and leaves
// the sample phone, `LiveCallRule`) is read by `ShellModel` from the live phone and passed in as a Bool.

import Foundation
import SimCompanionShell

@MainActor
enum DemoSourceAdapter {
    /// A new sample phone opened at [now]: a separate memory-only store, never the live one.
    static func makeSource(now: Date = Date()) -> DemoShellSource {
        DemoShellSource(nowMs: nowMs(now), text: { $0.localized })
    }

    /// [date] in milliseconds since 1970, never negative.
    static func nowMs(_ date: Date) -> UInt64 {
        UInt64(max(0, date.timeIntervalSince1970 * 1000))
    }

    /// The sample phone's banner; nil for any other source.
    static func banner(_ source: any ShellSource) -> SampleBanner? {
        (source as? DemoShellSource)?.banner
    }

    /// The sample call preview of [source], or why it does not open (a live call is shown); nil for any source that is
    /// not the sample phone, which has no preview (`DemoShellSource.callPreview` checks `isSample`).
    static func callPreview(_ source: any ShellSource, liveCallShown: Bool) -> DemoCallPreviewOpening? {
        (source as? DemoShellSource)?.callPreview(region: ShellFormat.region, liveCallShown: liveCallShown)
    }

    /// A tap on [control] of the sample call preview, through the sample phone ("Sample phone: no call was made.",
    /// its store left as it is); nil for any other source.
    static func tapCallPreview(_ source: any ShellSource, _ control: DemoCallControl) -> ShellActionOutcome? {
        (source as? DemoShellSource)?.tapCallPreview(control)
    }
}
