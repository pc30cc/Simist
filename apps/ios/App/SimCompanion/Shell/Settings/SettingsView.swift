// Settings of the iPhone shell (D17-UI-PLAN.md section 8, "Settings"; step U10). The first page of the Settings tab:
// the Android phone card at the top (the two phones and the link, link pill, battery, carriers; opens "Your Android
// phone"), then the rows in the order `SettingsPage.rows` gives: SIM cards, Copied data, General, the sample phone
// (live shell only) or "Show a sample call" (sample phone only: the in-app sample call preview, U11), Guided tour,
// Help, About; then the three features that are "Not yet" with their reasons (`ShellFeature.settingsNotYet`), and in
// debug builds the Developer section (`DeveloperSection`). Left-out features have no row.
//
// The pages are pushed on the tab's own navigation path (`ShellModel.settingsPath`), so the tour can bring Settings
// back to this page; each page is its own file in this folder (About is in HelpView.swift). The Android phone card,
// Copied data and Help are tour anchors; the step's anchor is scrolled into view.

import SimCompanionShell
import SwiftUI

struct SettingsView: View {
    let model: ShellModel
    let switchMode: (ShellMode) -> Void
    let leave: () -> Void

    var body: some View {
        let rows = SettingsPage.rows(sample: model.mode == .sample, debug: Self.debugBuild)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: ShellMetrics.cardGap) {
                    Button {
                        model.settingsPath.append(.androidPhone)
                    } label: {
                        AndroidPhoneSummary(source: model.source)
                    }
                    .buttonStyle(.plain)
                    .tourAnchor(.androidPhoneCard, in: model.tourFrames)
                    ShellCard {
                        ForEach(rows.filter { $0 != .developer }, id: \.self) { page in
                            row(page)
                        }
                    }
                    NotYetCard(context: model.source.featureContext)
                    #if DEBUG
                    if rows.contains(.developer) {
                        DeveloperSection(leave: leave)
                    }
                    #endif
                }
                .padding(.horizontal, ShellMetrics.screenMargin)
                .padding(.top, ShellMetrics.grid * 2)
                .padding(.bottom, ShellMetrics.sectionGap)
            }
            .onChange(of: model.tour?.step?.anchor, initial: true) { _, anchor in
                guard let anchor, anchor == .androidPhoneCard || anchor == .copiedData || anchor == .help else { return }
                proxy.scrollTo(anchor, anchor: .center)
            }
        }
        .navigationTitle(Text(shell: ShellTab.settings.title))
        .navigationDestination(for: SettingsPage.self) { page in
            SettingsDestination(page: page, model: model, leave: leave)
                .shellScreenBackground()
                .navigationBarTitleDisplayMode(.inline)
        }
    }

    @ViewBuilder
    private func row(_ page: SettingsPage) -> some View {
        let settingsRow = SettingsRow(symbol: page.symbol, tile: page.tile, title: page.title, detail: page.detail) {
            open(page)
        }
        switch page {
        case .copiedData: settingsRow.tourAnchor(.copiedData, in: model.tourFrames)
        case .help: settingsRow.tourAnchor(.help, in: model.tourFrames)
        default: settingsRow
        }
    }

    private func open(_ page: SettingsPage) {
        if page.opensPage {
            model.settingsPath.append(page)
            return
        }
        switch page {
        case .samplePhone: switchMode(.sample)
        case .sampleCall: model.openSampleCall()
        case .tour: model.startTour()
        case .developer: leave()
        default: break
        }
    }

    /// Whether this is a debug build (only it has the development screens).
    static var debugBuild: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }
}

/// The page pushed for [page].
private struct SettingsDestination: View {
    let page: SettingsPage
    let model: ShellModel
    let leave: () -> Void

    var body: some View {
        switch page {
        case .androidPhone: AndroidPhoneView(model: model)
        case .simCards: SimCardsView(model: model)
        case .copiedData: CopiedDataView(model: model)
        case .general:
            GeneralView(context: model.source.featureContext, names: model.mode == .live ? model.phone?.contactNames : nil)
        case .help: HelpView(model: model, leave: leave)
        case .about: AboutView(model: model)
        case .licences: LicencesView()
        case .samplePhone, .sampleCall, .tour, .developer: EmptyView() // actions, never pushed
        }
    }
}

/// The Android phone card at the top of Settings: the two phones and the link (`LinkGraphic`, moving only while
/// "Linked"), title, link pill, battery and the SIM cards' carriers (or "no SIM card"), with the way into its page.
private struct AndroidPhoneSummary: View {
    let source: any ShellSource

    var body: some View {
        let badge = source.badge
        ShellCard {
            LinkGraphic(linked: badge == .linked)
            HStack(alignment: .center, spacing: ShellMetrics.grid * 3) {
                VStack(alignment: .leading, spacing: ShellMetrics.grid * 1.5) {
                    Text(shell: SettingsPage.androidPhone.title)
                        .font(.shellCardTitle)
                        .foregroundStyle(ShellTheme.textPrimary)
                    StatusPill(word: badge.word, tone: badge.tone, symbol: badge.symbol)
                    switch source.card {
                    case .checking:
                        Text(shell: .pillChecking)
                            .font(.shell(.subheadline))
                            .foregroundStyle(ShellTheme.textSecondary)
                    case .reported(let report):
                        // Not linked: the values are the last report, not now (review H2).
                        if let note = source.card.lastReportedNote(badge: badge) {
                            Text(shell: note)
                                .font(.shell(.footnote))
                                .foregroundStyle(ShellTheme.textSecondary)
                        }
                        BatteryLine(report: report)
                        if let none = report.noSimText {
                            Text(shell: none)
                                .font(.shell(.subheadline))
                                .foregroundStyle(ShellTheme.textSecondary)
                        } else {
                            ForEach(Array(report.carriers.enumerated()), id: \.offset) { _, carrier in
                                Label {
                                    Text(verbatim: carrier)
                                } icon: {
                                    Image(systemName: "simcard")
                                }
                                .font(.shell(.subheadline))
                                .foregroundStyle(ShellTheme.textSecondary)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(ShellTheme.textTertiary)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// "Not available yet": call audio on this iPhone, choosing what to copy and private message previews, each with its
/// reason.
private struct NotYetCard: View {
    let context: FeatureContext

    var body: some View {
        ShellCard {
            Text(shell: .settingsNotYet)
                .font(.shellCardTitle)
                .foregroundStyle(ShellTheme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            ForEach(ShellFeature.settingsNotYet, id: \.self) { feature in
                if let row = UnavailableRow(feature: feature, context: context) {
                    row
                }
            }
        }
    }
}

/// A tappable row: icon tile, title, optional detail, `chevron.forward` (which mirrors by itself).
struct SettingsRow: View {
    let symbol: String
    let tile: ShellColor
    let title: ShellKey
    let detail: ShellKey?
    var role: ButtonRole? = nil
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            HStack(spacing: ShellMetrics.grid * 3) {
                IconTile(symbol: symbol, color: tile)
                VStack(alignment: .leading, spacing: ShellMetrics.grid / 2) {
                    Text(shell: title)
                        .font(.shellRow)
                        .foregroundStyle(role == .destructive ? ShellTheme.tone(.danger) : ShellTheme.textPrimary)
                    if let detail {
                        Text(shell: detail)
                            .font(.shell(.subheadline))
                            .foregroundStyle(ShellTheme.textSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if role != .destructive {
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(ShellTheme.textTertiary)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: ShellMetrics.rowMin)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
