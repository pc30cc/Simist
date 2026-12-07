// Host tests of the design tokens: the Swift mirror equals packages/design/tokens.json, and the colours meet the
// contrast thresholds (WCAG 2.x): text at least 4.5:1 on every background stop, the glow, every card and the solid
// fallbacks; white glyphs on tiles at least 3:1; button labels at least 4.5:1.

import Foundation
import SimCompanionShell
import Testing

private struct TokensFile: Decodable {
    let format: String
    let format_version: Int
    let name: String
    let appearance: String
    let color: [String: String]
    let number: [String: Double]
    let contrast: [String: Double]
    let android_material3_dark: [String: String]
}

private let tokensURL = shellRepoRoot.appendingPathComponent("packages/design/tokens.json")

private func load() throws -> TokensFile {
    try JSONDecoder().decode(TokensFile.self, from: Data(contentsOf: tokensURL))
}

private func color(_ hex: String) -> ShellColor {
    guard let c = ShellColor(hex: hex) else { Issue.record("not #RRGGBB: \(hex)"); return ShellColor(0) }
    return c
}

@Suite struct ShellTokensTests {
    @Test func theFileHasOnlyTheKnownGroups() throws {
        let top = try JSONSerialization.jsonObject(with: Data(contentsOf: tokensURL)) as? [String: Any]
        #expect(Set(top?.keys.map { $0 } ?? []) == ["format", "format_version", "name", "about", "appearance", "color",
                                                     "number", "contrast", "android_material3_dark"])
        let t = try load()
        #expect(t.format == "simcompanion-design-tokens")
        #expect(t.format_version == 1)
        #expect(t.name == "Nightglass")
        #expect(t.appearance == "dark")
    }

    @Test func theSwiftMirrorEqualsTheJson() throws {
        let t = try load()
        #expect(Set(t.color.keys) == Set(ShellTokens.colors.keys))
        for (name, hex) in t.color {
            #expect(ShellTokens.colors[name]?.hex == hex.uppercased(), "\(name)")
        }
        #expect(Set(t.number.keys) == Set(ShellTokens.numbers.keys))
        for (name, v) in t.number {
            #expect(ShellTokens.numbers[name] == v, "\(name)")
        }
        #expect(t.contrast == ShellTokens.contrast)
        for hex in Array(t.color.values) + Array(t.android_material3_dark.values) {
            #expect(ShellColor(hex: hex)?.hex == hex, "\(hex): #RRGGBB, upper case")
        }
    }

    @Test func textMeetsItsThresholdOnEveryBackground() {
        let backgrounds = ShellTokens.textBackgrounds
        #expect(backgrounds.count == 9)
        let texts = [ShellTokens.Text.primary, ShellTokens.Text.secondary, ShellTokens.Text.tertiary, ShellTokens.Text.accent,
                     ShellTokens.Status.success, ShellTokens.Status.warning, ShellTokens.Status.danger, ShellTokens.Status.info]
        for t in texts {
            for b in backgrounds {
                #expect(t.contrast(with: b) >= ShellTokens.Contrast.textMin, "\(t.hex) on \(b.hex): \(t.contrast(with: b))")
            }
        }
        // The values the plan quotes (minimum over all backgrounds).
        #expect(abs(backgrounds.map { ShellTokens.Text.primary.contrast(with: $0) }.min()! - 11.74) < 0.01)
        #expect(abs(backgrounds.map { ShellTokens.Text.tertiary.contrast(with: $0) }.min()! - 5.07) < 0.01)
        #expect(abs(backgrounds.map { ShellTokens.Status.danger.contrast(with: $0) }.min()! - 5.06) < 0.01)
    }

    @Test func glyphsOnTilesAndLabelsOnButtons() {
        let tiles = [ShellTokens.Tile.calls, ShellTokens.Tile.messages, ShellTokens.Tile.contacts, ShellTokens.Tile.sim,
                     ShellTokens.Tile.privacy, ShellTokens.Tile.help, ShellTokens.Tile.alerts, ShellTokens.Tile.settings]
        for t in tiles {
            #expect(ShellTokens.Tile.glyph.contrast(with: t) >= ShellTokens.Contrast.tileGlyphMin, "\(t.hex)")
        }
        for b in [ShellTokens.Button.gradientStart, ShellTokens.Button.gradientEnd, ShellTokens.Button.disabled] {
            #expect(ShellTokens.Button.label.contrast(with: b) >= ShellTokens.Contrast.buttonLabelMin, "\(b.hex)")
        }
        let disabled = ShellTokens.disabledButtonLabel
        #expect(disabled.contrast(with: ShellTokens.Button.disabled) >= ShellTokens.Contrast.buttonLabelMin)
        #expect(ShellTokens.Banner.sampleText.contrast(with: ShellTokens.Banner.sampleBackground) >= ShellTokens.Contrast.textMin)
        #expect(ShellTokens.Banner.callText.contrast(with: ShellTokens.Banner.callBackground) >= ShellTokens.Contrast.textMin)
    }

    @Test func theGatewayMaterialSchemeMeetsTheTextThreshold() throws {
        let m = try load().android_material3_dark
        let pairs: [(String, String)] = [
            ("on_primary", "primary"), ("on_primary_container", "primary_container"), ("on_background", "background"),
            ("on_surface", "surface"), ("on_surface", "surface_container"), ("on_surface", "surface_container_high"),
            ("on_surface_variant", "surface"), ("on_surface_variant", "surface_container_high"), ("on_error", "error"),
            ("primary", "background"), ("primary", "surface_container_high"), ("error", "surface_container_high"),
        ]
        for (fg, bg) in pairs {
            guard let f = m[fg], let b = m[bg] else { Issue.record("missing \(fg) or \(bg)"); continue }
            #expect(color(f).contrast(with: color(b)) >= ShellTokens.Contrast.textMin, "\(fg) on \(bg)")
        }
        // The scheme's background and surfaces are the shared ones.
        #expect(m["background"] == ShellTokens.Background.top.hex)
        #expect(m["surface"] == ShellTokens.Background.middle.hex)
        #expect(m["on_surface"] == ShellTokens.Text.primary.hex)
    }

    @Test func theQrIsBlackOnWhite() {
        #expect(ShellTokens.QR.plate == ShellColor(red: 255, green: 255, blue: 255))
        #expect(ShellTokens.QR.module == ShellColor(red: 0, green: 0, blue: 0))
        #expect(ShellTokens.QR.quietZoneModules == 4)
    }

    @Test func spacingIsOnTheFourPointGridAndTargetsAreLargeEnough() {
        for (name, v) in ShellTokens.numbers where name.hasPrefix("spacing.") {
            #expect(v.truncatingRemainder(dividingBy: 4) == 0, "\(name)")
        }
        #expect(ShellTokens.Size.touchMinIOS >= 44)
        #expect(ShellTokens.Size.touchMinAndroid >= 48)
        #expect(ShellTokens.Size.rowMin >= ShellTokens.Size.touchMinAndroid)
        #expect(ShellTokens.Button.minHeight >= ShellTokens.Size.touchMinAndroid)
        #expect(ShellTokens.Size.qrMinAndroid >= 280)
    }

    @Test func colourArithmetic() {
        #expect(ShellColor(hex: "#0B1026")?.hex == "#0B1026")
        #expect(ShellColor(hex: "0B1026") == nil)
        #expect(ShellColor(hex: "#0B10") == nil)
        #expect(ShellColor(hex: "#GG1026") == nil)
        #expect(abs(ShellColor(0xFFFFFF).contrast(with: ShellColor(0x000000)) - 21) < 1e-9)
        #expect(ShellColor(0xFFFFFF).over(ShellColor(0x0B1026), opacity: 0.07).hex == "#1C2135")
        #expect(ShellColor(0x7B4FE0).over(ShellColor(0x0B1026), opacity: 0.18).hex == "#1F1B47")
    }
}
