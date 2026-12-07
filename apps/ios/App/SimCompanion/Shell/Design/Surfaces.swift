// Surfaces of the product shell. Content cards are never glass: a card is an inset-grouped section as the iPhone's
// Settings draws one (the secondary grouped background on the grouped background, light or dark with the iPhone's
// setting; owner decision D36), with an outline only under Increase Contrast. Liquid Glass is only on the navigation
// layer and only inside `if #available(iOS 26.0, *)` (scripts/check-shell-ui.sh, class glass): on iOS 26 the system
// bars are glass by themselves; iOS 17–25 keep the system's own bars. No toolbar colour scheme is forced (D36).

import SwiftUI
import SimCompanionShell

/// A content card: an inset-grouped section's surface.
struct ShellCard<Content: View>: View {
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ShellMetrics.cardRadius, style: .continuous)
        VStack(alignment: .leading, spacing: ShellMetrics.grid * 3) {
            content
        }
        .padding(ShellMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ShellTheme.cardSolid, in: shape)
        .overlay {
            shape.strokeBorder(ShellTheme.cardStroke(increasedContrast: contrast == .increased),
                               lineWidth: CGFloat(ShellTokens.Card.strokeWidth))
        }
    }
}

/// The system tab bar of the shell root: floating and minimized on scroll on iOS 26; unchanged before.
struct ShellTabBarBehavior: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            content
        }
    }
}
