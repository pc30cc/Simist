// Ready (D17-UI-PLAN.md section 8): "You're set", the Android phone card, what you can use and "What works today",
// then Start. The card is built from the last `CommandClient.deviceStatus` only (`GatewayCard`): the link pill is
// "Linked" only when the command client is connected (`LinkBadge`), with "Using your saved pairing"; battery as a bucket
// with charging; the SIM list with signal bars and words; the Android phone's name, model and system version "Not shared
// by this version yet". No status yet is "Checking with your Android phone", never "no SIM card". Notification
// permission is asked here, once (`PhoneCenter.screenOpened()`; iOS shows its prompt only the first time).
// Start opens the tabs; "Take the tour" (U10) opens them with the guided tour, offered until the tour was seen once in
// this process (memory only; Settings and Help always offer it). The SIM and battery lines are shared with Settings (SIM cards, the Android phone
// card at the top of Settings).

import SimCompanionShell
import SwiftUI

struct ReadyView: View {
    let model: ShellModel
    let handlers: LinkStatusHandlers
    let start: () -> Void
    let takeTour: () -> Void

    var body: some View {
        let source = model.source
        ScrollView {
            VStack(alignment: .leading, spacing: ShellMetrics.cardGap) {
                LinkGraphic(linked: source.badge == .linked)
                if let status = model.status, status.showsBanner {
                    RecoveryView(status: status, handlers: handlers)
                }
                AndroidPhoneCard(source: source)
                ShellCard {
                    Text(shell: .readyFeatures)
                        .font(.shellCardTitle)
                        .foregroundStyle(ShellTheme.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(ShellFeature.readyList, id: \.self) { feature in
                        if let row = UnavailableRow(feature: feature, context: source.featureContext) {
                            row
                        }
                    }
                }
                WhatWorksCard()
                PrimaryGradientButton(title: .actionStart, action: start)
                    .padding(.top, ShellMetrics.grid * 2)
                if !ShellModel.tourSeen {
                    SecondaryButton(title: .actionTakeTour, action: takeTour)
                }
            }
            .padding(.horizontal, ShellMetrics.screenMargin)
            .padding(.top, ShellMetrics.grid * 2)
            .padding(.bottom, ShellMetrics.sectionGap)
        }
        .shellScreenBackground()
        .navigationTitle(Text(shell: .readyTitle))
        .task {
            if model.mode == .live { model.phone?.screenOpened() }
        }
    }
}

/// The Android phone card: link pill, battery, SIM cards, and the device details this version does not share.
struct AndroidPhoneCard: View {
    let source: any ShellSource

    var body: some View {
        let badge = source.badge
        ShellCard {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: ShellMetrics.grid * 2) {
                    title
                    Spacer(minLength: ShellMetrics.grid * 2)
                    StatusPill(word: badge.word, tone: badge.tone, symbol: badge.symbol)
                }
                VStack(alignment: .leading, spacing: ShellMetrics.grid) {
                    title
                    StatusPill(word: badge.word, tone: badge.tone, symbol: badge.symbol)
                }
            }
            if let detail = badge.detail {
                Text(shell: detail)
                    .font(.shell(.subheadline))
                    .foregroundStyle(ShellTheme.textSecondary)
            }
            switch source.card {
            case .checking:
                StatusPill(word: .pillChecking, tone: .info)
            case .reported(let report):
                // Not linked: the values are the last report, not now (review H2).
                if let note = source.card.lastReportedNote(badge: badge) {
                    Text(shell: note)
                        .font(.shell(.footnote))
                        .foregroundStyle(ShellTheme.textSecondary)
                }
                BatteryLine(report: report)
                Text(shell: .readySims)
                    .font(.shell(.subheadline, weight: .semibold))
                    .foregroundStyle(ShellTheme.textSecondary)
                    .accessibilityAddTraits(.isHeader)
                if let none = report.noSimText {
                    Text(shell: none)
                        .font(.shell(.body))
                        .foregroundStyle(ShellTheme.textPrimary)
                } else {
                    ForEach(Array(report.sims.enumerated()), id: \.offset) { _, sim in
                        SimLine(sim: sim)
                    }
                }
            }
            VStack(alignment: .leading, spacing: ShellMetrics.grid / 2) {
                Text(shell: .deviceDetails)
                    .font(.shell(.subheadline, weight: .semibold))
                    .foregroundStyle(ShellTheme.textSecondary)
                Text(shell: source.card.deviceDetails.word)
                    .font(.shell(.body))
                    .foregroundStyle(ShellTheme.textPrimary)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var title: some View {
        Text(shell: .readyAndroidPhone)
            .font(.shellCardTitle)
            .foregroundStyle(ShellTheme.textPrimary)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Battery bucket and charging, as a symbol and words (never a precise percent).
struct BatteryLine: View {
    let report: GatewayReport

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: ShellMetrics.grid / 2) {
                Text(shell: report.battery.word)
                    .foregroundStyle(ShellTheme.textPrimary)
                if let charging = report.charging.word {
                    Text(shell: charging)
                        .font(.shell(.subheadline))
                        .foregroundStyle(ShellTheme.textSecondary)
                }
            }
        } icon: {
            Image(systemName: report.battery.symbol)
                .foregroundStyle(ShellTheme.tone(report.battery.tone))
        }
        .font(.shell(.body))
        .accessibilityElement(children: .combine)
    }
}

/// One SIM: its name as the Android phone reports it, signal bars and word, service, roaming and the read-only defaults.
struct SimLine: View {
    let sim: SimCard

    var body: some View {
        VStack(alignment: .leading, spacing: ShellMetrics.grid) {
            Text(verbatim: name)
                .font(.shellRow)
                .foregroundStyle(ShellTheme.textPrimary)
            if let carrier = sim.carrier {
                Text(verbatim: carrier)
                    .font(.shell(.subheadline))
                    .foregroundStyle(ShellTheme.textSecondary)
            }
            Label {
                Text(shell: sim.signal.word)
            } icon: {
                if let fraction = sim.signal.fraction {
                    Image(systemName: "cellularbars", variableValue: fraction)
                } else {
                    Image(systemName: "questionmark.circle")
                }
            }
            .font(.shell(.subheadline))
            .foregroundStyle(ShellTheme.textSecondary)
            Text(shell: sim.service.word)
                .font(.shell(.subheadline))
                .foregroundStyle(ShellTheme.textSecondary)
            if sim.roaming {
                Text(shell: .simRoaming)
                    .font(.shell(.subheadline))
                    .foregroundStyle(ShellTheme.textSecondary)
            }
            if sim.defaultForCalls {
                Text(shell: .simDefaultForCalls)
                    .font(.shell(.subheadline))
                    .foregroundStyle(ShellTheme.textSecondary)
            }
            if sim.defaultForTexts {
                Text(shell: .simDefaultForTexts)
                    .font(.shell(.subheadline))
                    .foregroundStyle(ShellTheme.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, ShellMetrics.grid)
        .accessibilityElement(children: .combine)
    }

    /// The label, the carrier, or "SIM n".
    private var name: String {
        switch sim.name {
        case .label(let label): return label
        case .carrier(let carrier): return carrier
        case .numbered(let n): return ShellKey.simNumbered.localizedFormat(n)
        }
    }
}
