// The Developer section at the end of Settings (D17-UI-PLAN.md section 8; owner decision D21; step U10): debug builds
// only. "Development screens" leaves the shell for the development TabView (the way back the preview promises:
// "open Settings in the new design and tap Development screens"), and a line says this is a debug build. A release
// build has no shell to open and no section: the whole file is inside `#if DEBUG`.

#if DEBUG
import SimCompanionShell
import SwiftUI

struct DeveloperSection: View {
    let leave: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: ShellMetrics.grid * 2) {
            Text(shell: .developerTitle)
                .font(.shell(.footnote, weight: .semibold))
                .foregroundStyle(ShellTheme.textSecondary)
                .accessibilityAddTraits(.isHeader)
            ShellCard {
                SettingsRow(symbol: SettingsPage.developer.symbol, tile: SettingsPage.developer.tile,
                            title: SettingsPage.developer.title, detail: SettingsPage.developer.detail, action: leave)
                Label {
                    Text(shell: .developerBuild)
                } icon: {
                    Image(systemName: "hammer")
                }
                .font(.shell(.footnote))
                .foregroundStyle(ShellTheme.textSecondary)
            }
        }
        .padding(.top, ShellMetrics.grid * 2)
    }
}
#endif
