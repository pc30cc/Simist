// The "Preview" tab of the development screens (tag 3; never selected by default; D17-UI-PLAN.md section 8): a note
// that this is a development preview and how to come back, "Open the new design" (the live Android phone) and "Open
// the sample phone" (made-up data). Either replaces the app's root with the shell (`AppSurface.shell`, in memory only:
// every relaunch starts on the development screens again). Debug builds only: the release root is DiagnosticsView alone.

import SimCompanionShell
import SwiftUI

struct PreviewEntryView: View {
    /// Opens the shell in [mode] (`SimCompanionApp` sets its in-memory surface).
    let open: (ShellMode) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: ShellMetrics.cardGap) {
                    ShellCard {
                        Label {
                            Text(shell: .previewNote)
                        } icon: {
                            Image(systemName: "sparkles")
                        }
                        .font(.body)
                        .foregroundStyle(ShellTheme.textPrimary)
                        Text(shell: .previewBack)
                            .font(.subheadline)
                            .foregroundStyle(ShellTheme.textSecondary)
                    }
                    PrimaryGradientButton(title: .previewOpenShell) { open(.live) }
                        .padding(.top, ShellMetrics.grid * 2)
                    SecondaryButton(title: .previewOpenSample) { open(.sample) }
                }
                .padding(.horizontal, ShellMetrics.screenMargin)
                .padding(.vertical, ShellMetrics.grid * 2)
            }
            .shellScreenBackground()
            .navigationTitle(Text(shell: .previewTitle))
            // Only this tab's own navigation bar: the development TabView and its other tabs keep their look (no
            // preferredColorScheme, which would set the whole window, and no tab bar styling).
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(.hidden, for: .navigationBar)
        }
        .environment(\.colorScheme, .dark)
        .tint(ShellTheme.accent)
    }
}
