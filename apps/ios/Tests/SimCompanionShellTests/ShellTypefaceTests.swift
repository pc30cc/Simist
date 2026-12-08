// Host tests of the shell's typeface (ShellTypeface.swift): Vazirmatn for Persian only, the text styles' default sizes
// and weights, the weight-to-file mapping, the UIKit bars' texts, and the four bundled files themselves: each is the
// TrueType file of Vazirmatn 33.003 whose PostScript name and weight are the ones the app asks for (a wrong name would
// silently fall back to the system font on the iPhone).

import Foundation
import SimCompanionShell
import Testing

private let fontsDir = shellRepoRoot.appendingPathComponent("apps/ios/App/SimCompanion")
    .appendingPathComponent(ShellFontFace.folder)

/// The parts of a TrueType file the test reads: the Windows English names and the OS/2 weight class.
private struct FontFile {
    let names: [Int: String]
    let weightClass: Int
    let sfntVersion: UInt32

    init?(_ data: Data) {
        let bytes = [UInt8](data)
        func u16(_ o: Int) -> Int? { o + 2 <= bytes.count ? Int(bytes[o]) << 8 | Int(bytes[o + 1]) : nil }
        func u32(_ o: Int) -> Int? {
            guard let hi = u16(o), let lo = u16(o + 2) else { return nil }
            return hi << 16 | lo
        }
        guard let version = u32(0), let count = u16(4) else { return nil }
        var tables: [String: Int] = [:]
        for i in 0..<count {
            let record = 12 + 16 * i
            guard record + 16 <= bytes.count, let offset = u32(record + 8) else { return nil }
            let tag = String(decoding: bytes[record..<record + 4], as: UTF8.self)
            tables[tag] = offset
        }
        guard let name = tables["name"], let os2 = tables["OS/2"],
              let nameCount = u16(name + 2), let storage = u16(name + 4), let weight = u16(os2 + 4) else { return nil }
        var names: [Int: String] = [:]
        for i in 0..<nameCount {
            let r = name + 6 + 12 * i
            guard let platform = u16(r), let language = u16(r + 4), let id = u16(r + 6), let length = u16(r + 8),
                  let offset = u16(r + 10) else { return nil }
            guard platform == 3, language == 0x409 else { continue }
            let start = name + storage + offset
            guard start + length <= bytes.count else { return nil }
            var units: [UInt16] = []
            var o = start
            while o + 1 < start + length {
                units.append(UInt16(bytes[o]) << 8 | UInt16(bytes[o + 1]))
                o += 2
            }
            names[id] = String(decoding: units, as: UTF16.self)
        }
        self.names = names
        weightClass = weight
        sfntVersion = UInt32(version)
    }
}

@Suite struct ShellTypefaceTests {
    @Test func vazirmatnForPersianOnly() {
        for language in ShellLanguage.allCases {
            #expect(ShellTypeface.of(language: language) == (language == .fa ? .vazirmatn : .system), "\(language)")
        }
        #expect(ShellTypeface.of(language: nil) == .system)
        #expect(ShellTypeface.of(localization: "fa") == .vazirmatn)
        #expect(ShellTypeface.of(localization: "fa-IR") == .vazirmatn)
        for other in ["en", "ar", "ar-EG", "tr", "Base", "ff", "ur", "de"] {
            #expect(ShellTypeface.of(localization: other) == .system, "\(other)")
        }
        #expect(ShellTypeface.of(localization: nil) == .system)
    }

    @Test func theTextStylesHaveTheirDefaultSizeAndWeight() {
        let sizes: [ShellTextStyle: Double] = [.largeTitle: 34, .title: 28, .title2: 22, .title3: 20, .headline: 17,
                                               .body: 17, .callout: 16, .subheadline: 15, .footnote: 13, .caption: 12,
                                               .caption2: 11]
        #expect(Set(sizes.keys) == Set(ShellTextStyle.allCases))
        for style in ShellTextStyle.allCases {
            #expect(style.defaultSize == sizes[style], "\(style)")
            #expect(style.defaultWeight == (style == .headline ? .semibold : .regular), "\(style)")
        }
    }

    @Test func eachWeightIsDrawnInTheNearestOfTheFourFiles() {
        let expected: [ShellFontWeight: ShellFontFace] = [
            .ultraLight: .regular, .thin: .regular, .light: .regular, .regular: .regular, .medium: .medium,
            .semibold: .semibold, .bold: .bold, .heavy: .bold, .black: .bold,
        ]
        #expect(Set(expected.keys) == Set(ShellFontWeight.allCases))
        for (weight, face) in expected {
            #expect(ShellFontFace.of(weight: weight) == face, "\(weight)")
            #expect(ShellTypeface.vazirmatn.face(weight: weight) == face, "\(weight)")
            #expect(ShellTypeface.system.face(weight: weight) == nil, "\(weight)")
        }
        #expect(Set(expected.values) == Set(ShellFontFace.allCases))
    }

    @Test func theSystemTypefaceKeepsTheTextStyles() {
        for style in ShellTextStyle.allCases {
            #expect(ShellTypeface.system.spec(style) == nil)
            for weight in ShellFontWeight.allCases {
                #expect(ShellTypeface.system.spec(style, weight: weight) == nil)
            }
        }
        for text in ShellBarText.allCases {
            #expect(text.spec(in: .system) == nil, "\(text)")
        }
    }

    @Test func vazirmatnTakesTheStylesSizeAndScalesWithIt() {
        for style in ShellTextStyle.allCases {
            let own = ShellTypeface.vazirmatn.spec(style)
            #expect(own == ShellFontSpec(face: ShellFontFace.of(weight: style.defaultWeight), size: style.defaultSize,
                                         style: style), "\(style)")
            for weight in ShellFontWeight.allCases {
                let spec = ShellTypeface.vazirmatn.spec(style, weight: weight)
                let expected = ShellFontSpec(face: ShellFontFace.of(weight: weight), size: style.defaultSize, style: style)
                #expect(spec == expected, "\(style) \(weight)")
            }
        }
        // The shell's own styles (ShellTheme.swift) and the common cases.
        #expect(ShellTypeface.vazirmatn.spec(.headline) == ShellFontSpec(face: .semibold, size: 17, style: .headline))
        #expect(ShellTypeface.vazirmatn.spec(.title3, weight: .semibold)
                == ShellFontSpec(face: .semibold, size: 20, style: .title3))
        #expect(ShellTypeface.vazirmatn.spec(.caption2, weight: .semibold)
                == ShellFontSpec(face: .semibold, size: 11, style: .caption2))
        #expect(ShellTypeface.vazirmatn.spec(.subheadline)
                == ShellFontSpec(face: .regular, size: 15, style: .subheadline))
        #expect(ShellTypeface.vazirmatn.spec(.footnote, weight: .bold)
                == ShellFontSpec(face: .bold, size: 13, style: .footnote))
        #expect(ShellTypeface.vazirmatn.spec(.headline, weight: .regular)
                == ShellFontSpec(face: .regular, size: 17, style: .headline))
    }

    @Test func theBarsTakeTheSystemsSizesAndWeightsInVazirmatn() {
        let expected: [ShellBarText: ShellFontSpec] = [
            .navigationTitle: ShellFontSpec(face: .semibold, size: 17, style: .headline),
            .navigationLargeTitle: ShellFontSpec(face: .bold, size: 34, style: .largeTitle),
            .tabItem: ShellFontSpec(face: .medium, size: 10, style: .caption2),
            .segment: ShellFontSpec(face: .regular, size: 13, style: .footnote),
            .selectedSegment: ShellFontSpec(face: .semibold, size: 13, style: .footnote),
        ]
        #expect(Set(expected.keys) == Set(ShellBarText.allCases))
        for (text, spec) in expected {
            #expect(text.spec(in: .vazirmatn) == spec, "\(text)")
            #expect(text.maximumSize >= text.size, "\(text)")
        }
        #expect(ShellBarText.navigationTitle.maximumSize == 23)
        #expect(ShellBarText.navigationLargeTitle.maximumSize == 40)
        #expect(ShellBarText.tabItem.maximumSize == 12)
        #expect(ShellBarText.segment.maximumSize == 19)
    }

    @Test func theAppBundlesTheFourFilesWithTheNamesItAsksFor() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: fontsDir.path).filter { !$0.hasPrefix(".") }
        #expect(Set(files) == Set(ShellFontFace.allCases.map(\.fileName)))
        let weights: [ShellFontFace: Int] = [.regular: 400, .medium: 500, .semibold: 600, .bold: 700]
        for face in ShellFontFace.allCases {
            let data = try Data(contentsOf: fontsDir.appendingPathComponent(face.fileName))
            guard let font = FontFile(data) else {
                Issue.record("\(face.fileName): not a readable TrueType file")
                continue
            }
            #expect(font.sfntVersion == 0x0001_0000, "\(face.fileName): TrueType outlines")
            #expect(font.names[6] == face.postScriptName,
                    "\(face.fileName): PostScript name \(font.names[6] ?? "none")")
            #expect((font.names[16] ?? font.names[1]) == "Vazirmatn", "\(face.fileName): family")
            #expect(font.names[5] == "Version 33.003", "\(face.fileName): \(font.names[5] ?? "no version")")
            #expect(font.weightClass == weights[face], "\(face.fileName): weight \(font.weightClass)")
        }
    }
}
