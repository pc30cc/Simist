// The product shell's root (D17-UI-PLAN.md section 8, "Shell root"; debug-only development preview, owner decision
// D21). It replaces the development TabView at the app's root (`SimCompanionApp`), never overlays it, so exactly one
// call presenter is mounted: the shell's own `ShellCallPresenter`, bound to the live `PhoneCenter`.
//
// The system TabView with Calls, Contacts, Messages and Settings, one NavigationStack per tab; the round keypad button
// at the trailing corner of Calls and Contacts; the sample banner on every tab and sheet of the sample phone; a link
// bar while the live link is not "Linked". Tab content arrives in later steps (setup U8, Calls and the keypad U9,
// Contacts, Messages and Settings U10, the sample phone and the tour U11): until then each tab shows what it will show
// and whether that is available, from `ShellFeature`, plus a plain note that the screen is not in the preview yet.
// Nothing here writes a log line.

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
                ShellTabs(model: model, switchMode: switchMode, leave: leave)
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

private struct ShellTabs: View {
    @Bindable var model: ShellModel
    let switchMode: (ShellMode) -> Void
    let leave: () -> Void
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let inputs = model.linkInputs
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
            ShellBars(model: model, switchMode: switchMode)
        }
        .sheet(isPresented: $model.keypadShown) {
            KeypadSheet(model: model, switchMode: switchMode)
        }
        .modifier(ShellCallPresenter(phone: model.phone))
        .onChange(of: inputs, initial: true) { _, new in
            model.reduce(new)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.refreshStatus() }
        }
        .task(id: model.nextStatusChangeMs) { [model] in
            await model.waitForScheduledChange()
        }
    }
}

/// The bars above every tab: the sample banner (sample phone) or the link bar (live link not "Linked").
private struct ShellBars: View {
    let model: ShellModel
    let switchMode: (ShellMode) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let banner = model.sampleBanner {
                SampleBannerView(banner: banner) { switchMode(.live) }
            }
            if let status = model.status, status.showsBanner {
                LinkStatusBar(status: status)
            }
        }
    }
}

/// The live link's status when it is not "Linked": its symbol, word and one sentence; "Open Settings" when Bluetooth is
/// not allowed. Pairing from the shell comes with the setup flow (U8): until then the bar names the state only.
private struct LinkStatusBar: View {
    let status: CompanionStatus
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(alignment: .center, spacing: ShellMetrics.grid * 3) {
            Image(systemName: status.symbol)
                .font(.headline)
                .foregroundStyle(ShellTheme.tone(status.tone))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: ShellMetrics.grid / 2) {
                Text(shell: status.word)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ShellTheme.textPrimary)
                if let detail = status.detail {
                    Text(shell: detail)
                        .font(.footnote)
                        .foregroundStyle(ShellTheme.textSecondary)
                }
                ForEach(status.tips, id: \.self) { tip in
                    Label {
                        Text(shell: tip)
                    } icon: {
                        Image(systemName: "checkmark.circle")
                    }
                    .font(.footnote)
                    .foregroundStyle(ShellTheme.textSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if status.action == .openSettings, let url = URL(string: UIApplication.openSettingsURLString) {
                Button {
                    openURL(url)
                } label: {
                    Text(shell: RecoveryAction.openSettings.label)
                        .font(.footnote.weight(.semibold))
                        .frame(minHeight: ShellMetrics.touchMin)
                }
                .buttonStyle(.plain)
                .foregroundStyle(ShellTheme.accent)
            }
        }
        .padding(.horizontal, ShellMetrics.screenMargin)
        .padding(.vertical, ShellMetrics.grid * 2)
        .background(ShellTheme.cardSolid)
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
