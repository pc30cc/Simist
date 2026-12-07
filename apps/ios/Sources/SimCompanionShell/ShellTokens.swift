// The "Nightglass" design tokens of the product shell (D17-UI-PLAN.md section 5), mirrored from
// packages/design/tokens.json, which is the single source. `ShellTokensTests` reads the JSON on Linux and requires this
// mirror to equal its `color`, `number` and `contrast` groups exactly, and checks the contrast thresholds. The JSON's
// `android_material3_dark` group is the gateway's Material 3 scheme and is not mirrored here (its pairs are still
// contrast-checked by the same test). Pure values: the app turns a `ShellColor` into a SwiftUI `Color` in
// App/SimCompanion/Shell/Design.

import Foundation

/// An opaque sRGB colour.
public struct ShellColor: Hashable, Sendable {
    public let red: UInt8
    public let green: UInt8
    public let blue: UInt8

    public init(_ rgb: UInt32) {
        red = UInt8((rgb >> 16) & 0xFF)
        green = UInt8((rgb >> 8) & 0xFF)
        blue = UInt8(rgb & 0xFF)
    }

    public init(red: UInt8, green: UInt8, blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// From "#RRGGBB".
    public init?(hex: String) {
        guard hex.count == 7, hex.first == "#", let v = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        self.init(v)
    }

    /// "#RRGGBB", upper case.
    public var hex: String {
        "#" + [red, green, blue].map { String($0, radix: 16, uppercase: true) }
            .map { $0.count == 1 ? "0" + $0 : $0 }.joined()
    }

    /// Components in 0…1 (for `Color(red:green:blue:)`).
    public var components: (red: Double, green: Double, blue: Double) {
        (Double(red) / 255, Double(green) / 255, Double(blue) / 255)
    }

    /// This colour drawn at `opacity` over `background`, rounded to whole channel values.
    public func over(_ background: ShellColor, opacity: Double) -> ShellColor {
        func mix(_ f: UInt8, _ b: UInt8) -> UInt8 {
            UInt8((opacity * Double(f) + (1 - opacity) * Double(b)).rounded())
        }
        return ShellColor(red: mix(red, background.red), green: mix(green, background.green), blue: mix(blue, background.blue))
    }

    /// WCAG 2.x relative luminance.
    public var relativeLuminance: Double {
        func linear(_ c: UInt8) -> Double {
            let s = Double(c) / 255
            return s <= 0.03928 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG 2.x contrast ratio (1…21).
    public func contrast(with other: ShellColor) -> Double {
        let a = relativeLuminance, b = other.relativeLuminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

public enum ShellTokens {
    public enum Background {
        public static let top = ShellColor(0x0B1026)
        public static let middle = ShellColor(0x151338)
        public static let bottom = ShellColor(0x261A52)
        /// Under Reduce Transparency / Increase Contrast.
        public static let flat = ShellColor(0x0E1230)
        /// The optional soft glow, centred at the top.
        public static let glow = ShellColor(0x7B4FE0)
        public static let middleStop = 0.55
        public static let glowOpacity = 0.18
    }

    public enum Card {
        public static let tint = ShellColor(0xFFFFFF)
        public static let stroke = ShellColor(0xFFFFFF)
        /// Under Reduce Transparency.
        public static let solid = ShellColor(0x1A1F3D)
        public static let tintOpacity = 0.07
        public static let strokeOpacity = 0.10
        public static let strokeOpacityIncreasedContrast = 0.20
        public static let strokeWidth = 1.0
    }

    public enum Text {
        public static let primary = ShellColor(0xF4F5FB)
        public static let secondary = ShellColor(0xAEB3D1)
        public static let tertiary = ShellColor(0x9AA2C4)
        /// Accent text and links.
        public static let accent = ShellColor(0xA99BFF)
    }

    public enum Button {
        public static let gradientStart = ShellColor(0x4F5BD5)
        public static let gradientEnd = ShellColor(0x7B4FE0)
        public static let label = ShellColor(0xFFFFFF)
        public static let glow = ShellColor(0x7B4FE0)
        public static let disabled = ShellColor(0x3A3F66)
        public static let glowOpacity = 0.45
        public static let glowRadius = 20.0
        public static let glowY = 8.0
        public static let disabledLabelOpacity = 0.60
        public static let minHeight = 52.0
    }

    /// Always with a symbol and a word, never colour alone.
    public enum Status {
        public static let success = ShellColor(0x3DDC97)
        public static let warning = ShellColor(0xFFC24B)
        public static let danger = ShellColor(0xFF7A7A)
        public static let info = ShellColor(0x6CB2FF)
    }

    /// Icon tiles with a white glyph.
    public enum Tile {
        public static let glyph = ShellColor(0xFFFFFF)
        public static let calls = ShellColor(0x1F9D60)
        public static let messages = ShellColor(0x3D7BF5)
        public static let contacts = ShellColor(0xD9741A)
        public static let sim = ShellColor(0x12908F)
        public static let privacy = ShellColor(0x8B5CF6)
        public static let help = ShellColor(0xD93D76)
        public static let alerts = ShellColor(0xD93B40)
        public static let settings = ShellColor(0x5B6478)
    }

    public enum Banner {
        public static let sampleBackground = ShellColor(0xFFC24B)
        public static let sampleText = ShellColor(0x1F1400)
        /// The shell's own return-to-call banner (the development banner, white on system green, is not reused).
        public static let callBackground = ShellColor(0x15803D)
        public static let callText = ShellColor(0xFFFFFF)
    }

    /// The QR is always black modules on a pure white plate: never tinted, on glass or the gradient, never mirrored.
    public enum QR {
        public static let plate = ShellColor(0xFFFFFF)
        public static let module = ShellColor(0x000000)
        public static let platePadding = 16.0
        public static let quietZoneModules = 4.0
    }

    /// The 4-pt grid.
    public enum Spacing {
        public static let grid = 4.0
        public static let cardGap = 12.0
        public static let cardPadding = 16.0
        public static let screenMargin = 20.0
        public static let sectionGap = 24.0
    }

    public enum Size {
        public static let rowMin = 56.0
        public static let touchMinIOS = 44.0
        public static let touchMinAndroid = 48.0
        public static let keypadKey = 76.0
        public static let keypadButton = 64.0
        public static let iconTile = 32.0
        public static let qrMinAndroid = 280.0
    }

    public enum Radius {
        public static let card = 24.0
        public static let inner = 16.0
        public static let iconTile = 9.0
        public static let qrPlate = 20.0
    }

    /// WCAG thresholds the token tests enforce.
    public enum Contrast {
        public static let textMin = 4.5
        public static let tileGlyphMin = 3.0
        public static let buttonLabelMin = 4.5
    }

    /// The `color` group of tokens.json, by name.
    public static let colors: [String: ShellColor] = [
        "background.top": Background.top,
        "background.middle": Background.middle,
        "background.bottom": Background.bottom,
        "background.flat": Background.flat,
        "background.glow": Background.glow,
        "card.tint": Card.tint,
        "card.stroke": Card.stroke,
        "card.solid": Card.solid,
        "text.primary": Text.primary,
        "text.secondary": Text.secondary,
        "text.tertiary": Text.tertiary,
        "text.accent": Text.accent,
        "button.gradient_start": Button.gradientStart,
        "button.gradient_end": Button.gradientEnd,
        "button.label": Button.label,
        "button.glow": Button.glow,
        "button.disabled": Button.disabled,
        "status.success": Status.success,
        "status.warning": Status.warning,
        "status.danger": Status.danger,
        "status.info": Status.info,
        "tile.glyph": Tile.glyph,
        "tile.calls": Tile.calls,
        "tile.messages": Tile.messages,
        "tile.contacts": Tile.contacts,
        "tile.sim": Tile.sim,
        "tile.privacy": Tile.privacy,
        "tile.help": Tile.help,
        "tile.alerts": Tile.alerts,
        "tile.settings": Tile.settings,
        "banner.sample_background": Banner.sampleBackground,
        "banner.sample_text": Banner.sampleText,
        "banner.call_background": Banner.callBackground,
        "banner.call_text": Banner.callText,
        "qr.plate": QR.plate,
        "qr.module": QR.module,
    ]

    /// The `number` group of tokens.json, by name.
    public static let numbers: [String: Double] = [
        "background.middle_stop": Background.middleStop,
        "background.glow_opacity": Background.glowOpacity,
        "card.tint_opacity": Card.tintOpacity,
        "card.stroke_opacity": Card.strokeOpacity,
        "card.stroke_opacity_increased_contrast": Card.strokeOpacityIncreasedContrast,
        "card.stroke_width": Card.strokeWidth,
        "button.glow_opacity": Button.glowOpacity,
        "button.glow_radius": Button.glowRadius,
        "button.glow_y": Button.glowY,
        "button.disabled_label_opacity": Button.disabledLabelOpacity,
        "button.min_height": Button.minHeight,
        "spacing.grid": Spacing.grid,
        "spacing.card_gap": Spacing.cardGap,
        "spacing.card_padding": Spacing.cardPadding,
        "spacing.screen_margin": Spacing.screenMargin,
        "spacing.section_gap": Spacing.sectionGap,
        "size.row_min": Size.rowMin,
        "size.touch_min_ios": Size.touchMinIOS,
        "size.touch_min_android": Size.touchMinAndroid,
        "size.keypad_key": Size.keypadKey,
        "size.keypad_button": Size.keypadButton,
        "size.icon_tile": Size.iconTile,
        "size.qr_min_android": Size.qrMinAndroid,
        "radius.card": Radius.card,
        "radius.inner": Radius.inner,
        "radius.icon_tile": Radius.iconTile,
        "radius.qr_plate": Radius.qrPlate,
        "qr.plate_padding": QR.platePadding,
        "qr.quiet_zone_modules": QR.quietZoneModules,
    ]

    /// The `contrast` group of tokens.json, by name.
    public static let contrast: [String: Double] = [
        "text_min": Contrast.textMin,
        "tile_glyph_min": Contrast.tileGlyphMin,
        "button_label_min": Contrast.buttonLabelMin,
    ]

    /// Every surface text is drawn on: the three gradient stops, the flat fallback, the glow over the top stop, the card
    /// tint over each stop and the solid card fallback.
    public static var textBackgrounds: [ShellColor] {
        let stops = [Background.top, Background.middle, Background.bottom]
        return stops + [Background.flat, Background.glow.over(Background.top, opacity: Background.glowOpacity)]
            + stops.map { Card.tint.over($0, opacity: Card.tintOpacity) } + [Card.solid]
    }

    /// The disabled primary button's label as drawn (white at 60 % over the disabled fill).
    public static var disabledButtonLabel: ShellColor {
        Button.label.over(Button.disabled, opacity: Button.disabledLabelOpacity)
    }
}
