// Host tests of the shell's root choice (D17 UI, D21): the development screens stay the default on every plain or
// script launch; the product shell opens only for an explicit argument and never next to a script's argument.

import Foundation
import SimCompanionShell
import Testing

/// The repository root (this file is apps/ios/Tests/SimCompanionShellTests/AppSurfaceTests.swift).
let shellRepoRoot: URL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

private func surface(_ args: [String: String]) -> AppSurface {
    AppSurface.initial { args[$0] }
}

/// Every `-sc_…` token in the text (the iPhone launch arguments a script passes), without the dash.
func launchArgumentTokens(in text: String) -> Set<String> {
    var found: Set<String> = []
    let chars = Array(text.unicodeScalars)
    var i = 0
    while i + 4 <= chars.count {
        if chars[i] == "-", chars[i + 1] == "s", chars[i + 2] == "c", chars[i + 3] == "_" {
            var j = i + 4
            var token = "sc_"
            while j < chars.count, ("a"..."z").contains(chars[j]) || ("0"..."9").contains(chars[j]) || chars[j] == "_" {
                token.unicodeScalars.append(chars[j])
                j += 1
            }
            if token.count > 3 { found.insert(token) }
            i = j
        } else {
            i += 1
        }
    }
    return found
}

@Suite struct AppSurfaceTests {
    @Test func aPlainLaunchOpensTheDevelopmentScreens() {
        #expect(surface([:]) == .development)
        #expect(AppSurface.sessionTab == 1)
    }

    @Test func onlyTheExplicitArgumentsOpenTheShell() {
        #expect(surface(["sc_ui": "product"]) == .shell(.live))
        #expect(surface(["sc_ui_demo": "YES"]) == .shell(.sample))
        #expect(surface(["sc_ui_demo": "yes"]) == .shell(.sample))
        #expect(surface(["sc_ui_demo": "1"]) == .shell(.sample))
        #expect(surface(["sc_ui_demo": "NO"]) == .development)
        #expect(surface(["sc_ui_demo": ""]) == .development)
        #expect(surface(["sc_ui": "Product"]) == .development)
        #expect(surface(["sc_ui": "development"]) == .development)
        #expect(surface(["sc_ui": ""]) == .development)
        // The sample phone wins when both are given (it has no command path).
        #expect(surface(["sc_ui": "product", "sc_ui_demo": "YES"]) == .shell(.sample))
    }

    @Test func everyDevelopmentArgumentForcesTheDevelopmentScreens() {
        #expect(AppSurface.developmentKeys.count >= 16)
        #expect(!AppSurface.developmentKeys.contains(AppSurface.uiKey))
        #expect(!AppSurface.developmentKeys.contains(AppSurface.sampleKey))
        for key in AppSurface.developmentKeys {
            #expect(surface([key: "session", "sc_ui": "product"]) == .development, "\(key)")
            #expect(surface([key: "YES", "sc_ui_demo": "YES"]) == .development, "\(key)")
            // An empty value is still a present argument.
            #expect(surface([key: "", "sc_ui": "product"]) == .development, "\(key)")
        }
        #expect(surface(["sc_link_mode": "session", "sc_ui": "product"]) == .development)
        #expect(surface(["sc_link_mode": "lt1soak", "sc_ui_demo": "YES"]) == .development)
        #expect(surface(["sc_pairing_scan": "SCPB:x", "sc_ui": "product"]) == .development)
        // Review R3-DEV-1: the start-delay probe (main 257be67) runs no link session; the shell's pair step would start one.
        #expect(surface(["sc_start_delay_probe": "front", "sc_ui": "product"]) == .development)
        #expect(surface(["sc_start_delay_probe": "background", "sc_ui_demo": "YES"]) == .development)
        #expect(!AppSurface.offersPreview { ["sc_start_delay_probe": "front"][$0] })
    }

    /// Review R2-DEV-1: a script or lab launch never offers the Preview tab, so it cannot swap the development TabView
    /// (and the LT1 tab's test in it) for the shell; a plain launch and the shell's own arguments do.
    @Test func thePreviewTabIsOfferedOnlyWithoutADevelopmentArgument() {
        func offers(_ args: [String: String]) -> Bool { AppSurface.offersPreview { args[$0] } }
        #expect(offers([:]))
        #expect(offers(["sc_ui": "product"]))
        #expect(offers(["sc_ui_demo": "YES"]))
        for key in AppSurface.developmentKeys {
            #expect(!offers([key: "YES"]), "\(key)")
            #expect(!offers([key: ""]), "\(key)") // an empty value is still a present argument
            // Whenever the Preview tab is gone, the launch opened the development screens.
            #expect(surface([key: "YES"]) == .development, "\(key)")
        }
        #expect(!offers(["sc_link_mode": "lt1soak"]))
        #expect(!offers(["sc_lab_tools": "YES"]))
        #expect(!offers(["sc_link_mode": "lt1soak", "sc_ui_demo": "YES"]))
    }

    /// Every iPhone launch argument a run script passes (`-sc_…` in scripts/mac/*.sh) must force the development
    /// screens, so that no script launch can land on the shell.
    @Test func everyScriptLaunchArgumentIsADevelopmentKey() throws {
        let dir = shellRepoRoot.appendingPathComponent("scripts/mac")
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".sh") }.sorted()
        #expect(names.count >= 20)
        var tokens: Set<String> = []
        for name in names {
            let text = try String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)
            tokens.formUnion(launchArgumentTokens(in: text))
        }
        // Not vacuous: the scripts launch the app with these today.
        for known in ["sc_link_mode", "sc_pairing_scan", "sc_pairing_unpair", "sc_link_unauthenticated"] {
            #expect(tokens.contains(known), "\(known) no longer found in scripts/mac/*.sh")
        }
        let missing = tokens.subtracting(AppSurface.developmentKeys).sorted()
        #expect(missing.isEmpty, "script launch arguments not in AppSurface.developmentKeys: \(missing)")
        for token in tokens {
            #expect(surface([token: "x", "sc_ui": "product"]) == .development, "\(token)")
        }
    }

    /// Every `sc_…` argument the development screens read (`forKey: "sc_…"` in apps/ios/App) forces them too, so a
    /// hand-typed development launch cannot land on the shell either.
    @Test func everyArgumentTheDevelopmentScreensReadIsADevelopmentKey() throws {
        let app = shellRepoRoot.appendingPathComponent("apps/ios/App")
        guard let walker = FileManager.default.enumerator(atPath: app.path) else {
            Issue.record("cannot list \(app.path)")
            return
        }
        var keys: Set<String> = []
        for case let rel as String in walker where rel.hasSuffix(".swift") {
            let text = try String(contentsOf: app.appendingPathComponent(rel), encoding: .utf8)
            for part in text.components(separatedBy: "forKey: \"").dropFirst() {
                guard let end = part.firstIndex(of: "\"") else { continue }
                let key = String(part[..<end])
                if key.hasPrefix("sc_") { keys.insert(key) }
            }
        }
        for known in ["sc_link_mode", "sc_lab_tools", "sc_noise_psk", "sc_l2cap_probe_echo"] {
            #expect(keys.contains(known), "\(known) no longer read in apps/ios/App")
        }
        let missing = keys.subtracting(AppSurface.developmentKeys).subtracting([AppSurface.uiKey, AppSurface.sampleKey])
        #expect(missing.isEmpty, "development arguments not in AppSurface.developmentKeys: \(missing.sorted())")
    }

    @Test func theTokenScannerReadsLaunchLines() {
        let line = "xcrun devicectl device process launch --device X --terminate-existing $APP -- -sc_link_mode session "
            + "-sc_pairing_scan \"$QR\" --ez sc_pairing_open true -e sc_tab 1"
        #expect(launchArgumentTokens(in: line) == ["sc_link_mode", "sc_pairing_scan"])
    }
}
