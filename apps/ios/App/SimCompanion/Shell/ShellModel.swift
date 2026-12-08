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
//
// Actions (U9): calls, texts, refresh and paging go through the source (`ShellSource.call` routes an emergency number
// to this iPhone's own Phone app first); what came of each is one note (`ActionNotice`), shown by `ShellNoticeHost`.
// A call from the keypad waits for its sheet to go (`pendingCall`), so the call screen can appear. A call that fails once
// CallKit starts it, after its note was worked out, gets a note of its own (`PlacedCallWatch`, U9 review R3).
//
// Settings and the tour (U10): the Settings tab's navigation path (`settingsPath`, so the tour can bring Settings back
// to its first page), "Delete copies" and "Forget this phone" through the source with their own notes, and the guided
// tour (`TourProgress`): each step selects its tab and closes the keypad; Done or Skip marks the tour seen for the
// process (`tourSeen`, memory only: the shell stores nothing, review SEC-R2-2). Where each step's anchor is on screen is
// in `tourFrames`.
//
// NF-3 (owner decision D38): the shell's thread and Recents views tell what they show, and its sheets that they cover
// them (`readScreens`, `ShellReadScreens`), to the source: the live phone's read state follows them as it follows the
// development views; the sample phone's made-up store follows them by the same rule, in memory only, for as long as
// its source lives (`DemoShellSource.readScreen`; its views redraw through `DemoStoreChanges`).
//
// The sample phone (U11): its source is built in its own code (`DemoSourceAdapter`, Shell/Demo/), which names no live
// path. Its in-app sample call preview (`sampleCall`, from Settings) shows the made-up caller under the sample
// banner; it is refused while a live call is shown, and its buttons only say that no call was made. A live call that
// starts while it is open leaves the sample phone (`LiveCallRule`), and the preview with it.

import Foundation
import Observation
import SimCompanionCommands
import SimCompanionProtocol
import SimCompanionShell
import UIKit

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
    /// NF-3: the thread and Recents views on display and the sheets over them, told to the source.
    let readScreens: ShellReadScreens

    /// The live shell's setup; nil for the sample phone (and in a release build).
    private(set) var setup: SetupFlow?
    var selectedTab: ShellTab = .calls
    var keypadShown = false
    /// The pair step in a sheet, from the link banner's "Pair now" or "Pair again" once setup is over. Setup has its own
    /// pair step (`SetupEvent.pairTapped`), so the sheet never sits over it (U8 review R4).
    var pairSheetShown = false
    /// A call typed on the keypad, placed once the keypad sheet has gone: the call screen is a full-screen cover on the
    /// shell's root, which cannot appear while a sheet is up (U9).
    var pendingCall: PendingCall?
    /// The note after an action ("Copied", what the sample phone did not do, a refusal); nil when none (U9).
    private(set) var notice: ActionNotice?
    /// Bumped with every note, so the same note shown again gets its own time on screen.
    private(set) var noticeSerial = 0
    /// "Exit" on the sample banner of a sheet: the shell root switches to the live phone (U9).
    var sampleExitAsked = false
    /// The pages pushed on the Settings tab (U10).
    var settingsPath: [SettingsPage] = []
    /// The guided tour; nil when it is not shown (U10).
    private(set) var tour: TourProgress?
    /// The in-app sample call preview, shown over the sample phone's tabs; nil when it is not shown (U11).
    var sampleCall: ShownSampleCall?
    /// Where the tour's anchors are on screen (`View.tourAnchor`).
    let tourFrames = TourFrames()
    @ObservationIgnored private var noticeTimer: Task<Void, Never>?
    /// A call handed to the live phone whose failure, should it come once CallKit starts it, is still to be told (U9
    /// review R3).
    @ObservationIgnored private var placedCall = PlacedCallWatch()

    /// Seconds a note stays on screen.
    static let noticeShownFor: Duration = .seconds(4)

    private let readStatus: @MainActor () -> CompanionStatus?
    private let refreshLink: @MainActor () -> Void

    private init(mode: ShellMode, source: any ShellSource, phone: PhoneCenter?, pairing: (any ShellPairing)?,
                 readStatus: @escaping @MainActor () -> CompanionStatus?,
                 refreshLink: @escaping @MainActor () -> Void) {
        self.mode = mode
        self.source = source
        self.phone = phone
        self.pairing = pairing
        self.readScreens = ShellReadScreens(sink: source)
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
        let sample = DemoSourceAdapter.makeSource()
        return ShellModel(mode: .sample, source: sample, phone: phone, pairing: nil, readStatus: { nil }, refreshLink: {})
    }

    /// The sample banner, shown on every tab and sheet of the sample phone.
    var sampleBanner: SampleBanner? { DemoSourceAdapter.banner(source) }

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

    // MARK: Actions (U9)

    /// Shows [notice] (nil hides the one shown); VoiceOver hears it once, and it goes after `noticeShownFor`. The views
    /// only draw it (`ShellNoticeHost`), so a tab and a sheet showing it never announce it twice.
    func show(_ notice: ActionNotice?) {
        self.notice = notice
        noticeSerial &+= 1
        noticeTimer?.cancel()
        guard let notice else { return }
        UIAccessibility.post(notification: .announcement, argument: notice.text.localized)
        let serial = noticeSerial
        noticeTimer = Task { [weak self] in
            try? await Task.sleep(for: ShellModel.noticeShownFor)
            guard let self, !Task.isCancelled, self.noticeSerial == serial else { return }
            self.notice = nil
        }
    }

    /// Shows what came of [outcome]. Returns the `tel:` URL of an emergency number, which the view opens in this
    /// iPhone's own Phone app (iOS asks to confirm); the note stays whatever iOS does.
    @discardableResult
    func show(_ outcome: ShellActionOutcome) -> URL? {
        show(ActionNotice.of(outcome, lastIssue: source.lastIssue))
        if case .useOwnPhoneApp(let url, _) = outcome { return URL(string: url) }
        return nil
    }

    /// Calls [number] through the Android phone, or, for an emergency number, returns the URL for this iPhone's own
    /// Phone app (`ShellSource.call` routes it before any source sees it). A call the live phone took is watched until
    /// it becomes a call on the Android phone or fails (`liveCallChanged`).
    func call(_ number: String, sim: Data?) -> URL? {
        let earlierDial = liveCallProgress?.dial?.id
        let outcome = source.call(number, sim: sim)
        let url = show(outcome)
        placedCall.started(handedOver: outcome == .handedOver, now: liveCallProgress, earlierDial: earlierDial)
        return url
    }

    /// The live phone's call state, read in a view body (observation of `PhoneCenter`); nil for the sample phone, whose
    /// calls never reach it. The newest dial operation carries a refusal that comes back once the request is out (review
    /// R2-IOS-1). The command client is not observable and is not observed here on purpose (`version` changes with every
    /// sync page): its operation is read whenever the dial state changes, and the plan ends a refused dial in the same
    /// pass that stores the refusal, so the operation's issue is there when `dialingNumber` goes.
    var liveCallProgress: LiveCallProgress? {
        guard mode == .live, let phone else { return nil }
        let commands = phone.commands
        let dial = commands.order.last { commands.operations[$0]?.kind == .callDial }.map { id in
            DialOperationState(id: id, issue: commands.operations[id]?.phase.issue)
        }
        return LiveCallProgress(lastIssue: phone.lastIssue, dialing: phone.dialingNumber != nil,
                                callBound: phone.screenCall != nil, dial: dial)
    }

    /// The live phone's call state changed: a call from the shell that failed after it was handed over (the request
    /// sent once CallKit started the call) gets its note, once. The call screen has closed by then (U9 review R3).
    func liveCallChanged(_ now: LiveCallProgress?) {
        if let issue = placedCall.changed(now) { show(ActionNotice.issue(issue)) }
    }

    /// The keypad's call, once its sheet has gone.
    func placePendingCall() -> URL? {
        guard let pending = pendingCall else { return nil }
        pendingCall = nil
        return call(pending.number, sim: pending.sim)
    }

    /// Sends one text. True when it was handed to the Android phone (the draft goes); false keeps the draft (the sample
    /// phone, which sends nothing, included).
    func send(_ body: String, to address: String, sim: Data?) -> Bool {
        let outcome = source.perform(.sendText(to: address, body: body, sim: sim))
        show(outcome)
        return outcome == .handedOver
    }

    /// Pull to refresh and "Load older messages" (nothing on the sample phone). Their progress shows in the lists; an
    /// earlier refusal (`lastIssue`) is not shown again for them.
    func perform(_ action: ShellAction) {
        let outcome = source.perform(action)
        if outcome != .handedOver && outcome != .ignored { show(outcome) }
    }

    // MARK: Settings (U10)

    /// "Delete copies from this iPhone", once confirmed: "Copies deleted from this iPhone." when done, the reason when
    /// refused (a call, a request still on its way), or what the sample phone did not do.
    func deleteCopies() {
        let outcome = source.perform(.deleteCopies)
        if outcome == .handedOver {
            show(ActionNotice(text: .copiedDeleted, tone: .success, symbol: "checkmark.circle"))
        } else {
            show(outcome)
        }
    }

    /// "Forget this phone", once confirmed: the live phone forgets the pairing and what it copied
    /// (`LinkSessionModel.unpair()`); Settings goes back to its first page, where the link banner offers "Pair now".
    func forgetPhone() {
        let outcome = source.perform(.forgetPhone)
        if outcome == .handedOver {
            settingsPath.removeAll()
        } else {
            show(outcome)
        }
    }

    // MARK: Sample call preview (U11)

    /// Whether the live phone shows a call (`PhoneCenter.screenCall` or `dialingNumber`), in either mode; false in a
    /// release build, which has no live phone. Read in a view body (observation of `PhoneCenter`).
    var liveCallShown: Bool {
        guard let phone else { return false }
        return LiveCallRule.liveCallShown(screenCall: phone.screenCall != nil, dialing: phone.dialingNumber != nil)
    }

    /// "Show a sample call" (Settings, sample phone only): the preview, or the reason it is refused (a live call).
    func openSampleCall() {
        switch DemoSourceAdapter.callPreview(source, liveCallShown: liveCallShown) {
        case .show(let preview)?:
            keypadShown = false
            sampleCall = ShownSampleCall(preview: preview)
        case .refused(let reason)?:
            show(ShellActionOutcome.unavailable(reason))
        case nil:
            break
        }
    }

    /// A button of the sample call preview: nothing happens, and the note says so (through the sample phone).
    func tapSampleCall(_ control: DemoCallControl) {
        guard sampleCall != nil, let outcome = DemoSourceAdapter.tapCallPreview(source, control) else { return }
        show(outcome)
    }

    // MARK: Guided tour (U10)

    /// Whether the tour was finished or skipped once (Ready offers it until then; Help and Settings always do).
    /// Memory only, for the life of the process (review SEC-R2-2): the shell adds no stored data (standard UserDefaults
    /// is backed up), so after a relaunch Ready offers the tour again.
    static var tourSeen = false

    /// Starts the tour at its first step.
    func startTour() {
        tour = TourProgress()
        followTour()
    }

    /// Next, or Done on the last step.
    func advanceTour() {
        tour?.advance()
        followTour()
    }

    /// The previous step (VoiceOver's paged sheet pages back).
    func backTour() {
        tour?.back()
        followTour()
    }

    func skipTour() {
        tour?.skip()
        followTour()
    }

    /// Shows the step's tab (Settings at its first page) with nothing over it; marks it seen once the tour is over.
    private func followTour() {
        guard let step = tour?.step else {
            if tour != nil { tour = nil }
            Self.tourSeen = true
            return
        }
        keypadShown = false
        selectedTab = step.tab
        if step.tab == .settings && !settingsPath.isEmpty { settingsPath.removeAll() }
    }

    /// The presenters' context, with the iPhone's region for number formatting.
    var listContext: ListContext { source.listContext(region: ShellFormat.region) }

    /// The pairing state changed: setup follows it, and a pairing made in the pair sheet closes the sheet. While setup
    /// is shown the sheet stays closed: one pair step at a time, with one scan state (U8 review R4).
    func pairingChanged(_ state: PairingState) {
        setup?.pairingChanged(state)
        if state == .paired || setupStep != nil { pairSheetShown = false }
    }
}

/// A call typed on the keypad, waiting for the sheet to go.
struct PendingCall: Equatable {
    let number: String
    let sim: Data?
}
