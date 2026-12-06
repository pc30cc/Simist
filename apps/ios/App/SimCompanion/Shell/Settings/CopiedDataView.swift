// "Copied data" (D17-UI-PLAN.md section 8, Settings; COPY-RULES.md section 5; step U10): what this iPhone holds now,
// copied from the Android phone (messages, call history, contacts, each with its count while it is shared, else its
// pill and reason), where the copies live (only in this app's memory; message notifications stay after the app
// closes), and "Delete copies from this iPhone".
//
// The delete asks first (a destructive confirmation dialog). It is refused, with the reason shown here and in the note
// after the tap, during a call and while a message or call is still being sent (`DeleteCopies`, through the source's
// `deleteCopies`): it would forget what is under way. Once deleted, the copies come back at the next link or with pull
// to refresh. The sample phone deletes nothing and says so.

import SimCompanionShell
import SwiftUI

struct CopiedDataView: View {
    let model: ShellModel
    @State private var deleteAsked = false

    var body: some View {
        let source = model.source
        let context = source.featureContext
        ScrollView {
            VStack(alignment: .leading, spacing: ShellMetrics.cardGap) {
                Text(shell: .copiedLead)
                    .font(.subheadline)
                    .foregroundStyle(ShellTheme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ShellCard {
                    ForEach(ShellFeature.shareStep, id: \.self) { feature in
                        CopiedRow(feature: feature, context: context, count: ShareStepView.count(feature, source.store))
                    }
                }
                ShellCard {
                    Label {
                        Text(shell: .copiedNote)
                    } icon: {
                        Image(systemName: "memorychip")
                    }
                    .font(.subheadline)
                    .foregroundStyle(ShellTheme.textSecondary)
                }
                VStack(alignment: .leading, spacing: ShellMetrics.grid * 2) {
                    SecondaryButton(title: .copiedDelete, role: .destructive) {
                        if case .refused = source.deleteCopies {
                            model.deleteCopies() // shows the reason
                        } else {
                            deleteAsked = true
                        }
                    }
                    if let reason = source.deleteCopies.reason {
                        ShellReasonLine(reason: reason)
                    }
                }
            }
            .padding(.horizontal, ShellMetrics.screenMargin)
            .padding(.top, ShellMetrics.grid * 2)
            .padding(.bottom, ShellMetrics.sectionGap)
        }
        .navigationTitle(Text(shell: SettingsPage.copiedData.title))
        .refreshable { model.perform(.refresh) }
        .confirmationDialog(Text(shell: .copiedDeleteTitle), isPresented: $deleteAsked, titleVisibility: .visible) {
            Button(role: .destructive) {
                model.deleteCopies()
            } label: {
                Text(shell: .copiedDeleteConfirm)
            }
            Button(role: .cancel) {
            } label: {
                Text(shell: .forgetKeep)
            }
        } message: {
            Text(shell: .copiedDeleteMessage)
        }
    }
}

/// One kind of copy: its pill ("In testing", "Sample"), then its count while it is shared, or its reason.
private struct CopiedRow: View {
    let feature: ShellFeature
    let context: FeatureContext
    let count: String?

    var body: some View {
        if let row = UnavailableRow(feature: feature, context: context) {
            VStack(alignment: .leading, spacing: ShellMetrics.grid) {
                row
                if feature.availability(context).showsData, let count {
                    Text(verbatim: count)
                        .font(.subheadline)
                        .foregroundStyle(ShellTheme.textSecondary)
                }
            }
        }
    }
}
