// Host tests of the shell's Settings logic (step U10; D17-UI-PLAN.md section 8): the Settings rows and their order,
// the developer row only in debug builds, the sample phone's row only in the live shell and the sample call preview's
// row only in the sample phone (U11); the three "Not yet" rows;
// the copied-data delete, refused during a call or while an operation is in flight and followed by a refresh only when
// linked, and when such a refusal ends by itself; Help's connection check (round trip only while linked, one next step
// per link status, "nothing to do" only when nothing is "Not shared"); the notification
// words; and the four languages (owner decision D34) by their own names, the same as the app's lproj folders.

import Foundation
import SimCompanionCommands
import SimCompanionPhone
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
                == [.simCards, .copiedData, .general, .sampleCall, .tour, .help, .about, .developer])
        #expect(!SettingsPage.rows(sample: true, debug: false).contains(.developer))
        // The sample call preview only in the sample phone; the sample phone's own row only in the live shell.
        for debug in [false, true] {
            #expect(SettingsPage.rows(sample: true, debug: debug).contains(.sampleCall))
            #expect(!SettingsPage.rows(sample: true, debug: debug).contains(.samplePhone))
            #expect(!SettingsPage.rows(sample: false, debug: debug).contains(.sampleCall))
        }
        #expect(SettingsPage.sampleCall.title == .sampleCallOpen && SettingsPage.sampleCall.detail == .sampleCallOpenDetail)
        #expect(!SettingsPage.sampleCall.opensPage)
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

    @Test func aRefusalForOperationsInFlightEndsAtTheFirstFinalDeadline() {
        // A sent SMS (sentReported) waits for its delivery report until its final deadline; nothing in the command
        // client changes then, so the page waits for this (U10 review R2).
        let sms = op(.sentReported, dueIn: 200_000)
        #expect(DeleteCopies.recheck(operations: [sms], nowMs: now)
                == DeleteCopiesRecheck(deadlineMs: now + 200_000, inMs: 200_000))
        // The first deadline among those in flight; settled and past ones do not count.
        let ops = [sms, op(.accepted, dueIn: 25_000), op(.completed, dueIn: 1_000), op(.submitted, dueIn: -5)]
        #expect(DeleteCopies.recheck(operations: ops, nowMs: now) == DeleteCopiesRecheck(deadlineMs: now + 25_000, inMs: 25_000))
        // At the deadline the delete is allowed and there is nothing left to wait for.
        #expect(DeleteCopies.decide(liveCalls: 0, dialing: false, operations: [sms], nowMs: now + 200_000, linked: true)
                == .allowed(refreshAfter: true))
        #expect(DeleteCopies.recheck(operations: [sms], nowMs: now + 200_000) == nil)
        #expect(DeleteCopies.recheck(operations: [], nowMs: now) == nil)
        #expect(DeleteCopies.recheck(operations: [op(.deliveryReported, dueIn: 60_000)], nowMs: now) == nil)
        // A recheck exists exactly when operations in flight refuse the delete, and it is always in the future.
        for phase: OperationPhase in [.sending, .accepted, .submitted, .sentReported, .completed, .noAnswer] {
            for due: Int64 in [-1, 0, 1, 9_000] {
                let o = [op(phase, dueIn: due)]
                let refused = DeleteCopies.decide(liveCalls: 0, dialing: false, operations: o, nowMs: now, linked: true)
                    == .refused(.copiedRefusedInFlight)
                let recheck = DeleteCopies.recheck(operations: o, nowMs: now)
                #expect(refused == (recheck != nil), "\(phase) \(due)")
                #expect(recheck.map { $0.inMs > 0 } ?? true, "\(phase) \(due)")
            }
        }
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
        #expect(next(.linked, .live(linked: true, served: Set(allCatalogueFeatures))) == .note(.helpNextNone))
        // Linked before the first status: wait, never "nothing to do".
        #expect(next(.linked, .live(linked: true, served: nil)) == .note(.helpNextWaitStatus))
    }

    @Test func nothingToDoOnlyWhenNothingIsNotShared() {
        func next(_ served: Set<SCv1_CatalogueFeature>) -> ConnectionNextStep {
            ConnectionCheck.of(status: .linked, badge: .linked, context: .live(linked: true, served: served),
                               roundTripMs: nil).next
        }
        // Today's phones (features=[]): every part is "Not shared", so the step is to allow them on the Android phone,
        // never "Nothing to do" (U10 review R1).
        let none = ConnectionCheck.of(status: .linked, badge: .linked, context: .live(linked: true, served: []),
                                      roundTripMs: nil)
        #expect(none.features.contains { $0.availability == .notShared })
        #expect(!none.features.contains { $0.availability == .inTesting })
        #expect(none.next == .note(.helpNextAllowAll))
        // Catalogue features behind no part of the list (events, modify, L2CAP) share none of it either.
        #expect(next([.smsEvents, .callEvents, .smsModify, .l2Cap]) == .note(.helpNextAllowAll))
        // Some parts shared, some not: each one shown says what to change.
        #expect(next([.smsSync, .callLogSync, .contactsSync]) == .note(.helpNextAllowSome))
        #expect(next([.ussd]) == .note(.helpNextAllowSome))
        // Everything the Ready list can share is shared: USSD codes and call audio are "Not yet", not "Not shared".
        let shareable = Set(ShellFeature.readyList.compactMap(\.catalogueFeature).filter { $0 != .ussd })
        #expect(next(shareable) == .note(.helpNextNone))
        #expect(next(Set(allCatalogueFeatures)) == .note(.helpNextNone))
        // Not linked: the list says "Not linked", and the step is the status's own.
        #expect(ConnectionCheck.of(status: .looking, badge: .notLinked, context: .live(linked: false, served: []),
                                   roundTripMs: nil).next == .note(.helpNextWaitLooking))
        for key: ShellKey in [.helpNextAllowAll, .helpNextAllowSome] {
            #expect(key.placeholders.isEmpty && !key.isPlural)
        }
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

    @Test func theFourLanguagesAreTheAppsLprojFoldersByTheirOwnNames() throws {
        #expect(ShellLanguage.allCases.map(\.rawValue) == shellLanguages)
        let app = shellRepoRoot.appendingPathComponent("apps/ios/App/SimCompanion")
        let folders = try FileManager.default.contentsOfDirectory(atPath: app.path)
            .filter { $0.hasSuffix(".lproj") }.map { String($0.dropLast(".lproj".count)) }
        #expect(Set(folders) == Set(shellLanguages))
        #expect(ShellLanguage.allCases.map(\.endonym) == ["English", "العربية", "فارسی", "Türkçe"])
        #expect(ShellLanguage.allCases.filter(\.isRightToLeft) == [.ar, .fa])
    }

    @Test func theAppLanguageIsReadFromItsLocalization() {
        #expect(ShellLanguage.of(localization: "fa") == .fa)
        #expect(ShellLanguage.of(localization: "tr") == .tr)
        #expect(ShellLanguage.of(localization: "tr_TR") == .tr)
        #expect(ShellLanguage.of(localization: "ar-EG") == .ar)
        #expect(ShellLanguage.of(localization: "Base") == nil)
        #expect(ShellLanguage.of(localization: "de") == nil)
        #expect(ShellLanguage.of(localization: nil) == nil)
        // The languages owner decision D34 removed are not the app's languages any more.
        for removed in ["zh-Hans", "zh_Hans", "id", "ur", "ur-PK"] {
            #expect(ShellLanguage.of(localization: removed) == nil, "\(removed)")
        }
        // "en" does not catch "eo", nor "fa" "ff".
        #expect(ShellLanguage.of(localization: "eo") == nil)
        #expect(ShellLanguage.of(localization: "ff") == nil)
    }

    @Test func namesFromContactsSayWhyTheyCannotBeReadOnlyWhileOn() {
        for access in LocalContactsAccess.allCases {
            #expect(ContactNamesSetting(on: false, access: access).issue == nil, "off: nothing to explain")
            #expect(!ContactNamesSetting(on: false, access: access).isOn)
        }
        #expect(ContactNamesSetting(on: true, access: .allowed).issue == nil)
        #expect(ContactNamesSetting(on: true, access: .notAsked).issue == nil, "iOS is asking")
        #expect(ContactNamesSetting(on: true, access: .denied).issue == .generalContactNamesDenied)
        #expect(ContactNamesSetting(on: true, access: .restricted).issue == .generalContactNamesRestricted)
        #expect(ContactNamesSetting(on: true, access: .limited).issue == .generalContactNamesLimited)
        let setting = ContactNamesSetting(on: true, access: .allowed)
        let keys: [ShellKey] = [setting.title, setting.toggle, setting.note, .generalContactNamesDenied,
                                .generalContactNamesRestricted, .generalContactNamesLimited]
        #expect(Set(keys).count == keys.count && keys.allSatisfy { $0.placeholders.isEmpty })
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
