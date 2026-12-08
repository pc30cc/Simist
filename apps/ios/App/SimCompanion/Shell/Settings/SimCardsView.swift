// "SIM cards" (D17-UI-PLAN.md section 8, Settings; step U10): the SIM cards as the Android phone's last status reports
// them (`GatewayCard`): name or "SIM n", carrier, signal bars and word, service, roaming, and which one is the default
// for calls and for texts. Read only: SIM cards and their defaults are set on the Android phone (the lead says so).
// Before the first status it says "Checking with your Android phone", never "no SIM card"; while not linked, "Last
// reported by your Android phone" above the cards (signal and service may be old; review H2).

import SimCompanionShell
import SwiftUI

struct SimCardsView: View {
    let model: ShellModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ShellMetrics.cardGap) {
                Text(shell: .simsLead)
                    .font(.shell(.subheadline))
                    .foregroundStyle(ShellTheme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ShellCard {
                    switch model.source.card {
                    case .checking:
                        StatusPill(word: .pillChecking, tone: .info)
                    case .reported(let report):
                        if let note = model.source.card.lastReportedNote(badge: model.source.badge) {
                            Text(shell: note)
                                .font(.shell(.footnote))
                                .foregroundStyle(ShellTheme.textSecondary)
                        }
                        if let none = report.noSimText {
                            Text(shell: none)
                                .font(.shell(.body))
                                .foregroundStyle(ShellTheme.textPrimary)
                        } else {
                            ForEach(Array(report.sims.enumerated()), id: \.offset) { index, sim in
                                if index > 0 { Divider() }
                                SimLine(sim: sim)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, ShellMetrics.screenMargin)
            .padding(.top, ShellMetrics.grid * 2)
            .padding(.bottom, ShellMetrics.sectionGap)
        }
        .navigationTitle(Text(shell: SettingsPage.simCards.title))
        .refreshable { model.perform(.refresh) }
    }
}
