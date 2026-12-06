// The "Nightglass" tokens of the product shell (D17-UI-PLAN.md section 5) as SwiftUI values. The single source is
// packages/design/tokens.json, mirrored in SimCompanionShell/ShellTokens.swift (checked on Linux by ShellTokensTests,
// contrast thresholds included). This is the only file under Shell/ that turns colour components into a `Color`
// (scripts/check-shell-ui.sh, class colour): every other shell view takes its colours from here.
//
// Dark only in this round (`.preferredColorScheme(.dark)` on the shell root). System fonts only, Dynamic Type styles.

import SwiftUI
import SimCompanionShell

extension Color {
    /// A token colour, opaque or at [opacity].
    init(shell color: ShellColor, opacity: Double = 1) {
        let c = color.components
        self.init(.sRGB, red: c.red, green: c.green, blue: c.blue, opacity: opacity)
    }
}

enum ShellTheme {
    // MARK: Text

    static var textPrimary: Color { Color(shell: ShellTokens.Text.primary) }
    static var textSecondary: Color { Color(shell: ShellTokens.Text.secondary) }
    static var textTertiary: Color { Color(shell: ShellTokens.Text.tertiary) }
    /// Accent text, links and the tint of system controls.
    static var accent: Color { Color(shell: ShellTokens.Text.accent) }

    // MARK: Background

    static var backgroundTop: Color { Color(shell: ShellTokens.Background.top) }
    static var backgroundMiddle: Color { Color(shell: ShellTokens.Background.middle) }
    static var backgroundBottom: Color { Color(shell: ShellTokens.Background.bottom) }
    /// Under Reduce Transparency and Increase Contrast.
    static var backgroundFlat: Color { Color(shell: ShellTokens.Background.flat) }
    static var glow: Color { Color(shell: ShellTokens.Background.glow, opacity: ShellTokens.Background.glowOpacity) }

    // MARK: Cards (never glass)

    static var cardTint: Color { Color(shell: ShellTokens.Card.tint, opacity: ShellTokens.Card.tintOpacity) }
    /// Under Reduce Transparency.
    static var cardSolid: Color { Color(shell: ShellTokens.Card.solid) }

    static func cardStroke(increasedContrast: Bool) -> Color {
        Color(shell: ShellTokens.Card.stroke,
              opacity: increasedContrast ? ShellTokens.Card.strokeOpacityIncreasedContrast : ShellTokens.Card.strokeOpacity)
    }

    // MARK: Buttons

    static var buttonStart: Color { Color(shell: ShellTokens.Button.gradientStart) }
    static var buttonEnd: Color { Color(shell: ShellTokens.Button.gradientEnd) }
    static var buttonLabel: Color { Color(shell: ShellTokens.Button.label) }
    static var buttonGlow: Color { Color(shell: ShellTokens.Button.glow, opacity: ShellTokens.Button.glowOpacity) }
    static var buttonDisabled: Color { Color(shell: ShellTokens.Button.disabled) }
    static var buttonDisabledLabel: Color {
        Color(shell: ShellTokens.Button.label, opacity: ShellTokens.Button.disabledLabelOpacity)
    }

    // MARK: Banners

    static var sampleBannerBackground: Color { Color(shell: ShellTokens.Banner.sampleBackground) }
    static var sampleBannerText: Color { Color(shell: ShellTokens.Banner.sampleText) }
    /// The shell's own return-to-call banner (`ShellCallPresenter`), not the development banner's system green.
    static var callBannerBackground: Color { Color(shell: ShellTokens.Banner.callBackground) }
    static var callBannerText: Color { Color(shell: ShellTokens.Banner.callText) }

    // MARK: Guided tour

    /// The scrim around the tour's spotlight: the flat background at 78 %, so the lit control and the tour card stand
    /// out while the screen under it stays recognisable. The card itself is `cardSolid` (no tint over a scrim).
    static var tourScrim: Color { Color(shell: ShellTokens.Background.flat, opacity: 0.78) }

    // MARK: Icon tiles

    static var tileGlyph: Color { Color(shell: ShellTokens.Tile.glyph) }

    // MARK: Status (always with a symbol and a word, never colour alone)

    static func tone(_ tone: StatusTone) -> Color {
        switch tone {
        case .success: return Color(shell: ShellTokens.Status.success)
        case .info: return Color(shell: ShellTokens.Status.info)
        case .warning: return Color(shell: ShellTokens.Status.warning)
        case .danger: return Color(shell: ShellTokens.Status.danger)
        case .neutral: return textSecondary
        }
    }
}

/// Spacing, sizes and radii in points (the 4-pt grid).
enum ShellMetrics {
    static var grid: CGFloat { CGFloat(ShellTokens.Spacing.grid) }
    static var cardGap: CGFloat { CGFloat(ShellTokens.Spacing.cardGap) }
    static var cardPadding: CGFloat { CGFloat(ShellTokens.Spacing.cardPadding) }
    static var screenMargin: CGFloat { CGFloat(ShellTokens.Spacing.screenMargin) }
    static var sectionGap: CGFloat { CGFloat(ShellTokens.Spacing.sectionGap) }
    static var rowMin: CGFloat { CGFloat(ShellTokens.Size.rowMin) }
    static var touchMin: CGFloat { CGFloat(ShellTokens.Size.touchMinIOS) }
    static var buttonMinHeight: CGFloat { CGFloat(ShellTokens.Button.minHeight) }
    static var cardRadius: CGFloat { CGFloat(ShellTokens.Radius.card) }
    static var innerRadius: CGFloat { CGFloat(ShellTokens.Radius.inner) }
    static var iconTileRadius: CGFloat { CGFloat(ShellTokens.Radius.iconTile) }
}

extension Font {
    /// Card titles.
    static var shellCardTitle: Font { .title3.weight(.semibold) }
    /// Row titles.
    static var shellRow: Font { .headline }
    /// Pills.
    static var shellPill: Font { .caption2.weight(.semibold) }
}
