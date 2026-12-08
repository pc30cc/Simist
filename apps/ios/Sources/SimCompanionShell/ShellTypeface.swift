// The shell's typeface (owner request 2026-12-08: a good Persian font, the same in both apps). With the app's language
// Persian, the shell's texts are drawn in Vazirmatn 33.0.3 (SIL Open Font License 1.1; THIRD_PARTY_NOTICES), from four
// files the app bundles (App/SimCompanion/Fonts: Regular, Medium, SemiBold and Bold). English, Arabic and Turkish keep
// the system font. The app's language is fixed for a launch (`Bundle.main.preferredLocalizations`; iOS restarts the app
// when it changes in the Settings app), so the typeface is chosen once per launch.
//
// Pure values, tested on Linux (`ShellTypefaceTests`): which face, at which size, for which Dynamic Type text style and
// weight. The app registers the files and turns a `ShellFontSpec` into a SwiftUI font relative to its text style, so
// Dynamic Type still scales it (App/SimCompanion/Shell/Design/ShellFonts.swift); the UIKit bars (navigation titles, tab
// items, segmented controls) get the same faces through UIFontMetrics (`ShellBarText`). Nothing here draws.

/// The Dynamic Type text styles the shell uses (SwiftUI's `Font.TextStyle`), with their size and weight at the default
/// text size (Large), as Apple's Human Interface Guidelines list them for iOS.
public enum ShellTextStyle: String, CaseIterable, Sendable {
    case largeTitle
    case title
    case title2
    case title3
    case headline
    case body
    case callout
    case subheadline
    case footnote
    case caption
    case caption2

    /// Points at the default text size; Dynamic Type scales a custom font from here as it scales this style.
    public var defaultSize: Double {
        switch self {
        case .largeTitle: return 34
        case .title: return 28
        case .title2: return 22
        case .title3: return 20
        case .headline: return 17
        case .body: return 17
        case .callout: return 16
        case .subheadline: return 15
        case .footnote: return 13
        case .caption: return 12
        case .caption2: return 11
        }
    }

    /// The style's own weight: semibold for the headline, regular for every other style.
    public var defaultWeight: ShellFontWeight {
        self == .headline ? .semibold : .regular
    }
}

/// The font weights SwiftUI and UIKit name, lightest first.
public enum ShellFontWeight: String, CaseIterable, Sendable {
    case ultraLight
    case thin
    case light
    case regular
    case medium
    case semibold
    case bold
    case heavy
    case black
}

/// One of the four bundled Vazirmatn files. The raw value is both the file's name without ".ttf" and the PostScript
/// name inside it (`Font.custom`, `UIFont(name:size:)`); `ShellTypefaceTests` reads each file's name table to check.
public enum ShellFontFace: String, CaseIterable, Sendable {
    case regular = "Vazirmatn-Regular"
    case medium = "Vazirmatn-Medium"
    case semibold = "Vazirmatn-SemiBold"
    case bold = "Vazirmatn-Bold"

    /// The file's extension in the app bundle.
    public static let fileExtension = "ttf"
    /// The folder of the files in the source tree (apps/ios/App/SimCompanion/Fonts). Xcode copies them to the top of
    /// the app bundle; the app also looks in this folder of the bundle.
    public static let folder = "Fonts"

    public var postScriptName: String { rawValue }
    public var resourceName: String { rawValue }
    public var fileName: String { "\(rawValue).\(Self.fileExtension)" }

    /// The face drawn for a weight: the four files' own weights, lighter weights in Regular and heavier ones in Bold.
    public static func of(weight: ShellFontWeight) -> ShellFontFace {
        switch weight {
        case .ultraLight, .thin, .light, .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold, .heavy, .black: return .bold
        }
    }
}

/// A custom face at a size, scaled by Dynamic Type as `style` is.
public struct ShellFontSpec: Hashable, Sendable {
    public let face: ShellFontFace
    /// Points at the default text size.
    public let size: Double
    /// The text style whose Dynamic Type scaling the face follows.
    public let style: ShellTextStyle

    public init(face: ShellFontFace, size: Double, style: ShellTextStyle) {
        self.face = face
        self.size = size
        self.style = style
    }
}

/// The typeface of the shell's texts for one launch.
public enum ShellTypeface: String, CaseIterable, Sendable {
    /// The system font (San Francisco; the system's Arabic face for Arabic): the text styles themselves.
    case system
    /// Vazirmatn, the four bundled faces.
    case vazirmatn

    /// Vazirmatn for Persian only; the system font for English, Arabic, Turkish and anything else.
    public static func of(language: ShellLanguage?) -> ShellTypeface {
        language == .fa ? .vazirmatn : .system
    }

    /// From the app's localization (`Bundle.main.preferredLocalizations.first`, an lproj name).
    public static func of(localization: String?) -> ShellTypeface {
        of(language: ShellLanguage.of(localization: localization))
    }

    /// The face for a weight; nil with the system font.
    public func face(weight: ShellFontWeight) -> ShellFontFace? {
        switch self {
        case .system: return nil
        case .vazirmatn: return ShellFontFace.of(weight: weight)
        }
    }

    /// A text style at a weight (the style's own weight when nil), as a custom face at the style's default size; nil
    /// with the system font, where the app uses the text style itself.
    public func spec(_ style: ShellTextStyle, weight: ShellFontWeight? = nil) -> ShellFontSpec? {
        face(weight: weight ?? style.defaultWeight)
            .map { ShellFontSpec(face: $0, size: style.defaultSize, style: style) }
    }
}

/// The texts of the UIKit bars the shell cannot style from SwiftUI: navigation titles, tab items and the segments of a
/// segmented picker. Set through appearance proxies at launch, for the whole app, and only with Vazirmatn (the system
/// font needs nothing). Each starts at the system's own size and weight for that text and grows with Dynamic Type as
/// its text style does (UIFontMetrics), up to `maximumSize`: the bars keep their fixed height, and at the larger
/// accessibility sizes the system shows their texts in the large content viewer instead.
public enum ShellBarText: String, CaseIterable, Sendable {
    /// An inline navigation title.
    case navigationTitle
    /// A large navigation title.
    case navigationLargeTitle
    /// A tab item's title under its symbol.
    case tabItem
    /// A segment of a segmented picker.
    case segment
    /// The selected segment.
    case selectedSegment

    /// The text style UIFontMetrics scales the text by.
    public var style: ShellTextStyle {
        switch self {
        case .navigationTitle: return .headline
        case .navigationLargeTitle: return .largeTitle
        case .tabItem: return .caption2
        case .segment, .selectedSegment: return .footnote
        }
    }

    /// Points at the default text size: the system's own size for this text.
    public var size: Double {
        switch self {
        case .navigationTitle: return 17
        case .navigationLargeTitle: return 34
        case .tabItem: return 10
        case .segment, .selectedSegment: return 13
        }
    }

    /// The system's own weight for this text.
    public var weight: ShellFontWeight {
        switch self {
        case .navigationTitle, .selectedSegment: return .semibold
        case .navigationLargeTitle: return .bold
        case .tabItem: return .medium
        case .segment: return .regular
        }
    }

    /// The largest size the text grows to: its text style's size at the largest standard text size (xxxLarge; headline
    /// 23, large title 40, footnote 19), and 12 for a tab item, whose bar has the least room.
    public var maximumSize: Double {
        switch self {
        case .navigationTitle: return 23
        case .navigationLargeTitle: return 40
        case .tabItem: return 12
        case .segment, .selectedSegment: return 19
        }
    }

    /// The face and size in a typeface; nil with the system font (the bars keep their own).
    public func spec(in typeface: ShellTypeface) -> ShellFontSpec? {
        typeface.face(weight: weight).map { ShellFontSpec(face: $0, size: size, style: style) }
    }
}
