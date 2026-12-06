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
//
// Setup (U8): the live shell starts with `SetupFlow` (Welcome, pair, share, Ready) unless a pairing is stored, and
// follows the pairing state (`pairingChanged`). The pair step drives the development path's own pairing calls through
// `ShellPairing` (the live source, DEBUG), so the LK1 pairing transitions it logs are the same. The sample phone has no
// setup and no pairing.

import Foundation
import Observation
import SimCompanionProtocol
import SimCompanionShell

/// The pairing the shell's pair step drives: the development path's own calls (`LinkSessionModel.pair(with:)`,
/// `cancelPairing()`), read through observable state. Implemented by the live source in debug builds only.
@MainActor
protocol ShellPairing: AnyObject {
    /// The stored pairing's state.
    var pairingState: PairingState { get }
    /// When the scanned code runs out; nil when no code is waiting.
    var pairingDeadline: Date? { get }
    /// Whether `CompanionPairing.lastProblem` is set. Its English text is never shown; `PairStepScans` decides whether
    /// it belongs to the pair step now shown.
    var pairingProblemSet: Bool { get }
    /// Hands a scanned pairing text (PB1 prefix) to the link session.
    func pair(with text: String)
    func cancelPairing()
}

@MainActor
@Observable
final class ShellModel {
    let mode: ShellMode
    let source: any ShellSource
    /// The live phone: the call presenter's in the live shell, watched for a live call in the sample phone; nil in a
    /// release build, which has no link session.
    let phone: PhoneCenter?
    /// The live pairing; nil for the sample phone and in a release build.
    let pairing: (any ShellPairing)?

    /// The live shell's setup; nil for the sample phone (and in a release build).
    private(set) var setup: SetupFlow?
    var selectedTab: ShellTab = .calls
    var keypadShown = false
    /// The pair step in a sheet, from the link banner's "Pair now" or "Pair again" once setup is over. Setup has its own
    /// pair step (`SetupEvent.pairTapped`), so the sheet never sits over it (U8 review R4).
    var pairSheetShown = false

    private let readStatus: @MainActor () -> CompanionStatus?
    private let refreshLink: @MainActor () -> Void

    private init(mode: ShellMode, source: any ShellSource, phone: PhoneCenter?, pairing: (any ShellPairing)?,
                 readStatus: @escaping @MainActor () -> CompanionStatus?,
                 refreshLink: @escaping @MainActor () -> Void) {
        self.mode = mode
        self.source = source
        self.phone = phone
        self.pairing = pairing
        // A stored pairing skips setup.
        self.setup = pairing.map { SetupFlow(pairing: $0.pairingState) }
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
            return ShellModel(mode: .live, source: live, phone: live.phone, pairing: live,
                              readStatus: { link.status }, refreshLink: { link.refresh() })
        }
        let phone: PhoneCenter? = CompanionLinkService.shared.session.phone
        #else
        let phone: PhoneCenter? = nil
        #endif
        let sample = DemoShellSource(nowMs: UInt64(max(0, Date().timeIntervalSince1970 * 1000)), text: { $0.localized })
        return ShellModel(mode: .sample, source: sample, phone: phone, pairing: nil, readStatus: { nil }, refreshLink: {})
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

    /// The stored pairing's state; nil for the sample phone. Read in a view body (observation of the link session).
    var pairingState: PairingState? { pairing?.pairingState }

    /// The setup step shown instead of the tabs; nil once setup is over, and always for the sample phone.
    var setupStep: SetupStep? {
        guard let step = setup?.step, step != .finished, step != .samplePhone else { return nil }
        return step
    }

    /// A tap in setup (ignored when it does not belong to the step shown).
    func handle(_ event: SetupEvent) {
        setup?.handle(event)
    }

    /// The pairing state changed: setup follows it, and a pairing made in the pair sheet closes the sheet. While setup
    /// is shown the sheet stays closed: one pair step at a time, with one scan state (U8 review R4).
    func pairingChanged(_ state: PairingState) {
        setup?.pairingChanged(state)
        if state == .paired || setupStep != nil { pairSheetShown = false }
    }
}
