// Host tests of the link banner and recovery states, with an injected clock: looking under 60 s, "Can't reach" at
// 60 s or more since launch or since the link dropped; a READY link without the command session is neither looking
// nor "Can't reach"; a session stopped on this iPhone is neither either (U7 review R1); where a reducer made after
// launch starts its first window (R3); the development-screens note of the states the shell cannot act on yet (R5);
// Bluetooth not allowed; pair again; no invented power or distance state.

import SimCompanionProtocol
import SimCompanionShell
import Testing

private func inputs(_ link: LinkState = .discovering, _ pairing: PairingState = .paired, connected: Bool = false,
                    bluetooth: BluetoothAccess = .allowed, running: Bool = true) -> LinkInputs {
    LinkInputs(bluetooth: bluetooth, link: link, pairing: pairing, commandsConnected: connected, sessionRunning: running)
}

private var linkedInputs: LinkInputs { inputs(.ready, .paired, connected: true) }

@Suite struct CompanionStatusTests {
    @Test func bluetoothNotAllowedComesFirst() {
        for access in [BluetoothAccess.denied, .restricted] {
            for pairing in PairingState.allCases {
                for link in LinkState.allCases {
                    var r = CompanionStatusReducer(launchedAtMs: 0)
                    let s = r.reduce(inputs(link, pairing, connected: true, bluetooth: access), nowMs: 1_000)
                    #expect(s == .bluetoothNotAllowed)
                }
            }
        }
        #expect(CompanionStatus.bluetoothNotAllowed.action == .openSettings)
        var r = CompanionStatusReducer(launchedAtMs: 0)
        #expect(r.reduce(inputs(.ready, .paired, connected: true, bluetooth: .notDetermined), nowMs: 0) == .linked)
    }

    @Test func pairingStatesMapToTheirRecovery() {
        let expected: [PairingState: CompanionStatus] = [
            .unpaired: .notPaired, .expiredPairingAttempt: .notPaired, .pendingLocalConsent: .pairing,
            .revoked: .pairAgain, .repairRequired: .pairAgain,
        ]
        for (pairing, status) in expected {
            for link in LinkState.allCases {
                for connected in [false, true] {
                    var r = CompanionStatusReducer(launchedAtMs: 0)
                    #expect(r.reduce(inputs(link, pairing, connected: connected), nowMs: 500_000) == status, "\(pairing) \(link)")
                }
            }
        }
        #expect(CompanionStatus.notPaired.action == .pairNow)
        #expect(CompanionStatus.pairAgain.action == .pairAgain)
        #expect(CompanionStatus.pairing.action == nil)
    }

    @Test func linkedOnlyWithTheCommandClientConnected() {
        var r = CompanionStatusReducer(launchedAtMs: 0)
        #expect(r.reduce(linkedInputs, nowMs: 1) == .linked)
        var r2 = CompanionStatusReducer(launchedAtMs: 0)
        #expect(r2.reduce(inputs(.ready, .paired, connected: false), nowMs: 1) == .linkNotUsable)
        #expect(CompanionStatus.linked.detail == .statusLinkedDetail)
        #expect(!CompanionStatus.linked.showsBanner)
        for s in CompanionStatus.allCases where s != .linked { #expect(s.showsBanner) }
    }

    @Test func lookingTurnsIntoCannotReachAtSixtySecondsSinceLaunch() {
        #expect(CompanionStatusReducer.cannotReachAfterMs == 60_000)
        let launch: Int64 = 1_000_000
        var r = CompanionStatusReducer(launchedAtMs: launch)
        #expect(r.reduce(inputs(.discovering), nowMs: launch) == .looking)
        #expect(r.nextChangeMs() == launch + 60_000)
        #expect(r.reduce(inputs(.connecting), nowMs: launch + 30_000) == .looking)
        #expect(r.reduce(inputs(.discovering), nowMs: launch + 59_999) == .looking)
        #expect(r.reduce(inputs(.discovering), nowMs: launch + 60_000) == .cannotReach)
        #expect(r.nextChangeMs() == nil)
        #expect(r.reduce(inputs(.disconnected), nowMs: launch + 600_000) == .cannotReach)
        // A first look long after launch (the app was started earlier) is already "Can't reach".
        var late = CompanionStatusReducer(launchedAtMs: launch)
        #expect(late.reduce(inputs(.discovering), nowMs: launch + 61_000) == .cannotReach)
    }

    @Test func theWindowStartsWhenTheLinkDrops() {
        var r = CompanionStatusReducer(launchedAtMs: 0)
        #expect(r.reduce(inputs(.discovering), nowMs: 59_000) == .looking)
        #expect(r.reduce(linkedInputs, nowMs: 100_000) == .linked)
        // Linked and quiet: no change is due, so the app does not reduce again until an input changes.
        #expect(r.nextChangeMs() == nil)
        // The link dropped 200 s later: looking again, counted from the drop, not from the last reduce while linked.
        #expect(r.reduce(inputs(.reconnecting), nowMs: 300_000) == .reconnecting)
        #expect(r.nextChangeMs() == 360_000)
        #expect(r.reduce(inputs(.discovering), nowMs: 359_999) == .looking)
        #expect(r.reduce(inputs(.discovering), nowMs: 360_000) == .cannotReach)
        // Back: linked again, and the next drop starts a new window.
        #expect(r.reduce(linkedInputs, nowMs: 400_000) == .linked)
        #expect(r.reduce(inputs(.discovering), nowMs: 410_000) == .looking)
        #expect(r.nextChangeMs() == 470_000)
    }

    @Test func aDropAfterALongQuietLinkIsNotCannotReachAtOnce() {
        // One linked reduce at launch, then nothing for ten minutes (linked: no change due), then the drop.
        var r = CompanionStatusReducer(launchedAtMs: 0)
        #expect(r.reduce(linkedInputs, nowMs: 0) == .linked)
        #expect(r.nextChangeMs() == nil)
        #expect(r.reduce(inputs(.reconnecting), nowMs: 600_000) == .reconnecting)
        #expect(r.nextChangeMs() == 660_000)
        #expect(r.reduce(inputs(.discovering), nowMs: 659_999) == .looking)
        #expect(r.reduce(inputs(.discovering), nowMs: 660_000) == .cannotReach)
        // The same for a drop straight to discovering.
        var d = CompanionStatusReducer(launchedAtMs: 0)
        #expect(d.reduce(linkedInputs, nowMs: 0) == .linked)
        #expect(d.reduce(inputs(.discovering), nowMs: 600_000) == .looking)
        #expect(d.nextChangeMs() == 660_000)
    }

    @Test func aReadyLinkWithoutCommandsIsNeitherLookingNorCannotReach() {
        // READY and paired, `CommandClient.connected` false (e.g. an agreed minor too old for commands): the Android
        // phone was reached, so no reach checklist and no timer, however long it lasts.
        var r = CompanionStatusReducer(launchedAtMs: 0)
        let notUsable = inputs(.ready, .paired, connected: false)
        #expect(r.reduce(notUsable, nowMs: 1_000) == .linkNotUsable)
        #expect(r.nextChangeMs() == nil)
        #expect(r.reduce(notUsable, nowMs: 900_000) == .linkNotUsable)
        let s = CompanionStatus.linkNotUsable
        #expect(s.tips.isEmpty)
        #expect(s.action == nil)
        #expect(s.tone == .warning)
        #expect(s.word == .recoveryLinkNotUsable)
        #expect(s.detail == .recoveryLinkNotUsableDetail)
        #expect(s.showsBanner)
        // Also after a long look: once READY, it is not "Can't reach".
        var late = CompanionStatusReducer(launchedAtMs: 0)
        #expect(late.reduce(inputs(.discovering), nowMs: 120_000) == .cannotReach)
        #expect(late.reduce(notUsable, nowMs: 130_000) == .linkNotUsable)
        // When that link drops, looking counts from the drop.
        #expect(late.reduce(inputs(.reconnecting), nowMs: 500_000) == .reconnecting)
        #expect(late.nextChangeMs() == 560_000)
        // DEGRADED or RECONNECTING without commands stay in the timed path (the link is not READY).
        var q = CompanionStatusReducer(launchedAtMs: 0)
        #expect(q.reduce(inputs(.degraded, .paired, connected: false), nowMs: 1_000) == .reconnecting)
    }

    @Test func reconnectingIsDegradedOrReconnectingWithinTheWindow() {
        for link in [LinkState.degraded, .reconnecting] {
            var r = CompanionStatusReducer(launchedAtMs: 0)
            #expect(r.reduce(linkedInputs, nowMs: 10_000) == .linked)
            // DEGRADED keeps `CommandClient.connected`; it is still not "Linked".
            #expect(r.reduce(inputs(link, .paired, connected: true), nowMs: 12_000) == .reconnecting, "\(link)")
            // The window starts at the drop (12 s), not at the last linked reduce (10 s).
            #expect(r.nextChangeMs() == 72_000)
            #expect(r.reduce(inputs(link, .paired, connected: false), nowMs: 71_999) == .reconnecting, "\(link)")
            #expect(r.reduce(inputs(link, .paired, connected: false), nowMs: 72_000) == .cannotReach, "\(link)")
        }
        for link in [LinkState.disconnected, .discovering, .connecting, .authenticating, .negotiating] {
            var r = CompanionStatusReducer(launchedAtMs: 0)
            #expect(r.reduce(inputs(link), nowMs: 1_000) == .looking, "\(link)")
        }
    }

    @Test func theWindowRestartsWhenLookingBeginsAfterPairingOrBluetooth() {
        var r = CompanionStatusReducer(launchedAtMs: 0)
        #expect(r.reduce(inputs(.disconnected, .unpaired), nowMs: 1_000) == .notPaired)
        #expect(r.reduce(inputs(.discovering, .pendingLocalConsent), nowMs: 290_000) == .pairing)
        // Paired at 300 s, link not up yet: looking for 60 s from now, not "Can't reach" at once.
        #expect(r.reduce(inputs(.negotiating, .paired), nowMs: 300_000) == .looking)
        #expect(r.reduce(inputs(.discovering, .paired), nowMs: 359_999) == .looking)
        #expect(r.reduce(inputs(.discovering, .paired), nowMs: 360_000) == .cannotReach)

        var b = CompanionStatusReducer(launchedAtMs: 0)
        #expect(b.reduce(inputs(.disconnected, .paired, bluetooth: .denied), nowMs: 1_000) == .bluetoothNotAllowed)
        #expect(b.reduce(inputs(.discovering, .paired), nowMs: 500_000) == .looking)
        #expect(b.reduce(inputs(.discovering, .paired), nowMs: 560_000) == .cannotReach)
    }

    @Test func aRevokedLinkAsksToPairAgain() {
        var r = CompanionStatusReducer(launchedAtMs: 0)
        #expect(r.reduce(inputs(.revoked, .paired, connected: true), nowMs: 1_000) == .unpairedOnAndroid)
        #expect(CompanionStatus.unpairedOnAndroid.action == .pairAgain)
        #expect(r.nextChangeMs() == nil)
    }

    @Test func cannotReachListsWhatToCheck() {
        #expect(CompanionStatus.cannotReach.tips == [.recoveryTipNearby, .recoveryTipBluetooth, .recoveryTipRunning])
        #expect(CompanionStatus.cannotReach.action == nil)
        for s in CompanionStatus.allCases where s != .cannotReach { #expect(s.tips.isEmpty) }
    }

    @Test func noPowerOrDistanceStateIsInvented() {
        // The four values of CBManagerAuthorization, nothing about power.
        #expect(BluetoothAccess.allCases == [.notDetermined, .restricted, .denied, .allowed])
        for s in CompanionStatus.allCases {
            let name = s.rawValue.lowercased()
            #expect(!name.contains("off") && !name.contains("power") && !name.contains("far") && !name.contains("distance"))
        }
        #expect(CompanionStatus.allCases.count == 11)
    }

    @Test func aStoppedSessionIsNeitherLookingNorCannotReach() {
        // Stop on the development screens: running false, link DISCONNECTED, the pairing kept. Nothing looks, so no
        // "Looking", no "Can't reach" with its checklist and no timer, however long it lasts (U7 review R1).
        for link in LinkState.allCases where link != .revoked {
            var r = CompanionStatusReducer(launchedAtMs: 0)
            #expect(r.reduce(inputs(link, running: false), nowMs: 1_000) == .linkStopped, "\(link)")
            #expect(r.nextChangeMs() == nil)
            #expect(r.reduce(inputs(link, running: false), nowMs: 900_000) == .linkStopped, "\(link)")
        }
        let s = CompanionStatus.linkStopped
        #expect(s.tips.isEmpty)
        #expect(s.action == nil)
        #expect(s.word == .recoveryLinkStopped)
        #expect(s.detail == .recoveryLinkStoppedDetail)
        #expect(s.tone == .neutral)
        #expect(s.showsBanner)
        // The scenario of the finding: linked, then Stop, ten minutes later Start: looking again for 60 s from the Start.
        var r = CompanionStatusReducer(launchedAtMs: 0)
        #expect(r.reduce(linkedInputs, nowMs: 10_000) == .linked)
        #expect(r.reduce(inputs(.disconnected, running: false), nowMs: 20_000) == .linkStopped)
        #expect(r.reduce(inputs(.disconnected, running: false), nowMs: 620_000) == .linkStopped)
        #expect(r.reduce(inputs(.discovering), nowMs: 620_000) == .looking)
        #expect(r.nextChangeMs() == 680_000)
        #expect(r.reduce(inputs(.discovering), nowMs: 679_999) == .looking)
        #expect(r.reduce(inputs(.discovering), nowMs: 680_000) == .cannotReach)
        // A stop after "Can't reach" ends it at once.
        #expect(r.reduce(inputs(.disconnected, running: false), nowMs: 700_000) == .linkStopped)
        #expect(r.nextChangeMs() == nil)
        // The pairing states and the Bluetooth access come first, as for a running session; a revoke indication too.
        var p = CompanionStatusReducer(launchedAtMs: 0)
        #expect(p.reduce(inputs(.disconnected, .unpaired, running: false), nowMs: 1) == .notPaired)
        #expect(p.reduce(inputs(.disconnected, .revoked, running: false), nowMs: 2) == .pairAgain)
        #expect(p.reduce(inputs(.revoked, .paired, running: false), nowMs: 3) == .unpairedOnAndroid)
        #expect(p.reduce(inputs(.disconnected, .paired, bluetooth: .denied, running: false), nowMs: 4) == .bluetoothNotAllowed)
    }

    @Test func aReducerMadeAfterLaunchStartsItsFirstWindowAtLaunchOnlyWithoutAReady() {
        // The shell opens ten minutes after launch; the session has looked since then without a READY: "Can't reach"
        // at once, not a fresh 60 s of "Looking" (U7 review R3).
        let launch: Int64 = 5_000
        let open: Int64 = launch + 600_000
        let start = CompanionStatusReducer.firstWindowStart(launchedAtMs: launch, nowMs: open, readySinceSessionStart: false)
        #expect(start == launch)
        var r = CompanionStatusReducer(launchedAtMs: start)
        #expect(r.reduce(inputs(.discovering), nowMs: open) == .cannotReach)
        // Opened 20 s after launch: looking, and "Can't reach" 60 s after the launch, not after the opening.
        let early = CompanionStatusReducer.firstWindowStart(launchedAtMs: launch, nowMs: launch + 20_000,
                                                            readySinceSessionStart: false)
        var e = CompanionStatusReducer(launchedAtMs: early)
        #expect(e.reduce(inputs(.discovering), nowMs: launch + 20_000) == .looking)
        #expect(e.nextChangeMs() == launch + 60_000)
        // After a READY the drop's time was not seen: the window starts at the opening ("Looking" for up to 60 s).
        let afterReady = CompanionStatusReducer.firstWindowStart(launchedAtMs: launch, nowMs: open, readySinceSessionStart: true)
        #expect(afterReady == open)
        var a = CompanionStatusReducer(launchedAtMs: afterReady)
        #expect(a.reduce(inputs(.reconnecting), nowMs: open) == .reconnecting)
        #expect(a.nextChangeMs() == open + 60_000)
        // No launch time: from the opening. A launch time after now (clock trouble) never puts the window in the future.
        #expect(CompanionStatusReducer.firstWindowStart(launchedAtMs: nil, nowMs: open, readySinceSessionStart: false) == open)
        #expect(CompanionStatusReducer.firstWindowStart(launchedAtMs: open + 1, nowMs: open, readySinceSessionStart: false) == open)
    }

    @Test func statesTheShellCannotActOnYetPointToTheDevelopmentScreens() {
        // Until the pair step (U8) and a Start in the shell exist, the link bar says where to go and offers one
        // "Development screens" button (U7 review R5); Open Settings stays the one action of its state.
        #expect(CompanionStatus.notPaired.developmentScreensNote == .recoveryPairOnDevelopmentScreens)
        #expect(CompanionStatus.pairAgain.developmentScreensNote == .recoveryPairOnDevelopmentScreens)
        #expect(CompanionStatus.unpairedOnAndroid.developmentScreensNote == .recoveryPairOnDevelopmentScreens)
        #expect(CompanionStatus.linkStopped.developmentScreensNote == .recoveryStartOnDevelopmentScreens)
        for s in CompanionStatus.allCases {
            if s.action == .pairNow || s.action == .pairAgain { #expect(s.developmentScreensNote == .recoveryPairOnDevelopmentScreens, "\(s)") }
            if s.action == .openSettings { #expect(s.developmentScreensNote == nil, "\(s)") }
        }
        for s in [CompanionStatus.bluetoothNotAllowed, .pairing, .linked, .linkNotUsable, .reconnecting, .looking, .cannotReach] {
            #expect(s.developmentScreensNote == nil, "\(s)")
        }
    }

    @Test func everyStateHasASymbolAWordAndAtMostOneAction() {
        var words: Set<ShellKey> = []
        for s in CompanionStatus.allCases {
            #expect(!s.symbol.isEmpty)
            words.insert(s.word)
            if let a = s.action { #expect(!a.label.rawValue.isEmpty) }
        }
        #expect(words.count == CompanionStatus.allCases.count)
        #expect(CompanionStatus.linked.tone == .success)
        #expect(CompanionStatus.cannotReach.tone == .danger)
    }
}
