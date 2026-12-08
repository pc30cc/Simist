// "Copied data" (D17-UI-PLAN.md section 8, Settings; COPY-RULES.md section 5; step U10): what this iPhone holds now,
// copied from the Android phone (messages, call history, contacts, each with its count while it is shared, else its
// pill and reason), "Choose what to copy" as "Not yet" with its reason (until U14), where the copies live (only in
// this app's memory; message notifications stay after the app closes), and "Delete copies from this iPhone".
// While one of main's D22 switches keeps copies outside the app (calls in the Phone app's Recents, the Android phone's
// contacts as a list in the Contacts app; `CopiesOutsideApp`, reviews SEC-R2-1, HC2-1, HC2-3), the note says "apart
// from what is listed below" and lists them, and the delete confirmation says that Recents stay and that the list in
// the Contacts app goes with its switch turned off.
//
// The delete asks first (a destructive confirmation dialog). It is refused, with the reason shown here and in the note
// after the tap, during a call and while a message or call still waits for its result (`DeleteCopies`, through the
// source's `deleteCopies`): it would forget what is under way. A sent SMS waits for its delivery report until its final
// deadline, and nothing in the command client changes when that passes, so the page waits for the source's
// `deleteCopiesRecheck` and redraws then: the reason goes away once deleting is allowed (U10 review R2). Once deleted,
// the copies come back at the next link or with pull to refresh. The sample phone deletes nothing and says so at once,
// without the confirmation, which would promise a deletion (`ShellMode.asksBeforeForgetOrDelete`, review R3-COPY-3).

import SimCompanionShell
import SwiftUI

struct CopiedDataView: View {
    let model: ShellModel
    @State private var deleteAsked = false
    /// Bumped when a refusal's deadline passes, so the body reads `deleteCopies` again.
    @State private var recheckRound = 0

    var body: some View {
        let _ = recheckRound
        let source = model.source
        let context = source.featureContext
        let recheck = source.deleteCopiesRecheck
        let outside = source.copiesOutsideApp
        ScrollView {
            VStack(alignment: .leading, spacing: ShellMetrics.cardGap) {
                Text(shell: .copiedLead)
                    .font(.shell(.subheadline))
                    .foregroundStyle(ShellTheme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ShellCard {
                    ForEach(ShellFeature.shareStep, id: \.self) { feature in
                        CopiedRow(feature: feature, context: context, count: ShareStepView.count(feature, source.store))
                    }
                }
                if let choose = UnavailableRow(feature: .chooseWhatToCopy, context: context) {
                    ShellCard {
                        choose
                    }
                }
                ShellCard {
                    Label {
                        VStack(alignment: .leading, spacing: ShellMetrics.grid) {
                            ForEach(outside.copiedNote, id: \.self) { key in
                                Text(shell: key)
                            }
                        }
                    } icon: {
                        Image(systemName: "memorychip")
                    }
                    .font(.shell(.subheadline))
                    .foregroundStyle(ShellTheme.textSecondary)
                }
                VStack(alignment: .leading, spacing: ShellMetrics.grid * 2) {
                    SecondaryButton(title: .copiedDelete, role: .destructive) {
                        if case .refused = source.deleteCopies {
                            model.deleteCopies() // shows the reason
                        } else if !model.mode.asksBeforeForgetOrDelete {
                            model.deleteCopies() // the sample phone: "nothing was deleted"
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
        .task(id: RecheckWait(deadlineMs: recheck?.deadlineMs, round: recheckRound)) {
            // The command client's clock is uptime, which stops while the iPhone sleeps: so does this clock.
            guard let recheck else { return }
            do {
                try await Task.sleep(for: Duration.milliseconds(recheck.inMs + 50), clock: SuspendingClock())
            } catch {
                return // cancelled: the page went, or the wait changed
            }
            recheckRound += 1
        }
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
            Text(shell: outside.deleteMessage)
        }
    }
}

/// Names the wait for a refusal's deadline: a new deadline, or a new round after a wait ended, starts a new wait.
private struct RecheckWait: Hashable {
    let deadlineMs: UInt64?
    let round: Int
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
                        .font(.shell(.subheadline))
                        .foregroundStyle(ShellTheme.textSecondary)
                }
            }
        }
    }
}
