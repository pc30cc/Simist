// Welcome (D17-UI-PLAN.md section 8): the two phones and the link between them; texts and calls go through the Android
// phone's SIM; the Android phone stays nearby and runs 2Tell; the phones link directly over Bluetooth; nothing
// goes through a server; "What works today" (`ReleaseFacts`, section 7); "Set up" and "Try the sample phone". A stored
// pairing skips setup (`SetupFlow`), so Welcome is shown only without one.

import SimCompanionShell
import SwiftUI

struct WelcomeView: View {
    let setUp: () -> Void
    let trySample: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ShellMetrics.cardGap) {
                LinkGraphic(linked: false)
                Text(shell: .welcomeLead)
                    .font(.shell(.title3, weight: .semibold))
                    .foregroundStyle(ShellTheme.textPrimary)
                ShellCard {
                    WelcomeFact(symbol: "simcard.fill", text: .welcomeFactNearby)
                    WelcomeFact(symbol: "point.3.connected.trianglepath.dotted", text: .welcomeFactBluetooth)
                    WelcomeFact(symbol: "icloud.slash", text: .welcomeFactNoServer)
                }
                WhatWorksCard()
                VStack(spacing: ShellMetrics.cardGap) {
                    PrimaryGradientButton(title: .actionSetUp, action: setUp)
                    SecondaryButton(title: .actionTrySample, action: trySample)
                }
                .padding(.top, ShellMetrics.grid * 2)
            }
            .padding(.horizontal, ShellMetrics.screenMargin)
            .padding(.top, ShellMetrics.grid * 2)
            .padding(.bottom, ShellMetrics.sectionGap)
        }
        .shellScreenBackground()
        .navigationTitle(Text(shell: .welcomeTitle))
    }
}

/// One fact about how the phones work together.
private struct WelcomeFact: View {
    let symbol: String
    let text: ShellKey

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: ShellMetrics.grid * 3) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(ShellTheme.accent)
                .frame(width: ShellMetrics.grid * 7)
                .accessibilityHidden(true)
            Text(shell: text)
                .font(.shell(.body))
                .foregroundStyle(ShellTheme.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// "What works today" (Welcome and Ready): the `ReleaseFacts` table, each with its pill and, for "Not yet" and calls,
/// its "for now" sentence. It changes only together with the gates.
struct WhatWorksCard: View {
    var body: some View {
        ShellCard {
            Text(shell: .whatWorksTitle)
                .font(.shellCardTitle)
                .foregroundStyle(ShellTheme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            ForEach(ReleaseFacts.today, id: \.item) { fact in
                WhatWorksRow(fact: fact)
            }
        }
    }
}

private struct WhatWorksRow: View {
    let fact: ReleaseFact

    var body: some View {
        VStack(alignment: .leading, spacing: ShellMetrics.grid * 1.5) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: ShellMetrics.grid * 2) {
                    title
                    Spacer(minLength: ShellMetrics.grid * 2)
                    pill
                }
                VStack(alignment: .leading, spacing: ShellMetrics.grid) {
                    title
                    pill
                }
            }
            if let note = fact.note {
                Text(shell: note)
                    .font(.shell(.subheadline))
                    .foregroundStyle(ShellTheme.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var title: some View {
        Text(shell: fact.title)
            .font(.shell(.body))
            .foregroundStyle(ShellTheme.textPrimary)
    }

    private var pill: some View {
        StatusPill(word: fact.status.pill, tone: fact.status.tone)
    }
}
