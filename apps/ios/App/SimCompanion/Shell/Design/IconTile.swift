// A 32-pt rounded square with a white SF Symbol (D17-UI-PLAN.md section 5: tile colours give the glyph at least 3:1).
// Decorative: the row next to it carries the words.

import SwiftUI
import SimCompanionShell

struct IconTile: View {
    let symbol: String
    let color: ShellColor
    @ScaledMetric(relativeTo: .body) private var size = ShellTokens.Size.iconTile

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: CGFloat(size) * 0.5, weight: .semibold))
            .foregroundStyle(ShellTheme.tileGlyph)
            .frame(width: CGFloat(size), height: CGFloat(size))
            .background(Color(shell: color),
                        in: RoundedRectangle(cornerRadius: ShellMetrics.iconTileRadius, style: .continuous))
            .accessibilityHidden(true)
    }
}
