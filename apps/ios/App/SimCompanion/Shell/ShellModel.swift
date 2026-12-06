// The product shell's state (D17-UI-PLAN.md sections 2 and 8, "Shell root"): which phone it shows (the live Android
// phone over `LiveShellSource`, DEBUG only, or the sample phone over `DemoShellSource`), the link status, the selected
// tab and the keypad sheet. Lives only as long as the shell root is shown; nothing is persisted.
//
// The link status of the live phone comes from `LiveLinkStatus` (DEBUG), one reducer per process with its own clock and
// timer: opening the shell again, or switching between the live and the sample phone, never restarts the 60-s looking
// window (U7 review R2, R3). The sample phone has no link status: it cannot see the real link.
//
// `phone` is the live `PhoneCenter` in both modes (DEBUG). The live shell mounts its `ShellCallPresenter` on it; the
// sample phone only watches it, and a live call leaves the sample phone for the live shell (`LiveCallRule`), so the
// real call screen and its return banner never sit under the sample banner (U7 review R4). The sample phone never
// reaches it otherwise: `DemoShellSource` has no command path, and the sample banner stays on every tab and sheet.

import Foundation
import Observation
import SimCompanionShell

@MainActor
@Observable
final class ShellModel {
    let mode: ShellMode
    let source: any ShellSource
    /// The live phone: the call presenter's in the live shell, watched for a live call in the sample phone; nil in a
    /// release build, which has no link session.
    let phone: PhoneCenter?

    var selectedTab: ShellTab = .calls
    var keypadShown = false

    private let readStatus: @MainActor () -> CompanionStatus?
    private let refreshLink: @MainActor () -> Void

    private init(mode: ShellMode, source: any ShellSource, phone: PhoneCenter?,
                 readStatus: @escaping @MainActor () -> CompanionStatus?,
                 refreshLink: @escaping @MainActor () -> Void) {
        self.mode = mode
        self.source = source
        self.phone = phone
        self.readStatus = readStatus
        self.refreshLink = refreshLink
    }

    /// The shell for [mode]. The live mode needs the DEBUG link session; a release build has no entry to the shell and
    /// would get the sample phone here.
    static func make(_ mode: ShellMode) -> ShellModel {
        #if DEBUG
        if mode == .live {
            let live = LiveShellSource(session: CompanionLinkService.shared.session)
            let link = LiveLinkStatus.shared
            return ShellModel(mode: .live, source: live, phone: live.phone,
                              readStatus: { link.status }, refreshLink: { link.refresh() })
        }
        let phone: PhoneCenter? = CompanionLinkService.shared.session.phone
        #else
        let phone: PhoneCenter? = nil
        #endif
        let sample = DemoShellSource(nowMs: UInt64(max(0, Date().timeIntervalSince1970 * 1000)), text: { $0.localized })
        return ShellModel(mode: .sample, source: sample, phone: phone, readStatus: { nil }, refreshLink: {})
    }

    /// The sample banner, shown on every tab and sheet of the sample phone.
    var sampleBanner: SampleBanner? { (source as? DemoShellSource)?.banner }

    /// The live link's status; nil for the sample phone. Read in a view body (observation of `LiveLinkStatus`).
    var status: CompanionStatus? { readStatus() }

    /// Reads the link inputs again (Bluetooth access is not observable): when the shell appears and when the app
    /// becomes active.
    func refreshStatus() {
        refreshLink()
    }
}
