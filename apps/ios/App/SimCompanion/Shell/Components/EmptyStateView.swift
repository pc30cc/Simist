// A list's empty state and the note above rows held from earlier (`ListOutcome`; COPY-RULES.md section 7): a symbol, a
// word and at most one reason. The reason's one action is the link banner's, above every tab, so none is repeated here.

import SimCompanionShell
import SwiftUI

struct ShellEmptyStateView: View {
    let state: EmptyState

    var body: some View {
        VStack(spacing: ShellMetrics.grid * 3) {
            Image(systemName: state.symbol)
                .font(.largeTitle)
                .foregroundStyle(ShellTheme.textTertiary)
                .accessibilityHidden(true)
            Text(shell: state.title)
                .font(.shell(.headline))
                .foregroundStyle(ShellTheme.textPrimary)
            if let detail = state.detail {
                Text(shell: detail)
                    .font(.shell(.subheadline))
                    .foregroundStyle(ShellTheme.textSecondary)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, ShellMetrics.sectionGap)
        .padding(.horizontal, ShellMetrics.screenMargin)
        .accessibilityElement(children: .combine)
    }
}

/// Above rows held from earlier while the feature is not available now: why they are not being updated.
struct ShellListNote: View {
    let note: EmptyState

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: ShellMetrics.grid / 2) {
                Text(shell: note.title)
                    .font(.shell(.subheadline, weight: .semibold))
                    .foregroundStyle(ShellTheme.textPrimary)
                if let detail = note.detail {
                    Text(shell: detail)
                        .font(.shell(.footnote))
                        .foregroundStyle(ShellTheme.textSecondary)
                }
            }
        } icon: {
            Image(systemName: note.symbol)
                .foregroundStyle(ShellTheme.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A reason next to an action that is not offered now.
struct ShellReasonLine: View {
    let reason: ShellKey

    var body: some View {
        Label {
            Text(shell: reason)
        } icon: {
            Image(systemName: "info.circle")
        }
        .font(.shell(.footnote))
        .foregroundStyle(ShellTheme.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
