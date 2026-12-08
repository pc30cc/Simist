// The link banner above every tab of the live shell while the link is not "Linked" (D17-UI-PLAN.md section 8, "Link
// banner and recovery"): the status's symbol and word, and at most one action ("Open Settings", "Pair now", "Pair
// again", or "Development screens" for a link stopped on this iPhone in debug builds). The symbol and word open the
// recovery view in a sheet, with the status's sentence and the checklist "Can't reach your Android phone" shows.
// The status itself comes from `LiveLinkStatus` (one reducer per process); the sample phone has no banner.

import SimCompanionShell
import SwiftUI

struct LinkBanner: View {
    let status: CompanionStatus
    let handlers: LinkStatusHandlers
    /// NF-3: the details sheet covers the screens under it (`ShellReadScreens`).
    let readScreens: ShellReadScreens
    @Environment(\.openURL) private var openURL
    @State private var detailsShown = false
    /// An action chosen in the details sheet, run once the sheet is gone (one presentation at a time).
    @State private var afterDetails: LinkStatusAction?

    var body: some View {
        let action = LinkStatusAction.of(status)
        HStack(alignment: .center, spacing: ShellMetrics.grid * 3) {
            Button {
                detailsShown = true
            } label: {
                Label {
                    Text(shell: status.word)
                        .font(.shell(.subheadline, weight: .semibold))
                        .foregroundStyle(ShellTheme.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } icon: {
                    Image(systemName: status.symbol)
                        .font(.headline)
                        .foregroundStyle(ShellTheme.tone(status.tone))
                }
                .frame(minHeight: ShellMetrics.touchMin)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text(shell: .linkDetails))
            if let action {
                Button {
                    action.run(handlers, openURL: openURL)
                } label: {
                    Text(shell: action.label)
                        .font(.shell(.footnote, weight: .semibold))
                        .multilineTextAlignment(.trailing)
                        .frame(minHeight: ShellMetrics.touchMin)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(ShellTheme.accent)
            }
        }
        .padding(.horizontal, ShellMetrics.screenMargin)
        .padding(.vertical, ShellMetrics.grid)
        // The system's bar material with a separator under it, light or dark with the iPhone (D36).
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .sheet(isPresented: $detailsShown, onDismiss: {
            if let next = afterDetails {
                afterDetails = nil
                next.run(handlers, openURL: openURL)
            }
        }) {
            LinkDetailsSheet(status: status) { chosen in
                afterDetails = chosen
                detailsShown = false
            }
            .shellReadCover(readScreens)
        }
    }
}

/// The recovery view of the banner's status, in a sheet with Close. An action that opens something else (the pair
/// step, the development screens) closes the sheet first and runs when it is gone.
private struct LinkDetailsSheet: View {
    let status: CompanionStatus
    /// Closes the sheet, then runs the action.
    let choose: (LinkStatusAction) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                RecoveryView(status: status, handlers: LinkStatusHandlers(
                    pair: { choose(LinkStatusAction.of(status) ?? .pair(.pairNow)) },
                    leave: { choose(.developmentScreens) }))
                    .padding(.horizontal, ShellMetrics.screenMargin)
                    .padding(.vertical, ShellMetrics.grid * 2)
            }
            .shellScreenBackground()
            .navigationTitle(Text(shell: .linkTitle))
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
        }
        .presentationDetents([.medium, .large])
        .tint(ShellTheme.accent)
    }
}
