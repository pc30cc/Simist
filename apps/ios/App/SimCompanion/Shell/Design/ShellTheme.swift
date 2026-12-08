// The colours, spacing and fonts of the product shell. This is the only file under Shell/ that turns colour components
// or UIKit colours into a SwiftUI `Color` (scripts/check-shell-ui.sh, class colour): every other shell view takes its
// colours from here.
//
// Light and dark follow the iPhone's appearance setting (owner decision D36; before it the shell was dark only, D28).
// Every screen colour is a role of `ShellAppearance` (SimCompanionShell), drawn with the iPhone's own semantic and
// system colours (`UIColor.label`, `.systemGroupedBackground`, `.systemBlue`, `.systemRed`, …), which the system
// resolves for light, dark and Increase Contrast by itself; `ShellAppearanceTests` checks their contrast on Linux. The
// "Nightglass" tokens (packages/design/tokens.json, ShellTokens.swift) stay only where the colour carries its own
// background in both appearances: the primary button's gradient and the outgoing message bubble, the sample and call
// banners, the icon tiles and the tour's scrim, and the sample call picture, which is dark as the iPhone's call screen
// is. Dynamic Type styles: the system font, and in Persian Vazirmatn scaled as each style is (`Font.shell`,
// ShellFonts.swift).

import SwiftUI
import SimCompanionShell
import UIKit

extension Color {
    /// A token colour, opaque or at [opacity].
    init(shell color: ShellColor, opacity: Double = 1) {
        let c = color.components
        self.init(.sRGB, red: c.red, green: c.green, blue: c.blue, opacity: opacity)
    }

    /// One of the iPhone's own colours; it follows light, dark and Increase Contrast.
    init(system: SystemColor) {
        self.init(uiColor: system.uiColor)
    }

    /// A role's colour (`ShellAppearance`).
    init(role: ShellRole) {
        self.init(system: role.system)
    }
}

extension SystemColor {
    /// The UIKit colour of this name.
    var uiColor: UIColor {
        switch self {
        case .label: return .label
        case .secondaryLabel: return .secondaryLabel
        case .tertiaryLabel: return .tertiaryLabel
        case .separator: return .separator
        case .systemFill: return .systemFill
        case .systemBackground: return .systemBackground
        case .systemGroupedBackground: return .systemGroupedBackground
        case .secondarySystemGroupedBackground: return .secondarySystemGroupedBackground
        case .systemGray: return .systemGray
        case .systemGray5: return .systemGray5
        case .systemBlue: return .systemBlue
        case .systemGreen: return .systemGreen
        case .systemOrange: return .systemOrange
        case .systemRed: return .systemRed
        case .white: return .white
        }
    }
}

enum ShellTheme {
    // MARK: Text

    static var textPrimary: Color { Color(role: .textPrimary) }
    /// Second lines, footnotes, section titles, captions.
    static var textSecondary: Color { Color(role: .textSecondary) }
    /// Chevrons and placeholder symbols only, never words.
    static var textTertiary: Color { Color(role: .textTertiary) }
    /// Links, the info button and the tint of system controls: the iPhone's own blue.
    static var accent: Color { Color(role: .accent) }

    // MARK: Surfaces

    /// Plain lists (Recents, Contacts, Messages) and the keypad.
    static var plainBackground: Color { Color(role: .background) }
    /// Screens of cards and inset-grouped lists.
    static var groupedBackground: Color { Color(role: .groupedBackground) }
    /// A card or an inset-grouped row on the grouped background.
    static var cell: Color { Color(role: .cell) }
    static var separator: Color { Color(role: .separator) }

    // MARK: Cards (never glass)

    /// A card's surface (the inset-grouped cell colour; opaque, so Reduce Transparency changes nothing).
    static var cardTint: Color { cell }
    /// The same surface where a solid one is asked for (Reduce Transparency, over a scrim).
    static var cardSolid: Color { cell }

    /// A card's outline: none, as an inset-grouped section has none; the separator under Increase Contrast.
    static func cardStroke(increasedContrast: Bool) -> Color {
        increasedContrast ? separator : Color.clear
    }

    // MARK: Buttons

    static var buttonStart: Color { Color(shell: ShellTokens.Button.gradientStart) }
    static var buttonEnd: Color { Color(shell: ShellTokens.Button.gradientEnd) }
    static var buttonLabel: Color { Color(shell: ShellTokens.Button.label) }
    static var buttonGlow: Color { Color(shell: ShellTokens.Button.glow, opacity: ShellTokens.Button.glowOpacity) }
    static var buttonDisabled: Color { Color(role: .fill) }
    static var buttonDisabledLabel: Color { textSecondary }

    // MARK: Keypad and contacts

    static var keypadKey: Color { Color(role: .keypadKey) }
    /// The keypad's green call button.
    static var callButton: Color { Color(role: .callButton) }
    /// The glyph on the call button and the initials on a monogram: white in both appearances.
    static var glyphOnColour: Color { Color(role: .glyphOnColour) }
    /// A contact's monogram circle.
    static var monogram: Color { Color(role: .monogram) }

    // MARK: Message bubbles

    /// A received message's bubble (the system grey of the iPhone's own Messages app), on the plain background.
    static var incomingBubble: Color { Color(role: .incomingBubble) }

    /// Behind code in an outgoing bubble (on the button gradient, which is the same in both appearances).
    static var outgoingCodeBackground: Color { Color(shell: ShellTokens.Background.top, opacity: 0.35) }

    // MARK: Banners

    static var sampleBannerBackground: Color { Color(shell: ShellTokens.Banner.sampleBackground) }
    static var sampleBannerText: Color { Color(shell: ShellTokens.Banner.sampleText) }
    /// The shell's own return-to-call banner (`ShellCallPresenter`), not the development banner's system green.
    static var callBannerBackground: Color { Color(shell: ShellTokens.Banner.callBackground) }
    static var callBannerText: Color { Color(shell: ShellTokens.Banner.callText) }

    // MARK: Guided tour

    /// The scrim around the tour's spotlight: the dark token at 78 % in both appearances, so the lit control and the
    /// tour card stand out while the screen under it stays recognisable. The card itself is `cardSolid`.
    static var tourScrim: Color { Color(shell: ShellTokens.Background.flat, opacity: 0.78) }

    // MARK: Icon tiles

    static var tileGlyph: Color { Color(shell: ShellTokens.Tile.glyph) }

    // MARK: Status (always with a symbol and a word, never colour alone)

    /// A tone's symbol, outline or fill.
    static func tone(_ tone: StatusTone) -> Color {
        Color(role: ShellRole.tone(tone))
    }

    /// The word next to a tone's symbol (`ShellRole.toneText`: the red for danger, else the primary text).
    static func toneText(_ tone: StatusTone) -> Color {
        Color(role: ShellRole.toneText(tone))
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
    static var shellCardTitle: Font { .shell(.title3, weight: .semibold) }
    /// Row titles.
    static var shellRow: Font { .shell(.headline) }
    /// Pills.
    static var shellPill: Font { .shell(.caption2, weight: .semibold) }
}
