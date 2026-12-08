// "Setup 2 of 2: What your Android phone shares" (D17-UI-PLAN.md section 8). One row each for messages, call history
// and contacts (`ShellFeature.shareStep`): shared, with the count this iPhone received so far, or the honest reason it
// is not (not linked yet, checking with the Android phone, not shared by it). No switches: choosing what to copy is
// "Not yet" (U14). The note says that copying starts by itself once linked, that copies stay only in this app's memory
// and that closing the app removes them, apart from what one of main's D22 switches keeps outside the app, which it
// lists (`CopiesOutsideApp`, review SEC-R2-1). A link status that is not "Linked" is shown with its one action.

import SimCompanionPhone
import SimCompanionShell
import SwiftUI

struct ShareStepView: View {
    let model: ShellModel
    let handlers: LinkStatusHandlers
    let next: () -> Void

    var body: some View {
        let context = model.source.featureContext
        let store = model.source.store
        ScrollView {
            VStack(alignment: .leading, spacing: ShellMetrics.cardGap) {
                if let chip = SetupStep.share.chip {
                    SetupStepChip(step: chip.index, total: chip.of)
                }
                Text(shell: .shareLead)
                    .font(.shell(.body))
                    .foregroundStyle(ShellTheme.textSecondary)
                if let status = model.status, status.showsBanner {
                    RecoveryView(status: status, handlers: handlers)
                }
                ShellCard {
                    ForEach(ShellFeature.shareStep, id: \.self) { feature in
                        ShareRow(feature: feature, context: context, count: Self.count(feature, store))
                    }
                    if let row = UnavailableRow(feature: .chooseWhatToCopy, context: context) {
                        row
                    }
                }
                Label {
                    VStack(alignment: .leading, spacing: ShellMetrics.grid) {
                        ForEach(model.source.copiesOutsideApp.shareNote, id: \.self) { key in
                            Text(shell: key)
                        }
                    }
                } icon: {
                    Image(systemName: "memorychip")
                }
                .font(.shell(.footnote))
                .foregroundStyle(ShellTheme.textSecondary)
                PrimaryGradientButton(title: .actionContinue, action: next)
                    .padding(.top, ShellMetrics.grid * 2)
            }
            .padding(.horizontal, ShellMetrics.screenMargin)
            .padding(.top, ShellMetrics.grid * 2)
            .padding(.bottom, ShellMetrics.sectionGap)
        }
        .shellScreenBackground()
        .navigationTitle(Text(shell: .shareTitle))
    }

    /// What this iPhone holds of [feature] now, as its count sentence; nil for a feature without one.
    static func count(_ feature: ShellFeature, _ store: ConversationStore) -> String? {
        switch feature {
        case .readMessages: return ShellKey.shareCountMessages.localizedFormat(store.messages.count)
        case .callHistory: return ShellKey.shareCountCalls.localizedFormat(store.callLog.count)
        case .contacts: return ShellKey.shareCountContacts.localizedFormat(store.contacts.count)
        default: return nil
        }
    }
}

/// A shared feature with its pill, then its count (shown only while it is shared) or its reason.
private struct ShareRow: View {
    let feature: ShellFeature
    let context: FeatureContext
    let count: String?

    var body: some View {
        if let row = UnavailableRow(feature: feature, context: context) {
            VStack(alignment: .leading, spacing: ShellMetrics.grid) {
                row
                if feature.availability(context).showsData, let count {
                    Text(verbatim: count)
                        .font(.shell(.subheadline))
                        .foregroundStyle(ShellTheme.textSecondary)
                }
            }
        }
    }
}
