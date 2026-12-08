// The product shell's root (D17-UI-PLAN.md section 8, "Shell root"; debug-only development preview, owner decision
// D21). It replaces the development TabView at the app's root (`SimCompanionApp`), never overlays it, so at most one
// call presenter is mounted: the live shell's own `ShellCallPresenter`, bound to the live `PhoneCenter`. The sample
// phone mounts none: a live call leaves it for the live shell first (`LiveCallRule`, COPY-RULES.md section 6).
//
// The live shell starts with setup (U8, `SetupFlowView`) unless a pairing is stored; then the system TabView with Calls,
// Contacts, Messages and Settings, one NavigationStack per tab; the round keypad button at the trailing corner of Calls
// and Contacts; the sample banner on every tab and sheet of the sample phone; the link banner (`LinkBanner`) while the
// live link is not "Linked", whose "Pair now" and "Pair again" open the pair step in a sheet (setup uses its own pair
// step instead). A pairing just made plays the success haptic (`.sensoryFeedback`, which follows the system's haptics
// setting). Calls (Recents), Contacts, Messages and the keypad are the product views (U9) on the source's data; the
// Messages tab's badge is the unread count. Settings (U10, Shell/Settings/) has its own navigation path
// (`ShellModel.settingsPath`). The guided tour (U10, Shell/Tour/) draws over the tabs, or pages in a sheet while
// VoiceOver runs (`TourPresenter`); the keypad button and the link banner are its anchors here. The keypad's call is
// placed once its sheet has gone (`ShellModel.pendingCall`), so the call screen can appear; an emergency number opens
// this iPhone's own Phone app. The note after an action (`ShellNoticeHost`) shows over each tab and sheet. Nothing
// here writes a log line.
//
// The sample phone (U11): its source comes from its own code (`DemoSourceAdapter`, Shell/Demo/), which names no live
// path. Its banner is above the tabs (`ShellBars`) and at the top of every sheet (`sheetSampleBanner`: keypad,
// compose, the tour's paged sheet, the sample call preview); its actions only say what they did not do. Its in-app
// sample call preview (`SampleCallPresenter`, from Settings) is a full-screen picture with made-up data, never CallKit,
// a ringtone or the audio session, and is refused while a live call is shown.

import SimCompanionProtocol
import SimCompanionShell
import SwiftUI
import UIKit

struct ShellRootView: View {
    let mode: ShellMode
    /// Switches between the live Android phone and the sample phone (the root stays the shell).
    let switchMode: (ShellMode) -> Void
    /// Leaves the shell for the development screens (Settings, Developer, Development screens).
    let leave: () -> Void

    var body: some View {
        // A new mode is a new shell: its own model, tabs and sheets.
        ShellScreens(mode: mode, switchMode: switchMode, leave: leave)
            .id(mode)
            // Texts that set no font (toolbar buttons, message bodies) in Vazirmatn when the language is Persian.
            .shellDefaultFont()
    }
}

private struct ShellScreens: View {
    let mode: ShellMode
    let switchMode: (ShellMode) -> Void
    let leave: () -> Void
    @State private var model: ShellModel?

    var body: some View {
        Group {
            if let model {
                ShellContent(model: model, switchMode: switchMode, leave: leave)
            } else {
                ShellBackground()
            }
        }
        .onAppear {
            if model == nil { model = ShellModel.make(mode) }
        }
    }
}

/// Setup (live shell, until it is over) or the tabs, with what both share: the pair sheet, the live call presenter,
/// the sample phone giving way to a live call, the pairing and app-state observers, the status announcement and the
/// pairing success haptic (here, because the pair step itself goes as soon as the pairing is made).
private struct ShellContent: View {
    @Bindable var model: ShellModel
    let switchMode: (ShellMode) -> Void
    let leave: () -> Void
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if let step = model.setupStep {
                SetupFlowView(model: model, step: step, switchMode: switchMode, leave: leave)
            } else {
                ShellTabs(model: model, switchMode: switchMode, leave: leave)
            }
        }
        .sheet(isPresented: $model.pairSheetShown) {
            PairSheet(model: model)
                .shellReadCover(model.readScreens) // NF-3: the screens under it are not on display
        }
        // The call screen and its return banner in the live shell only; the sample phone gives way to a live call.
        .modifier(ShellCallPresenter(phone: model.mode == .live ? model.phone : nil))
        // A call from the shell that fails once CallKit starts it closes the call screen: its note says why (U9 review R3).
        .onChange(of: model.liveCallProgress) { _, now in
            model.liveCallChanged(now)
        }
        .modifier(LiveCallLeavesSample(phone: model.phone, mode: model.mode, switchMode: switchMode))
        // The in-app sample call preview, sample phone only (U11): a picture under the sample banner, never CallKit.
        .modifier(SampleCallPresenter(model: model))
        .modifier(StatusAnnouncer(status: model.status))
        // Setup follows the pairing (the pair step moves on once PAIRED); a pairing made in the pair sheet closes it.
        .onChange(of: model.pairingState, initial: true) { _, state in
            if let state { model.pairingChanged(state) }
        }
        // D17-UI-PLAN.md section 5, "Motion and haptics": a success haptic when a scanned code is confirmed.
        .sensoryFeedback(.success, trigger: model.pairingState, condition: { old, new in
            SetupFlow.pairingMade(from: old, to: new)
        })
        // The link status reduces by itself (`LiveLinkStatus`); Bluetooth access is read again here.
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { model.refreshStatus() }
        }
        // "Exit" on a sheet's sample banner (U9).
        .onChange(of: model.sampleExitAsked) { _, asked in
            if asked { switchMode(.live) }
        }
    }
}

private struct ShellTabs: View {
    @Bindable var model: ShellModel
    let switchMode: (ShellMode) -> Void
    let leave: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        let unread = ThreadListPresenter.unreadCount(model.source.store)
        TabView(selection: $model.selectedTab) {
            ForEach(ShellTab.allCases, id: \.self) { tab in
                ShellTabStack(tab: tab, model: model, switchMode: switchMode, leave: leave)
                    .modifier(ShellNoticeHost(model: model))
                    .tabItem {
                        Label {
                            Text(shell: tab.title)
                        } icon: {
                            Image(systemName: tab.symbol)
                        }
                    }
                    .badge(tab == .messages ? unread : 0)
                    .tag(tab)
            }
        }
        .modifier(ShellTabBarBehavior())
        .tint(ShellTheme.accent)
        .safeAreaInset(edge: .top, spacing: 0) {
            ShellBars(model: model, switchMode: switchMode, leave: leave)
        }
        // The keypad's call waits for the sheet to go: the call screen cannot appear over a sheet.
        .sheet(isPresented: $model.keypadShown, onDismiss: {
            if let url = model.placePendingCall() { openURL(url) }
        }) {
            ShellKeypadSheet(model: model)
                .shellReadCover(model.readScreens) // NF-3: Recents under it is not on display
        }
        .modifier(TourPresenter(model: model))
    }
}

/// One tab's navigation stack; Settings keeps its path in the model, so the tour can bring it back to its first page.
private struct ShellTabStack: View {
    let tab: ShellTab
    @Bindable var model: ShellModel
    let switchMode: (ShellMode) -> Void
    let leave: () -> Void

    var body: some View {
        if tab == .settings {
            NavigationStack(path: $model.settingsPath) {
                screen
            }
        } else {
            NavigationStack {
                screen
            }
        }
    }

    private var screen: some View {
        ShellTabScreen(tab: tab, model: model, switchMode: switchMode, leave: leave)
    }
}

/// One tab's root screen, with the round keypad button in Calls and Contacts.
private struct ShellTabScreen: View {
    let tab: ShellTab
    let model: ShellModel
    let switchMode: (ShellMode) -> Void
    let leave: () -> Void

    var body: some View {
        Group {
            switch tab {
            case .calls: ShellRecentsView(model: model)
            case .contacts: ShellContactsView(model: model)
            case .messages: ShellThreadListView(model: model)
            case .settings: SettingsView(model: model, switchMode: switchMode, leave: leave)
            }
        }
        .shellScreenBackground()
        .contentMargins(.bottom, tab.showsKeypadButton ? ShellMetrics.grid * 20 : 0, for: .scrollContent)
        .overlay(alignment: .bottomTrailing) {
            if tab.showsKeypadButton {
                FloatingKeypadButton { model.keypadShown = true }
                    .modifier(KeypadTourAnchor(tab: tab, frames: model.tourFrames))
                    .padding(.trailing, ShellMetrics.screenMargin)
                    .padding(.bottom, ShellMetrics.screenMargin)
            }
        }
    }
}

/// The tour points at the keypad button of Calls (the step shows Calls).
private struct KeypadTourAnchor: ViewModifier {
    let tab: ShellTab
    let frames: TourFrames

    @ViewBuilder func body(content: Content) -> some View {
        if tab == .calls {
            content.tourAnchor(.keypadButton, in: frames)
        } else {
            content
        }
    }
}

/// A live call leaves the sample phone (COPY-RULES.md section 6; D17-UI-PLAN.md section 4, rule 6; U7 review R4):
/// while the sample phone is open and the live phone shows a call (`PhoneCenter.screenCall` or `dialingNumber`), the
/// shell switches to the live phone, whose call presenter shows the call screen or its return banner. Nothing in the
/// live call changes; the sample phone only reads whether there is one.
private struct LiveCallLeavesSample: ViewModifier {
    let phone: PhoneCenter?
    let mode: ShellMode
    let switchMode: (ShellMode) -> Void

    func body(content: Content) -> some View {
        let shown = phone.map {
            LiveCallRule.liveCallShown(screenCall: $0.screenCall != nil, dialing: $0.dialingNumber != nil)
        } ?? false
        content
            .onChange(of: shown, initial: true) { _, shown in
                let next = LiveCallRule.mode(mode, liveCallShown: shown)
                if next != mode { switchMode(next) }
            }
    }
}

/// VoiceOver hears the link status's word when it changes (not when the shell opens: the banner is there to read).
private struct StatusAnnouncer: ViewModifier {
    let status: CompanionStatus?

    func body(content: Content) -> some View {
        content
            .onChange(of: status) { old, new in
                guard let old, let new, old != new else { return }
                UIAccessibility.post(notification: .announcement, argument: new.word.localized)
            }
    }
}

/// The pair step in a sheet, from "Pair now" or "Pair again". It closes by itself once the pairing is made
/// (`ShellModel.pairingChanged`), or with Close; closing it while a code is being confirmed does not cancel that attempt
/// (the banner then says "Pairing with your Android phone").
private struct PairSheet: View {
    let model: ShellModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            PairStepView(model: model, showsChip: false)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            dismiss()
                        } label: {
                            Text(shell: .actionClose)
                        }
                    }
                }
                // Every sheet of the shell carries the sample banner in the sample phone; this one only opens live.
                .sheetSampleBanner(model) { dismiss() }
        }
        .tint(ShellTheme.accent)
    }
}

/// The bars above every tab: the sample banner (sample phone) or the link banner (live link not "Linked").
private struct ShellBars: View {
    let model: ShellModel
    let switchMode: (ShellMode) -> Void
    let leave: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let banner = model.sampleBanner {
                SampleBannerView(banner: banner) { switchMode(.live) }
            }
            if let status = model.status, status.showsBanner {
                LinkBanner(status: status,
                           handlers: LinkStatusHandlers(pair: { model.pairSheetShown = true }, leave: leave),
                           readScreens: model.readScreens)
                    .tourAnchor(.linkBanner, in: model.tourFrames)
            }
        }
    }
}
