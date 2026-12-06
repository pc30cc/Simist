// Host tests of the shell's Settings logic (step U10; D17-UI-PLAN.md section 8): the Settings rows and their order,
// the developer row only in debug builds and the sample phone's row only in the live shell; the three "Not yet" rows;
// the copied-data delete, refused during a call or while an operation is in flight and followed by a refresh only when
// linked; Help's connection check (round trip only while linked, one next step per link status); the notification
// words; and the seven languages by their own names, the same as the app's lproj folders.

import Foundation
import SimCompanionCommands
import SimCompanionProtocol
import SimCompanionShell
import Testing

@Suite struct SettingsRowsTests {
    @Test func rowsInOrderDeveloperOnlyInDebugSamplePhoneOnlyLive() {
        #expect(SettingsPage.rows(sample: false, debug: true)
                == [.simCards, .copiedData, .general, .samplePhone, .tour, .help, .about, .developer])
        #expect(SettingsPage.rows(sample: false, debug: false)
                == [.simCards, .copiedData, .general, .samplePhone, .tour, .help, .about])
        #expect(SettingsPage.rows(sample: true, debug: true)
                == [.simCards, .copiedData, .general, .tour, .help, .about, .developer])
        #expect(!SettingsPage.rows(sample: true, debug: false).contains(.developer))
        // The card and the licences are pages, never rows of their own.
        for sample in [false, true] {
            for debug in [false, true] {
                let rows = SettingsPage.rows(sample: sample, debug: debug)
                #expect(!rows.contains(.androidPhone) && !rows.contains(.licences))
                #expect(Set(rows).count == rows.count)
            }
        }
    }

    @Test func everyPageHasItsOwnTitleSymbolAndTile() {
        let pages = SettingsPage.allCases
        #expect(Set(pages.map(\.title)).count == pages.count)
        #expect(pages.allSatisfy { !$0.symbol.isEmpty })
        // The Android phone is never drawn as an iPhone; no symbol points left or right (RTL).
        #expect(SettingsPage.androidPhone.symbol == "smartphone")
        #expect(pages.allSatisfy { !$0.symbol.contains("iphone") && !$0.symbol.hasSuffix(".left") && !$0.symbol.hasSuffix(".right") })
        #expect(pages.allSatisfy { $0.title.placeholders.isEmpty && ($0.detail?.placeholders.isEmpty ?? true) })
        #expect(pages.filter(\.opensPage) == [.androidPhone, .simCards, .copiedData, .general, .help, .about, .licences])
        #expect(SettingsPage.developer.title == .developerScreens && SettingsPage.developer.detail == .developerScreensDetail)
    }

    @Test func onlyThreeNotYetRowsEachWithAReason() {
        #expect(ShellFeature.settingsNotYet == [.callAudioOnIPhone, .chooseWhatToCopy, .privateMessagePreviews])
        let contexts: [FeatureContext] = [.sample, .live(linked: true, served: []), .live(linked: false, served: nil),
                                          .live(linked: true, served: Set(allCatalogueFeatures))]
        for c in contexts {
            for f in ShellFeature.settingsNotYet {
                #expect(f.availability(c) == .notYet, "\(f) \(c)")
                #expect(f.reason(.notYet) != nil, "\(f)")
                #expect(f.isListedInUI && f.title != nil)
            }
        }
        // Nothing left out of the UI is listed on the Settings page.
        #expect(ShellFeature.settingsNotYet.allSatisfy { $0.isListedInUI })
    }
}

@Suite struct DeleteCopiesTests {
    private let now: UInt64 = 1_000_000

    private func op(_ phase: OperationPhase, dueIn ms: Int64) -> OperationSnapshot {
        OperationSnapshot(phase: phase, finalDeadlineMs: UInt64(Int64(now) + ms))
    }

    @Test func allowedWithNothingUnderWayAndRefreshOnlyWhenLinked() {
        #expect(DeleteCopies.decide(liveCalls: 0, dialing: false, operations: [], nowMs: now, linked: true)
                == .allowed(refreshAfter: true))
        #expect(DeleteCopies.decide(liveCalls: 0, dialing: false, operations: [], nowMs: now, linked: false)
                == .allowed(refreshAfter: false))
        #expect(DeleteCopiesDecision.allowed(refreshAfter: true).reason == nil)
    }

    @Test func refusedDuringALiveOrDiallingCall() {
        #expect(DeleteCopies.decide(liveCalls: 1, dialing: false, operations: [], nowMs: now, linked: true)
                == .refused(.copiedRefusedCall))
        #expect(DeleteCopies.decide(liveCalls: 0, dialing: true, operations: [], nowMs: now, linked: true)
                == .refused(.copiedRefusedCall))
        #expect(DeleteCopies.decide(liveCalls: 2, dialing: true, operations: [op(.sending, dueIn: 5_000)], nowMs: now,
                                    linked: false).reason == .copiedRefusedCall)
    }

    @Test func refusedWhileAnOperationWaitsForItsOutcome() {
        for phase: OperationPhase in [.sending, .accepted, .submitted, .sentReported] {
            #expect(DeleteCopies.decide(liveCalls: 0, dialing: false, operations: [op(.completed, dueIn: 9_000), op(phase, dueIn: 1)],
                                        nowMs: now, linked: true) == .refused(.copiedRefusedInFlight), "\(phase)")
            // Past its final deadline it no longer blocks the delete (no delivery report may ever come).
            #expect(!DeleteCopies.isInFlight(op(phase, dueIn: 0), nowMs: now), "\(phase)")
            #expect(DeleteCopies.decide(liveCalls: 0, dialing: false, operations: [op(phase, dueIn: -1)], nowMs: now, linked: true)
                    == .allowed(refreshAfter: true), "\(phase)")
        }
    }

    @Test func settledOperationsNeverBlock() {
        let settled: [OperationPhase] = [.deliveryReported, .completed, .failed(.busy), .refused(.roleNotHeld), .outcomeUnknown,
                                         .noAnswer, .notSent(.notConnected)]
        let ops = settled.map { op($0, dueIn: 60_000) }
        #expect(ops.allSatisfy { !DeleteCopies.isInFlight($0, nowMs: now) })
        #expect(DeleteCopies.decide(liveCalls: 0, dialing: false, operations: ops, nowMs: now, linked: false)
                == .allowed(refreshAfter: false))
    }

    @Test func theReasonsAreShellTextsWithoutArguments() {
        for key: ShellKey in [.copiedRefusedCall, .copiedRefusedInFlight] {
            #expect(key.placeholders.isEmpty && !key.isPlural)
        }
        #expect(DeleteCopiesDecision.refused(.copiedRefusedInFlight).reason == .copiedRefusedInFlight)
    }
}

@Suite struct ConnectionCheckTests {
    private let served = FeatureContext.live(linked: true, served: [.smsSync, .callLogSync, .contactsSync])

    @Test func roundTripOnlyWhileLinked() {
        let linked = ConnectionCheck.of(status: .linked, badge: .linked, context: served, roundTripMs: 41.6)
        #expect(linked.roundTripMs == 42)
        #expect(ConnectionCheck.of(status: .linked, badge: .linked, context: served, roundTripMs: nil).roundTripMs == nil)
        #expect(ConnectionCheck.of(status: .linked, badge: .linked, context: served, roundTripMs: -.infinity).roundTripMs == nil)
        for status in CompanionStatus.allCases where status != .linked {
            let check = ConnectionCheck.of(status: status, badge: .notLinked, context: .live(linked: false, served: nil),
                                           roundTripMs: 30)
            #expect(check.roundTripMs == nil, "\(status)")
        }
        // The sample phone has no link: no status, no round trip.
        let sample = ConnectionCheck.of(status: nil, badge: .sample, context: .sample, roundTripMs: 30)
        #expect(sample.status == nil && sample.roundTripMs == nil && sample.next == .note(.helpNextSample))
    }

    @Test func oneNextStepPerStatus() {
        func next(_ s: CompanionStatus, _ c: FeatureContext = .live(linked: false, served: nil)) -> ConnectionNextStep {
            ConnectionCheck.of(status: s, badge: s == .linked ? .linked : .notLinked, context: c, roundTripMs: nil).next
        }
        #expect(next(.bluetoothNotAllowed) == .action(.openSettings))
        #expect(next(.notPaired) == .action(.pairNow))
        #expect(next(.pairAgain) == .action(.pairAgain))
        #expect(next(.unpairedOnAndroid) == .action(.pairAgain))
        #expect(next(.linkStopped) == .developmentScreens(.recoveryStartOnDevelopmentScreens))
        #expect(next(.pairing) == .note(.pairWaitingDetail))
        #expect(next(.linkNotUsable) == .note(.helpNextUpdate))
        #expect(next(.looking) == .note(.helpNextWaitLooking))
        #expect(next(.reconnecting) == .note(.helpNextWaitLooking))
        #expect(next(.cannotReach) == .note(.helpNextChecklist))
        #expect(next(.linked, served) == .note(.helpNextNone))
        // Linked before the first status: wait, never "nothing to do".
        #expect(next(.linked, .live(linked: true, served: nil)) == .note(.helpNextWaitStatus))
    }

    @Test func sharesListIsTheReadyListWithItsAvailability() {
        let check = ConnectionCheck.of(status: .linked, badge: .linked, context: served, roundTripMs: 12)
        #expect(check.features.map(\.feature) == ShellFeature.readyList)
        for line in check.features {
            #expect(line.availability == line.feature.availability(served), "\(line.feature)")
        }
        // Call audio on this iPhone stays "Not yet" here too.
        #expect(check.features.first { $0.feature == .callAudioOnIPhone }?.availability == .notYet)
    }
}

@Suite struct GeneralPageTests {
    @Test func notificationWordsAreDistinctWithATone() {
        let all = NotificationAccess.allCases
        #expect(Set(all.map(\.word)).count == all.count)
        #expect(NotificationAccess.allowed.tone == .success && NotificationAccess.off.tone == .warning)
        #expect(all.allSatisfy { $0.word.placeholders.isEmpty })
    }

    @Test func theSevenLanguagesAreTheAppsLprojFoldersByTheirOwnNames() throws {
        #expect(ShellLanguage.allCases.map(\.rawValue) == shellLanguages)
        let app = shellRepoRoot.appendingPathComponent("apps/ios/App/SimCompanion")
        let folders = try FileManager.default.contentsOfDirectory(atPath: app.path)
            .filter { $0.hasSuffix(".lproj") }.map { String($0.dropLast(".lproj".count)) }
        #expect(Set(folders) == Set(shellLanguages))
        #expect(ShellLanguage.allCases.map(\.endonym)
                == ["English", "العربية (مصر)", "简体中文", "Bahasa Indonesia", "فارسی", "Türkçe", "اردو"])
        #expect(ShellLanguage.allCases.filter(\.isRightToLeft) == [.ar, .fa, .ur])
    }

    @Test func theAppLanguageIsReadFromItsLocalization() {
        #expect(ShellLanguage.of(localization: "fa") == .fa)
        #expect(ShellLanguage.of(localization: "zh-Hans") == .zhHans)
        #expect(ShellLanguage.of(localization: "zh_Hans") == .zhHans)
        #expect(ShellLanguage.of(localization: "ar-EG") == .ar)
        #expect(ShellLanguage.of(localization: "Base") == nil)
        #expect(ShellLanguage.of(localization: "de") == nil)
        #expect(ShellLanguage.of(localization: nil) == nil)
        // "id" is a prefix of no other language, and "en" does not catch "eo".
        #expect(ShellLanguage.of(localization: "eo") == nil)
    }
}

@Suite struct TourEntryTests {
    @Test func theTourIsOfferedFromSettingsAndHelpWithItsOwnTexts() {
        #expect(SettingsPage.tour.title == .settingsTour)
        #expect(SettingsPage.rows(sample: false, debug: false).contains(.tour))
        #expect(SettingsPage.rows(sample: true, debug: false).contains(.tour))
        let keys: [ShellKey] = [.actionTakeTour, .helpTourAgain, .settingsTour]
        #expect(Set(keys).count == keys.count && keys.allSatisfy { $0.placeholders.isEmpty })
        // Not tour step texts: the tour's own keys stay exactly TourScript's.
        #expect(keys.allSatisfy { !TourScript.keys.contains($0) })
    }
}

/// Every catalogue feature (the protocol's enum without its unspecified case).
private let allCatalogueFeatures = SCv1_CatalogueFeature.allCases.filter { $0 != .unspecified }
