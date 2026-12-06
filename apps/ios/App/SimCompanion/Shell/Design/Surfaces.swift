// Surfaces of the product shell (D17-UI-PLAN.md section 5, "Materials"). Content cards are never glass: they use the
// tinted card surface on every iOS version (white at 7 % with a 1-pt stroke; the solid fallback under Reduce
// Transparency; a stronger stroke under Increase Contrast). Liquid Glass is only on the navigation layer and only
// inside `if #available(iOS 26.0, *)` (scripts/check-shell-ui.sh, class glass): on iOS 26 the system bars are glass by
// themselves; iOS 17–25 get a material tab bar with a dark toolbar colour scheme and a transparent navigation bar.

import SwiftUI
import SimCompanionShell

/// A tinted content card.
struct ShellCard<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ShellMetrics.cardRadius, style: .continuous)
        VStack(alignment: .leading, spacing: ShellMetrics.grid * 3) {
            content
        }
        .padding(ShellMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(reduceTransparency ? ShellTheme.cardSolid : ShellTheme.cardTint, in: shape)
        .overlay {
            shape.strokeBorder(ShellTheme.cardStroke(increasedContrast: contrast == .increased),
                               lineWidth: CGFloat(ShellTokens.Card.strokeWidth))
        }
    }
}

/// The navigation layer of one tab or sheet: system Liquid Glass bars on iOS 26; on iOS 17–25 a material tab bar with
/// a dark toolbar colour scheme (solid under Reduce Transparency) and a transparent navigation bar over the background.
struct ShellNavigationChrome: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .toolbarColorScheme(.dark, for: .navigationBar, .tabBar)
        } else {
            content
                .toolbarBackground(reduceTransparency ? AnyShapeStyle(ShellTheme.cardSolid) : AnyShapeStyle(.ultraThinMaterial),
                                   for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)
                .toolbarColorScheme(.dark, for: .navigationBar, .tabBar)
                .toolbarBackground(.hidden, for: .navigationBar)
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
