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
// setting). Tab content arrives in later steps (Calls and the keypad U9, Contacts, Messages and Settings U10, the
// sample phone and the tour U11): until then each tab shows what it will show and whether that is available, from
// `ShellFeature`, plus a plain note that the screen is not in the preview yet. Nothing here writes a log line.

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
        .preferredColorScheme(.dark)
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
        }
        // The call screen and its return banner in the live shell only; the sample phone gives way to a live call.
        .modifier(ShellCallPresenter(phone: model.mode == .live ? model.phone : nil))
        .modifier(LiveCallLeavesSample(phone: model.phone, mode: model.mode, switchMode: switchMode))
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
    }
}

private struct ShellTabs: View {
    @Bindable var model: ShellModel
    let switchMode: (ShellMode) -> Void
    let leave: () -> Void

    var body: some View {
        TabView(selection: $model.selectedTab) {
            ForEach(ShellTab.allCases, id: \.self) { tab in
                NavigationStack {
                    ShellTabPage(tab: tab, model: model, switchMode: switchMode, leave: leave)
                        .modifier(ShellNavigationChrome())
                }
                .tabItem {
                    Label {
                        Text(shell: tab.title)
                    } icon: {
                        Image(systemName: tab.symbol)
                    }
                }
                .tag(tab)
            }
        }
        .modifier(ShellTabBarBehavior())
        .tint(ShellTheme.accent)
        .safeAreaInset(edge: .top, spacing: 0) {
            ShellBars(model: model, switchMode: switchMode, leave: leave)
        }
        .sheet(isPresented: $model.keypadShown) {
            KeypadSheet(model: model, switchMode: switchMode)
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
                .modifier(ShellNavigationChrome())
        }
        .preferredColorScheme(.dark)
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
                           handlers: LinkStatusHandlers(pair: { model.pairSheetShown = true }, leave: leave))
            }
        }
    }
}

/// One tab until its screens arrive: what the tab will show and whether it is available now.
private struct ShellTabPage: View {
    let tab: ShellTab
    let model: ShellModel
    let switchMode: (ShellMode) -> Void
    let leave: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ShellMetrics.cardGap) {
                if tab == .settings {
                    SettingsPreview(model: model, switchMode: switchMode, leave: leave)
                } else {
                    FeatureCard(features: Self.features(tab), context: model.source.featureContext)
                    NotBuiltNote()
                }
            }
            .padding(.horizontal, ShellMetrics.screenMargin)
            .padding(.top, ShellMetrics.grid * 2)
            .padding(.bottom, ShellMetrics.sectionGap + (tab.showsKeypadButton ? ShellMetrics.grid * 20 : 0))
        }
        .shellScreenBackground()
        .navigationTitle(Text(shell: tab.title))
        .overlay(alignment: .bottomTrailing) {
            if tab.showsKeypadButton {
                FloatingKeypadButton { model.keypadShown = true }
                    .padding(.trailing, ShellMetrics.screenMargin)
                    .padding(.bottom, ShellMetrics.screenMargin)
            }
        }
    }

    /// The features each tab is about, in the order its screens will show them.
    static func features(_ tab: ShellTab) -> [ShellFeature] {
        switch tab {
        case .calls: return [.callHistory, .placeCalls, .answerAndEndCalls, .callAudioOnIPhone]
        case .contacts: return [.contacts]
        case .messages: return [.readMessages, .sendTexts]
        case .settings: return ShellFeature.settingsNotYet
        }
    }
}

/// The features of a tab with their pills and reasons.
private struct FeatureCard: View {
    let features: [ShellFeature]
    let context: FeatureContext

    var body: some View {
        ShellCard {
            ForEach(features, id: \.self) { feature in
                if let row = UnavailableRow(feature: feature, context: context) {
                    row
                }
            }
        }
    }
}

/// "This part of the new design isn't in the preview yet."
private struct NotBuiltNote: View {
    var body: some View {
        Label {
            Text(shell: .previewNotBuilt)
        } icon: {
            Image(systemName: "hammer")
        }
        .font(.footnote)
        .foregroundStyle(ShellTheme.textTertiary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Settings until its screens arrive (U10): the sample phone, the three "Not yet" rows and, in debug builds, the way
/// back to the development screens.
private struct SettingsPreview: View {
    let model: ShellModel
    let switchMode: (ShellMode) -> Void
    let leave: () -> Void

    var body: some View {
        if model.mode == .live {
            ShellCard {
                SettingsRow(symbol: "theatermasks.fill", tile: ShellTokens.Tile.privacy, title: .actionTrySample, detail: nil) {
                    switchMode(.sample)
                }
            }
        }
        FeatureCard(features: ShellFeature.settingsNotYet, context: model.source.featureContext)
        #if DEBUG
        Text(shell: .developerTitle)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(ShellTheme.textSecondary)
            .padding(.top, ShellMetrics.grid * 3)
            .accessibilityAddTraits(.isHeader)
        ShellCard {
            SettingsRow(symbol: "hammer.fill", tile: ShellTokens.Tile.settings, title: .developerScreens,
                        detail: .developerScreensDetail, action: leave)
        }
        #endif
        NotBuiltNote()
    }
}

/// A tappable row: icon tile, title, optional detail, `chevron.forward` (which mirrors by itself).
private struct SettingsRow: View {
    let symbol: String
    let tile: ShellColor
    let title: ShellKey
    let detail: ShellKey?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: ShellMetrics.grid * 3) {
                IconTile(symbol: symbol, color: tile)
                VStack(alignment: .leading, spacing: ShellMetrics.grid / 2) {
                    Text(shell: title)
                        .font(.shellRow)
                        .foregroundStyle(ShellTheme.textPrimary)
                    if let detail {
                        Text(shell: detail)
                            .font(.subheadline)
                            .foregroundStyle(ShellTheme.textSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(ShellTheme.textTertiary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: ShellMetrics.rowMin)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The keypad sheet until the keypad arrives (U9): whether placing calls is available, the permanent call note and the
/// not-built note. The sample banner stays on the sheet in the sample phone.
private struct KeypadSheet: View {
    let model: ShellModel
    let switchMode: (ShellMode) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: ShellMetrics.cardGap) {
                    FeatureCard(features: [.placeCalls, .callAudioOnIPhone], context: model.source.featureContext)
                    Label {
                        Text(shell: .whatWorksCallsNote)
                    } icon: {
                        Image(systemName: "phone.connection")
                    }
                    .font(.footnote)
                    .foregroundStyle(ShellTheme.textSecondary)
                    NotBuiltNote()
                }
                .padding(.horizontal, ShellMetrics.screenMargin)
                .padding(.vertical, ShellMetrics.grid * 2)
            }
            .shellScreenBackground()
            .navigationTitle(Text(shell: .keypadOpen))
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
            .modifier(ShellNavigationChrome())
            .safeAreaInset(edge: .top, spacing: 0) {
                if let banner = model.sampleBanner {
                    SampleBannerView(banner: banner) {
                        dismiss()
                        switchMode(.live)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(ShellTheme.accent)
    }
}
