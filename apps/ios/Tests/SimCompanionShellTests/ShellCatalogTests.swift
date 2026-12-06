// Host tests of the product shell's string tables (step U4; docs/l10n/STYLE.md section 9, COPY-RULES.md section 10):
// every ShellKey in all seven languages (Shell.strings for text, Shell.stringsdict for counts), the registry's
// placeholders in English and the same placeholders in every translation and plural form, each language's CLDR plural
// categories, the app name never translated, the permission texts (InfoPlist.strings) equal to project.yml in English,
// and the five generated development tables equal to the English one. The tables are read from the repository
// (#filePath) with PropertyListSerialization, the parser Foundation uses for .strings files, so this runs on Linux.
// scripts/check-l10n.py --ios checks the same files more strictly (syntax, headers, ledger, letters, direction).

import Foundation
import SimCompanionPhone
import SimCompanionProtocol
import SimCompanionShell
import Testing

/// The seven lproj folders of the shell (English source first).
let shellLanguages = ["en", "ar", "zh-Hans", "id", "fa", "tr", "ur"]

/// The CLDR plural categories of each language (Shell.stringsdict).
let shellPluralCategories: [String: Set<String>] = [
    "en": ["one", "other"], "ar": ["zero", "one", "two", "few", "many", "other"], "zh-Hans": ["other"],
    "id": ["other"], "fa": ["one", "other"], "tr": ["one", "other"], "ur": ["one", "other"],
]

private let appDir = shellRepoRoot.appendingPathComponent("apps/ios/App/SimCompanion")

private func tableURL(_ lang: String, _ file: String) -> URL {
    appDir.appendingPathComponent("\(lang).lproj").appendingPathComponent(file)
}

/// A .strings file as Foundation reads it: key → value.
func readStringsFile(_ url: URL) throws -> [String: String] {
    let data = try Data(contentsOf: url)
    let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
    return try #require(plist as? [String: String], "\(url.lastPathComponent) is not a key → text table")
}

/// The Shell.strings table of one language.
func shellStrings(_ lang: String) throws -> [String: String] {
    try readStringsFile(tableURL(lang, "Shell.strings"))
}

/// The Shell.stringsdict entries of one language: key → entry dictionary.
func shellPlurals(_ lang: String) throws -> [String: [String: Any]] {
    let data = try Data(contentsOf: tableURL(lang, "Shell.stringsdict"))
    let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
    let dict = try #require(plist as? [String: Any], "Shell.stringsdict (\(lang)) is not a dictionary")
    var out: [String: [String: Any]] = [:]
    for (k, v) in dict { out[k] = try #require(v as? [String: Any], "\(lang): \(k) is not an entry") }
    return out
}

/// The text of a key in one language, as the shell will look it up (Shell.strings; a plural key gives its "other"
/// form). A missing key reads as its raw key, which the catalogue tests below fail on.
func shellText(_ lang: String) throws -> (ShellKey) -> String {
    let strings = try shellStrings(lang)
    let plurals = try shellPlurals(lang)
    return { key in
        if key.isPlural, let v = plurals[key.rawValue]?["count"] as? [String: Any], let other = v["other"] as? String {
            return other
        }
        return strings[key.rawValue] ?? key.rawValue
    }
}

/// The positional arguments of a value, in order (`%1$@`, `%2$lld`); `%%` is not one.
private func arguments(_ value: String) -> [String] {
    let re = try! NSRegularExpression(pattern: #"%(?:%|[0-9]+\$(?:@|lld))"#)
    let ns = value as NSString
    return re.matches(in: value, range: NSRange(location: 0, length: ns.length))
        .map { ns.substring(with: $0.range) }
        .filter { $0 != "%%" }
}

/// Every `%` that is not a positional argument or `%%`.
private func strayPercent(_ value: String) -> Bool {
    value.replacingOccurrences(of: #"%(?:%|[0-9]+\$(?:@|lld))"#, with: "", options: .regularExpression).contains("%")
}

/// `INFOPLIST_KEY_<name>: "<text>"` lines of apps/ios/project.yml.
private func projectUsageTexts() throws -> [String: String] {
    let text = try String(contentsOf: shellRepoRoot.appendingPathComponent("apps/ios/project.yml"), encoding: .utf8)
    var out: [String: String] = [:]
    for line in text.split(separator: "\n") {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("INFOPLIST_KEY_"), let colon = t.firstIndex(of: ":") else { continue }
        let name = String(t[t.index(t.startIndex, offsetBy: "INFOPLIST_KEY_".count)..<colon])
        let rest = t[t.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        guard rest.hasPrefix("\""), rest.hasSuffix("\""), rest.count >= 2 else { continue }
        out[name] = String(rest.dropFirst().dropLast())
    }
    return out
}

@Suite struct ShellCatalogTests {
    @Test func everyShellKeyIsInAllSevenLanguagesAndNothingElse() throws {
        let text = Set(ShellKey.allCases.filter { !$0.isPlural }.map(\.rawValue))
        let counts = Set(ShellKey.allCases.filter(\.isPlural).map(\.rawValue))
        #expect(!counts.isEmpty)
        #expect(text.isDisjoint(with: counts))
        for lang in shellLanguages {
            let strings = try shellStrings(lang)
            let plurals = try shellPlurals(lang)
            #expect(Set(strings.keys) == text, "\(lang): Shell.strings keys: missing \(text.subtracting(strings.keys).sorted()), extra \(Set(strings.keys).subtracting(text).sorted())")
            #expect(Set(plurals.keys) == counts, "\(lang): Shell.stringsdict keys")
            for (k, v) in strings {
                #expect(!v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(lang): \(k) is empty")
            }
        }
    }

    @Test func englishCarriesTheRegistrysPlaceholdersAndEveryLanguageTheSame() throws {
        let en = try shellStrings("en")
        for key in ShellKey.allCases where !key.isPlural {
            let value = try #require(en[key.rawValue], "\(key.rawValue)")
            #expect(arguments(value) == key.placeholders, "en: \(key.rawValue)")
            #expect(!strayPercent(value), "en: \(key.rawValue)")
        }
        for lang in shellLanguages where lang != "en" {
            let table = try shellStrings(lang)
            for key in ShellKey.allCases where !key.isPlural {
                let value = try #require(table[key.rawValue], "\(lang): \(key.rawValue)")
                // The order may change with the sentence; the set of arguments may not.
                #expect(arguments(value).sorted() == key.placeholders.sorted(), "\(lang): \(key.rawValue)")
                #expect(!strayPercent(value), "\(lang): \(key.rawValue)")
            }
        }
    }

    @Test func pluralEntriesHaveEachLanguagesCategories() throws {
        for lang in shellLanguages {
            for (k, entry) in try shellPlurals(lang) {
                let key = try #require(ShellKey(rawValue: k))
                #expect(entry["NSStringLocalizedFormatKey"] as? String == "%1$#@count@", "\(lang): \(k)")
                let variable = try #require(entry["count"] as? [String: Any], "\(lang): \(k)")
                #expect(variable["NSStringFormatSpecTypeKey"] as? String == "NSStringPluralRuleType", "\(lang): \(k)")
                #expect(variable["NSStringFormatValueTypeKey"] as? String == "lld", "\(lang): \(k)")
                let forms = variable.filter { !$0.key.hasPrefix("NSString") }
                #expect(Set(forms.keys) == shellPluralCategories[lang], "\(lang): \(k)")
                for (category, form) in forms {
                    let text = try #require(form as? String, "\(lang): \(k).\(category)")
                    #expect(!text.trimmingCharacters(in: .whitespaces).isEmpty, "\(lang): \(k).\(category)")
                    #expect(arguments(text) == key.placeholders, "\(lang): \(k).\(category)")
                    #expect(!strayPercent(text), "\(lang): \(k).\(category)")
                }
            }
        }
    }

    @Test func theAppNameIsNeverTranslated() throws {
        for lang in shellLanguages {
            #expect(try shellStrings(lang)[ShellKey.appName.rawValue] == "SIM Companion", "\(lang)")
        }
    }

    @Test func translationsAreMarkedAsDraftsAndEnglishIsNot() throws {
        for lang in shellLanguages {
            for file in ["Shell.strings", "Shell.stringsdict", "InfoPlist.strings"] {
                let text = try String(contentsOf: tableURL(lang, file), encoding: .utf8)
                let marked = text.contains("machine-drafted for D17, NEEDS NATIVE REVIEW (\(lang))")
                #expect(marked == (lang != "en"), "\(lang): \(file)")
            }
        }
    }

    @Test func permissionTextsAreBluetoothAndCameraAndEnglishEqualsTheProject() throws {
        let project = try projectUsageTexts()
        let keys: Set = ["NSBluetoothAlwaysUsageDescription", "NSCameraUsageDescription"]
        for lang in shellLanguages {
            let table = try readStringsFile(tableURL(lang, "InfoPlist.strings"))
            // The display name ("SIM Companion (dev)") is never localized; the microphone text waits for its review.
            #expect(Set(table.keys) == keys, "\(lang)")
            for (k, v) in table { #expect(!v.isEmpty, "\(lang): \(k)") }
            if lang == "en" {
                for k in keys { #expect(table[k] == project[k], "\(k)") }
            }
        }
        #expect(project["CFBundleDisplayName"] == "SIM Companion (dev)")
    }

    @Test func theGeneratedDevelopmentTablesAreEnglishCopies() throws {
        // The development screens are English by design; en and fa stay byte-identical (contract check), and the
        // five new lproj folders carry an English copy under a header that says so (scripts/l10n.py sync-dev).
        let en = try readStringsFile(tableURL("en", "Localizable.strings"))
        #expect(!en.isEmpty)
        #expect(try readStringsFile(tableURL("fa", "Localizable.strings")).count == en.count)
        let enBytes = try Data(contentsOf: tableURL("en", "Localizable.strings"))
        for lang in ["ar", "zh-Hans", "id", "tr", "ur"] {
            let url = tableURL(lang, "Localizable.strings")
            #expect(try readStringsFile(url) == en, "\(lang)")
            let text = try String(contentsOf: url, encoding: .utf8)
            #expect(text.hasPrefix("/* development screens, English by design, generated; do not translate"), "\(lang)")
            #expect(try Data(contentsOf: url).suffix(enBytes.count) == enBytes, "\(lang)")
        }
    }

    @MainActor @Test func theSamplePhoneBuildsInEveryLanguage() throws {
        let now: UInt64 = 1_800_000_000_000
        func counts(_ text: @escaping (ShellKey) -> String) -> [Int] {
            let src = DemoShellSource(nowMs: now, text: text)
            let ctx = src.listContext(region: nil)
            let d = DemoDataset(nowMs: now, text: text)
            return [RecentsPresenter().list(src.store, context: ctx).rows.count,
                    ThreadListPresenter().list(src.store, context: ctx).rows.count,
                    ContactsPresenter().sections(src.store, context: ctx).rows.reduce(0) { $0 + $1.rows.count },
                    d.texts.count, d.numbers.count]
        }
        let enText = try shellText("en")
        let english = DemoDataset(nowMs: now, text: enText)
        let enCounts = counts(enText)
        #expect(enCounts[0] == 8 && enCounts[1] == 5)
        for lang in shellLanguages {
            let text = try shellText(lang)
            let d = DemoDataset(nowMs: now, text: text)
            #expect(counts(text) == enCounts, "\(lang)")
            #expect(d.numbers == english.numbers, "\(lang)") // numbers are not translated
            #expect(d.texts.allSatisfy { !$0.isEmpty && !$0.contains("demo.") }, "\(lang)")
            #expect(d.texts.contains { $0.contains("\u{2066}" + DemoDataset.sampleCode + "\u{2069}") }, "\(lang)")
            if lang != "en" { #expect(text(.demoContactA) != enText(.demoContactA), "\(lang)") }
        }
    }
}
