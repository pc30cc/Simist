// "Help" and "About" (D17-UI-PLAN.md section 8, Settings; step U10).
//
// Help: the connection check (`ConnectionCheck`): the link status with its sentence and, for "Can't reach your Android
// phone", its checklist; the last round trip, only while "Linked"; what your Android phone shares, each feature with
// its pill and reason; and one next step: the status's own action (Open Settings, Pair now, Pair again), the
// development screens for a link stopped on this iPhone (debug builds), or one sentence. Then the last request's
// refusal or failure in the shell's words (never the core's English text), tips for what does not work, "Take the
// tour again" and the legal notices. Everything shown is what this app observes; nothing is guessed.
//
// About: the app's name, version and build as this build carries them, "What works today" (`ReleaseFacts`, the table
// Welcome shows), and the legal notices.

import SimCompanionShell
import SwiftUI

struct HelpView: View {
    let model: ShellModel
    let leave: () -> Void

    var body: some View {
        let source = model.source
        let check = ConnectionCheck.of(status: model.status, badge: source.badge, context: source.featureContext,
                                       roundTripMs: source.roundTripMs)
        ScrollView {
            VStack(alignment: .leading, spacing: ShellMetrics.cardGap) {
                ConnectionCheckCard(check: check,
                                    handlers: LinkStatusHandlers(pair: { model.pairSheetShown = true }, leave: leave))
                if let issue = source.lastIssue {
                    ShellCard {
                        Text(shell: .helpLastProblem)
                            .font(.shellCardTitle)
                            .foregroundStyle(ShellTheme.textPrimary)
                            .accessibilityAddTraits(.isHeader)
                        Label {
                            Text(shell: IssueKeys.key(issue))
                        } icon: {
                            Image(systemName: "exclamationmark.circle")
                                .foregroundStyle(ShellTheme.tone(.danger))
                        }
                        .font(.shell(.subheadline))
                        .foregroundStyle(ShellTheme.textSecondary)
                    }
                }
                HelpTipsCard()
                ShellCard {
                    SettingsRow(symbol: SettingsPage.tour.symbol, tile: SettingsPage.tour.tile, title: .helpTourAgain,
                                detail: nil) {
                        model.startTour()
                    }
                    SettingsRow(symbol: SettingsPage.licences.symbol, tile: SettingsPage.licences.tile,
                                title: SettingsPage.licences.title, detail: nil) {
                        model.settingsPath.append(.licences)
                    }
                }
            }
            .padding(.horizontal, ShellMetrics.screenMargin)
            .padding(.top, ShellMetrics.grid * 2)
            .padding(.bottom, ShellMetrics.sectionGap)
        }
        .navigationTitle(Text(shell: SettingsPage.help.title))
        .refreshable { model.perform(.refresh) }
    }
}

/// The connection check: status, round trip, shares, next step.
private struct ConnectionCheckCard: View {
    let check: ConnectionCheck
    let handlers: LinkStatusHandlers

    var body: some View {
        ShellCard {
            Text(shell: .helpCheckTitle)
                .font(.shellCardTitle)
                .foregroundStyle(ShellTheme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            if let status = check.status {
                StatusLines(status: status)
            } else {
                StatusPill(word: check.badge.word, tone: check.badge.tone, symbol: check.badge.symbol)
            }
            if let ms = check.roundTripMs {
                HStack(alignment: .firstTextBaseline, spacing: ShellMetrics.grid * 2) {
                    Text(shell: .helpCheckRoundTrip)
                        .foregroundStyle(ShellTheme.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(Measurement(value: Double(ms), unit: UnitDuration.milliseconds),
                         format: .measurement(width: .abbreviated))
                        .monospacedDigit()
                        .foregroundStyle(ShellTheme.textPrimary)
                }
                .font(.shell(.subheadline))
                .accessibilityElement(children: .combine)
            }
            Divider()
            Text(shell: .shareTitle)
                .font(.shell(.subheadline, weight: .semibold))
                .foregroundStyle(ShellTheme.textSecondary)
                .accessibilityAddTraits(.isHeader)
            ForEach(check.features, id: \.feature) { line in
                if let title = line.feature.title, line.availability != .leftOut {
                    UnavailableRow(title: title, availability: line.availability,
                                   reason: line.feature.reason(line.availability))
                }
            }
            Divider()
            Text(shell: .helpCheckNext)
                .font(.shell(.subheadline, weight: .semibold))
                .foregroundStyle(ShellTheme.textSecondary)
                .accessibilityAddTraits(.isHeader)
            NextStep(check: check, handlers: handlers)
        }
    }
}

/// The status's symbol, word, sentence and checklist.
private struct StatusLines: View {
    let status: CompanionStatus

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: ShellMetrics.grid * 3) {
            Image(systemName: status.symbol)
                .font(.headline)
                .foregroundStyle(ShellTheme.tone(status.tone))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: ShellMetrics.grid * 1.5) {
                Text(shell: status.word)
                    .font(.shellRow)
                    .foregroundStyle(ShellTheme.textPrimary)
                if let detail = status.detail {
                    Text(shell: detail)
                        .font(.shell(.subheadline))
                        .foregroundStyle(ShellTheme.textSecondary)
                }
                ForEach(status.tips, id: \.self) { tip in
                    Label {
                        Text(shell: tip)
                    } icon: {
                        Image(systemName: "checkmark.circle")
                    }
                    .font(.shell(.subheadline))
                    .foregroundStyle(ShellTheme.textSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The one next step: a sentence, or the status's own action (with the note that goes with it).
private struct NextStep: View {
    let check: ConnectionCheck
    let handlers: LinkStatusHandlers
    @Environment(\.openURL) private var openURL

    var body: some View {
        switch check.next {
        case .note(let note):
            Text(shell: note)
                .font(.shell(.body))
                .foregroundStyle(ShellTheme.textPrimary)
        case .developmentScreens(let note):
            Text(shell: note)
                .font(.shell(.body))
                .foregroundStyle(ShellTheme.textPrimary)
            actionButton
        case .action:
            actionButton
        }
    }

    @ViewBuilder private var actionButton: some View {
        if let status = check.status, let action = LinkStatusAction.of(status) {
            SecondaryButton(title: action.label) {
                action.run(handlers, openURL: openURL)
            }
        }
    }
}

/// "If something doesn't work": three tips.
private struct HelpTipsCard: View {
    var body: some View {
        ShellCard {
            Text(shell: .helpTipsTitle)
                .font(.shellCardTitle)
                .foregroundStyle(ShellTheme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            ForEach([ShellKey.helpTipNotShared, .helpTipPairing, .pairHelpNearby], id: \.self) { tip in
                Label {
                    Text(shell: tip)
                } icon: {
                    Image(systemName: "lightbulb")
                }
                .font(.shell(.subheadline))
                .foregroundStyle(ShellTheme.textSecondary)
            }
        }
    }
}

/// About: name, version, build, what works today and the licences.
struct AboutView: View {
    let model: ShellModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ShellMetrics.cardGap) {
                ShellCard {
                    Text(shell: .appName)
                        .font(.shellCardTitle)
                        .foregroundStyle(ShellTheme.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                    AboutLine(title: .aboutVersion, value: Self.infoValue("CFBundleShortVersionString"))
                    AboutLine(title: .aboutBuild, value: Self.infoValue("CFBundleVersion"))
                    if SettingsView.debugBuild {
                        StatusPill(word: .developerBuild, tone: .info, symbol: "hammer")
                    }
                }
                WhatWorksCard()
                ShellCard {
                    SettingsRow(symbol: SettingsPage.licences.symbol, tile: SettingsPage.licences.tile,
                                title: SettingsPage.licences.title, detail: nil) {
                        model.settingsPath.append(.licences)
                    }
                }
            }
            .padding(.horizontal, ShellMetrics.screenMargin)
            .padding(.top, ShellMetrics.grid * 2)
            .padding(.bottom, ShellMetrics.sectionGap)
        }
        .navigationTitle(Text(shell: SettingsPage.about.title))
    }

    /// A value of this build's Info.plist ("–" when missing).
    private static func infoValue(_ key: String) -> String {
        (Bundle.main.object(forInfoDictionaryKey: key) as? String) ?? "–"
    }
}

/// "Version   1.0" with the value left to right (a version or build number is never mirrored).
private struct AboutLine: View {
    let title: ShellKey
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: ShellMetrics.grid * 2) {
            Text(shell: title)
                .foregroundStyle(ShellTheme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: value)
                .monospacedDigit()
                .foregroundStyle(ShellTheme.textPrimary)
                .environment(\.layoutDirection, .leftToRight)
        }
        .font(.shell(.body))
        .accessibilityElement(children: .combine)
    }
}
