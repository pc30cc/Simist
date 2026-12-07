// The shell's colours follow the iPhone's appearance setting, light or dark (owner decision D36; it replaces the forced
// dark "Nightglass" look of D17/D28 on the shell's screens). Every colour a shell screen uses is a role, and every role
// is one of the iPhone's own semantic or system colours (UIKit's `label`, `systemGroupedBackground`, `systemRed`, …),
// which the system resolves for light, dark and Increase Contrast by itself. The app turns a `SystemColor` into a
// SwiftUI colour in one place (App/SimCompanion/Shell/Design/ShellTheme.swift); nothing here draws.
//
// `reference` holds the system's documented default values (sRGB and opacity, standard contrast) so that the roles'
// contrast can be checked on Linux (`ShellAppearanceTests`): primary text at least 7:1, secondary text, links and
// the missed-call red at least 3:1, on every surface the shell puts text on, in both appearances. The iPhone's own
// apps use the same colours, so secondary lines are about 3.3:1 in light, not the 4.5:1 of the dark tokens; Increase
// Contrast raises them (the system's high-contrast variants), and the dark tokens stay for what is dark on the iPhone
// too (the call screen, its sample picture) and for the banners and icon tiles, which carry their own background.
//
// Status colours are for symbols, outlines and fills only; the words next to them use the text roles (`toneText`):
// the system's orange and green are too light for text on a light background. A missed call's name and a destructive
// action's word are in the system red, as on the iPhone.

/// One of the iPhone's own colours (UIKit's semantic and system colours).
public enum SystemColor: String, Sendable, CaseIterable {
    case label
    case secondaryLabel
    case tertiaryLabel
    case separator
    case systemFill
    case systemBackground
    case systemGroupedBackground
    case secondarySystemGroupedBackground
    case systemGray
    case systemGray5
    case systemBlue
    case systemGreen
    case systemOrange
    case systemRed
    /// Glyphs on a coloured button or avatar: white in both appearances.
    case white
}

/// The iPhone's appearance setting.
public enum ColorAppearance: String, Sendable, CaseIterable {
    case light
    case dark
}

/// A colour as the system draws it: sRGB and opacity.
public struct ReferenceColor: Equatable, Sendable {
    public let color: ShellColor
    public let opacity: Double

    public init(_ rgb: UInt32, opacity: Double = 1) {
        color = ShellColor(rgb)
        self.opacity = opacity
    }

    /// Drawn over an opaque [background].
    public func over(_ background: ShellColor) -> ShellColor {
        opacity >= 1 ? color : color.over(background, opacity: opacity)
    }
}

extension SystemColor {
    /// The system's documented default value in [appearance] (standard contrast).
    public func reference(_ appearance: ColorAppearance) -> ReferenceColor {
        let light = appearance == .light
        switch self {
        case .label: return light ? ReferenceColor(0x000000) : ReferenceColor(0xFFFFFF)
        case .secondaryLabel: return light ? ReferenceColor(0x3C3C43, opacity: 0.6) : ReferenceColor(0xEBEBF5, opacity: 0.6)
        case .tertiaryLabel: return light ? ReferenceColor(0x3C3C43, opacity: 0.3) : ReferenceColor(0xEBEBF5, opacity: 0.3)
        case .separator: return light ? ReferenceColor(0x3C3C43, opacity: 0.29) : ReferenceColor(0x545458, opacity: 0.6)
        case .systemFill: return light ? ReferenceColor(0x787880, opacity: 0.2) : ReferenceColor(0x787880, opacity: 0.36)
        case .systemBackground: return light ? ReferenceColor(0xFFFFFF) : ReferenceColor(0x000000)
        case .systemGroupedBackground: return light ? ReferenceColor(0xF2F2F7) : ReferenceColor(0x000000)
        case .secondarySystemGroupedBackground: return light ? ReferenceColor(0xFFFFFF) : ReferenceColor(0x1C1C1E)
        case .systemGray: return ReferenceColor(0x8E8E93)
        case .systemGray5: return light ? ReferenceColor(0xE5E5EA) : ReferenceColor(0x2C2C2E)
        case .systemBlue: return light ? ReferenceColor(0x007AFF) : ReferenceColor(0x0A84FF)
        case .systemGreen: return light ? ReferenceColor(0x34C759) : ReferenceColor(0x30D158)
        case .systemOrange: return light ? ReferenceColor(0xFF9500) : ReferenceColor(0xFF9F0A)
        case .systemRed: return light ? ReferenceColor(0xFF3B30) : ReferenceColor(0xFF453A)
        case .white: return ReferenceColor(0xFFFFFF)
        }
    }
}

/// What a colour is for on the shell's screens.
public enum ShellRole: String, Sendable, CaseIterable {
    // Text
    case textPrimary
    /// Second lines, footnotes, section titles, captions.
    case textSecondary
    /// Chevrons and placeholder symbols only, never words.
    case textTertiary
    /// Links, the info button, the tint of system controls.
    case accent
    /// A missed call's name, a destructive action's word, a failed message's mark.
    case danger

    // Surfaces
    /// Plain lists (Recents, Contacts, Messages) and the keypad.
    case background
    /// Screens of cards and inset-grouped lists (Settings, setup, details).
    case groupedBackground
    /// A card or an inset-grouped row on `groupedBackground`; also the link banner and the notes.
    case cell
    case separator
    /// A disabled button's fill.
    case fill

    // Keypad, messages and contacts
    case keypadKey
    /// A received message's bubble on the plain background.
    case incomingBubble
    /// The keypad's call button.
    case callButton
    /// The glyph on the call button and on a contact's monogram.
    case glyphOnColour
    /// A contact's monogram circle.
    case monogram

    // Status symbols (always with a word)
    case success
    case info
    case warning
    case neutral

    /// The system colour that draws this role.
    public var system: SystemColor {
        switch self {
        case .textPrimary: return .label
        case .textSecondary: return .secondaryLabel
        case .textTertiary: return .tertiaryLabel
        case .accent: return .systemBlue
        case .danger: return .systemRed
        case .background: return .systemBackground
        case .groupedBackground: return .systemGroupedBackground
        case .cell: return .secondarySystemGroupedBackground
        case .separator: return .separator
        case .fill: return .systemFill
        case .keypadKey: return .systemGray5
        case .incomingBubble: return .systemGray5
        case .callButton: return .systemGreen
        case .glyphOnColour: return .white
        case .monogram: return .systemGray
        case .success: return .systemGreen
        case .info: return .systemBlue
        case .warning: return .systemOrange
        case .neutral: return .secondaryLabel
        }
    }

    /// A status tone's symbol, outline or fill.
    public static func tone(_ tone: StatusTone) -> ShellRole {
        switch tone {
        case .success: return .success
        case .info: return .info
        case .warning: return .warning
        case .danger: return .danger
        case .neutral: return .neutral
        }
    }

    /// The word next to a status tone's symbol: the danger red, else the primary text (orange and green words would
    /// be too light on a light background).
    public static func toneText(_ tone: StatusTone) -> ShellRole {
        tone == .danger ? .danger : .textPrimary
    }
}

public enum ShellAppearance {
    /// The roles that draw words, and the least contrast each keeps on every text surface in both appearances.
    public static let textRoles: [ShellRole: Double] = [
        .textPrimary: 7.0,
        .textSecondary: 3.0,
        .accent: 3.0,
        .danger: 3.0,
    ]

    /// The surfaces the shell puts words on.
    public static let textSurfaces: [ShellRole] = [.background, .groupedBackground, .cell]

    /// A role as drawn over an opaque surface role in [appearance].
    public static func resolved(_ role: ShellRole, on surface: ShellRole, _ appearance: ColorAppearance) -> ShellColor {
        role.system.reference(appearance).over(surface.system.reference(appearance).color)
    }
}
