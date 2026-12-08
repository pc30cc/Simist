// The sample phone as the app builds it (D17-UI-PLAN.md section 8, "Sample phone"; COPY-RULES.md section 6; step U11):
// `DemoShellSource` with its made-up data in the app's language (the Shell table's `demo.*` keys) and times relative to
// when it opens, and the in-app sample call preview it can show. Everything the sample phone needs from the app goes
// through here, inside the sample phone's own code: scripts/check-shell-ui.sh (class demo) fails on any live path,
// call screen, CallKit, sound, notification or log writer named in Shell/Demo/** (a name check: it sees what this code
// names, not what the types it calls do), so nothing here names the Android phone's command path, `PhoneCenter`,
// CallKit, a sound, a notification or a log line. Whether a live call is shown (which refuses the preview and leaves
// the sample phone, `LiveCallRule`) is read by `ShellModel` from the live phone and passed in as a Bool.
//
// NF-3: the sample phone's thread and Recents screens read its made-up store in memory (`DemoShellSource.readScreen`).
// SwiftUI sees that through `DemoStoreChanges`, an observable counter read with the store and bumped after a change, so
// the rows, the Unread filter and the Messages tab's badge are drawn again, as the live phone's views are after its
// `version` changes. It lives as long as the sample phone's source: a new sample phone starts unread again.

import Foundation
import Observation
import SimCompanionShell

@MainActor
enum DemoSourceAdapter {
    /// A new sample phone opened at [now]: a separate memory-only store, never the live one, whose read state the
    /// views follow (`DemoStoreChanges`).
    static func makeSource(now: Date = Date()) -> DemoShellSource {
        DemoShellSource(nowMs: nowMs(now), text: { $0.localized }, changes: DemoStoreChanges())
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

/// The sample phone's store changes as SwiftUI sees them (`SampleStoreChanges`): a view that reads the store reads
/// `version`, and a change of its read state bumps it. Memory only.
@MainActor
@Observable
final class DemoStoreChanges: SampleStoreChanges {
    private(set) var version = 0

    func read() {
        let _ = version
    }

    func changed() {
        version += 1
    }
}
