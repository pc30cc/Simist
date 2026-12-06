// The product shell's state (D17-UI-PLAN.md sections 2 and 8, "Shell root"): which phone it shows (the live Android
// phone over `LiveShellSource`, DEBUG only, or the sample phone over `DemoShellSource`), the link status with its timer,
// the selected tab and the keypad sheet. Lives only as long as the shell root is shown; nothing is persisted.
//
// The link status is `CompanionStatusReducer` with a monotonic clock in milliseconds (`ProcessInfo.systemUptime`). The
// view reads `linkInputs` in its body, so SwiftUI redraws when the session's state, pairing or command client changes,
// and reduces on every change; `waitForScheduledChange` redraws when "Looking" turns into "Can't reach" by itself.
// The looking window starts when the shell opens (or when the link drops while it is open).
//
// `phone` is the live `PhoneCenter` in both modes (DEBUG): the shell's own `ShellCallPresenter` is bound to it, so a
// real call shows its call screen whatever the shell shows. The sample phone never reaches it: `DemoShellSource` has no
// command path, and the sample banner stays on every tab and sheet.

import Foundation
import Observation
import SimCompanionShell

@MainActor
@Observable
final class ShellModel {
    let mode: ShellMode
    let source: any ShellSource
    /// The live phone for the call presenter; nil in a release build, which has no link session.
    let phone: PhoneCenter?

    var selectedTab: ShellTab = .calls
    var keypadShown = false

    /// The link status (live mode), nil for the sample phone, which cannot see the real link.
    private(set) var status: CompanionStatus? = nil
    /// When the status changes by itself (monotonic ms), if nothing else changes first.
    private(set) var nextStatusChangeMs: Int64? = nil

    private let readInputs: (@MainActor () -> LinkInputs)?
    @ObservationIgnored private var reducer: CompanionStatusReducer
    @ObservationIgnored private var lastInputs: LinkInputs? = nil

    private init(mode: ShellMode, source: any ShellSource, phone: PhoneCenter?,
                 readInputs: (@MainActor () -> LinkInputs)?) {
        self.mode = mode
        self.source = source
        self.phone = phone
        self.readInputs = readInputs
        reducer = CompanionStatusReducer(launchedAtMs: Self.nowMs())
    }

    /// The shell for [mode]. The live mode needs the DEBUG link session; a release build has no entry to the shell and
    /// would get the sample phone here.
    static func make(_ mode: ShellMode) -> ShellModel {
        #if DEBUG
        if mode == .live {
            let live = LiveShellSource(session: CompanionLinkService.shared.session)
            return ShellModel(mode: .live, source: live, phone: live.phone, readInputs: { live.linkInputs })
        }
        let phone: PhoneCenter? = CompanionLinkService.shared.session.phone
        #else
        let phone: PhoneCenter? = nil
        #endif
        let sample = DemoShellSource(nowMs: UInt64(max(0, Date().timeIntervalSince1970 * 1000)), text: { $0.localized })
        return ShellModel(mode: .sample, source: sample, phone: phone, readInputs: nil)
    }

    /// The sample banner, shown on every tab and sheet of the sample phone.
    var sampleBanner: SampleBanner? { (source as? DemoShellSource)?.banner }

    /// The link inputs now; nil for the sample phone. Read in a view body (observation).
    var linkInputs: LinkInputs? { readInputs?() }

    /// Reduces the link status for [inputs] (nil: the sample phone, no status).
    func reduce(_ inputs: LinkInputs?) {
        lastInputs = inputs
        guard let inputs else {
            status = nil
            nextStatusChangeMs = nil
            return
        }
        status = reducer.reduce(inputs, nowMs: Self.nowMs())
        nextStatusChangeMs = reducer.nextChangeMs()
    }

    /// Reads the inputs again (Bluetooth access is not observable) and reduces: when the app becomes active.
    func refreshStatus() {
        reduce(linkInputs)
    }

    /// Waits until the status is due to change by itself, then reduces the last inputs again. Run as a task keyed by
    /// `nextStatusChangeMs`, so a new schedule cancels the old wait.
    func waitForScheduledChange() async {
        guard let due = nextStatusChangeMs else { return }
        let wait = max(0, due - Self.nowMs())
        try? await Task.sleep(for: .milliseconds(wait))
        guard !Task.isCancelled else { return }
        reduce(lastInputs)
    }

    /// Monotonic milliseconds.
    static func nowMs() -> Int64 {
        Int64(ProcessInfo.processInfo.systemUptime * 1000)
    }
}
