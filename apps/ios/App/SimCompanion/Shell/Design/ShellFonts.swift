// The shell's fonts (owner request 2026-12-08: a good Persian font, the same in both apps). With the app's language
// Persian, the shell draws its texts in Vazirmatn 33.0.3 (SIL OFL 1.1, THIRD_PARTY_NOTICES); English, Arabic and
// Turkish keep the system font and their text styles exactly as before. Which face and size is `ShellTypeface`
// (SimCompanionShell, tested on Linux); this file registers the files and turns that into fonts.
//
// - Registration: the four files (App/SimCompanion/Fonts; Xcode copies them into the app bundle as resources, by
//   XcodeGen's rule for files under a source folder, and scripts/build-ios.sh checks they are in the built app) are
//   registered for this process with CTFontManagerRegisterFontsForURL, only when the language is Persian, rather than
//   listed under UIAppFonts: nothing is loaded for the other languages, the lookup works whether the bundle keeps them
//   at its top or in a Fonts folder, and a face that cannot be registered is noticed (`UIFont(name:size:)`), so the
//   shell then keeps the system font with its own weights instead of a silent fallback to a regular system face.
// - Texts: `Font.shell(_:weight:)` replaces the system text styles in the shell's views: the style itself in English,
//   Arabic and Turkish; in Persian `Font.custom(_:size:relativeTo:)` at the style's default size, so Dynamic Type
//   scales it as it scales the style. `shellDefaultFont()` on the shell's root gives texts that set no font (toolbar
//   buttons, message bodies) Vazirmatn's body in Persian and changes nothing in the other languages.
// - Bars: the navigation titles, tab items and segmented pickers are UIKit's, so in Persian their fonts are set once at
//   launch through appearance proxies, scaled with UIFontMetrics up to `ShellBarText.maximumSize` (`prepare()`, in
//   debug builds, which hold the shell). The proxies are the whole app's: the development screens' bars take the same
//   font in Persian (their texts do not).
//
// Left on the system font: SF Symbols (their sizes do not change), the keypad's keys and the typed number (digits and
// letters in fixed circles, as the iPhone's keypad), the licence texts (monospaced, English), the live call screen
// (`InCallView`, a protected development file the shell presents unchanged) and what the system draws itself (alerts,
// confirmation dialogs, context menus, swipe actions, search fields, the paste button, the keyboard).

import CoreText
import SimCompanionShell
import SwiftUI
import UIKit

enum ShellFonts {
    /// The typeface for this launch: Vazirmatn when the app's language is Persian and its four faces are registered,
    /// else the system font. The language cannot change while the app runs (iOS restarts the app for a new one).
    static let typeface: ShellTypeface = {
        let wanted = ShellTypeface.of(localization: Bundle.main.preferredLocalizations.first)
        guard wanted == .vazirmatn else { return wanted }
        return ShellFonts.registerVazirmatn() ? .vazirmatn : .system
    }()

    /// At launch (`SimCompanionApp.init`), before any view: registers the faces when the language is Persian and sets
    /// the bars' fonts. Nothing happens in the other languages.
    @MainActor static func prepare() {
        guard typeface == .vazirmatn else { return }
        styleBars()
    }

    /// Registers the four faces for this process; true when every one can be used by name.
    private static func registerVazirmatn() -> Bool {
        for face in ShellFontFace.allCases {
            if available(face) { continue } // already registered
            let name = face.resourceName, ext = ShellFontFace.fileExtension
            guard let url = Bundle.main.url(forResource: name, withExtension: ext)
                ?? Bundle.main.url(forResource: name, withExtension: ext, subdirectory: ShellFontFace.folder)
            else { return false }
            // A false result with "already registered" is not a failure: availability by name is what counts.
            _ = CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            if !available(face) { return false }
        }
        return true
    }

    private static func available(_ face: ShellFontFace) -> Bool {
        UIFont(name: face.postScriptName, size: 12) != nil
    }

    /// A bar text's UIKit font in this launch's typeface, scaled for the text size at launch; nil with the system font.
    @MainActor private static func uiFont(_ text: ShellBarText) -> UIFont? {
        guard let spec = text.spec(in: typeface),
              let font = UIFont(name: spec.face.postScriptName, size: CGFloat(spec.size)) else { return nil }
        return UIFontMetrics(forTextStyle: spec.style.uiTextStyle)
            .scaledFont(for: font, maximumPointSize: CGFloat(text.maximumSize))
    }

    /// Only the font of each bar text: colours, backgrounds and the rest of the bars stay the system's.
    @MainActor private static func styleBars() {
        if let title = uiFont(.navigationTitle) {
            UINavigationBar.appearance().titleTextAttributes = [.font: title]
        }
        if let large = uiFont(.navigationLargeTitle) {
            UINavigationBar.appearance().largeTitleTextAttributes = [.font: large]
        }
        if let item = uiFont(.tabItem) {
            UITabBarItem.appearance().setTitleTextAttributes([.font: item], for: .normal)
            UITabBarItem.appearance().setTitleTextAttributes([.font: item], for: .selected)
        }
        if let segment = uiFont(.segment) {
            UISegmentedControl.appearance().setTitleTextAttributes([.font: segment], for: .normal)
        }
        if let selected = uiFont(.selectedSegment) {
            UISegmentedControl.appearance().setTitleTextAttributes([.font: selected], for: .selected)
        }
    }
}

extension ShellTextStyle {
    /// The SwiftUI text style of this name.
    var textStyle: Font.TextStyle {
        switch self {
        case .largeTitle: return .largeTitle
        case .title: return .title
        case .title2: return .title2
        case .title3: return .title3
        case .headline: return .headline
        case .body: return .body
        case .callout: return .callout
        case .subheadline: return .subheadline
        case .footnote: return .footnote
        case .caption: return .caption
        case .caption2: return .caption2
        }
    }

    /// The UIKit text style of this name (UIFontMetrics).
    var uiTextStyle: UIFont.TextStyle {
        switch self {
        case .largeTitle: return .largeTitle
        case .title: return .title1
        case .title2: return .title2
        case .title3: return .title3
        case .headline: return .headline
        case .body: return .body
        case .callout: return .callout
        case .subheadline: return .subheadline
        case .footnote: return .footnote
        case .caption: return .caption1
        case .caption2: return .caption2
        }
    }

    /// The system font of this text style (`Font.subheadline` and the others), as the shell used before Vazirmatn.
    var systemFont: Font {
        switch self {
        case .largeTitle: return .largeTitle
        case .title: return .title
        case .title2: return .title2
        case .title3: return .title3
        case .headline: return .headline
        case .body: return .body
        case .callout: return .callout
        case .subheadline: return .subheadline
        case .footnote: return .footnote
        case .caption: return .caption
        case .caption2: return .caption2
        }
    }
}

extension ShellFontWeight {
    /// The SwiftUI weight of this name.
    var fontWeight: Font.Weight {
        switch self {
        case .ultraLight: return .ultraLight
        case .thin: return .thin
        case .light: return .light
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        case .heavy: return .heavy
        case .black: return .black
        }
    }
}

extension Font {
    /// A text style of the shell, at a weight (the style's own when nil): the system text style (`.subheadline`,
    /// `.subheadline.weight(.semibold)`, …) in English, Arabic and Turkish; in Persian the Vazirmatn face of that
    /// weight at the style's default size, scaled by Dynamic Type as the style is.
    static func shell(_ style: ShellTextStyle, weight: ShellFontWeight? = nil) -> Font {
        if let spec = ShellFonts.typeface.spec(style, weight: weight) {
            return .custom(spec.face.postScriptName, size: CGFloat(spec.size), relativeTo: style.textStyle)
        }
        guard let weight else { return style.systemFont }
        return style.systemFont.weight(weight.fontWeight)
    }

    /// A text at a size the view scales itself (`@ScaledMetric`): the Vazirmatn face of [weight] at that size in
    /// Persian, else [system] unchanged.
    static func shell(fixedSize size: CGFloat, weight: ShellFontWeight, otherwise system: Font) -> Font {
        guard let face = ShellFonts.typeface.face(weight: weight) else { return system }
        return .custom(face.postScriptName, fixedSize: size)
    }
}

extension View {
    /// The shell's body font for texts that set none themselves: Vazirmatn's body in Persian; in the other languages
    /// nothing is set, so the system's defaults (body, and the controls' own fonts) stay as they were.
    @ViewBuilder func shellDefaultFont() -> some View {
        if ShellFonts.typeface == .vazirmatn {
            font(.shell(.body))
        } else {
            self
        }
    }
}
