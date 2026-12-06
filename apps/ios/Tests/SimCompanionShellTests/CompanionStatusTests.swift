// Host tests of the link banner and recovery states, with an injected clock: looking under 60 s, "Can't reach" at
// 60 s or more since launch or since the link dropped; a READY link without the command session is neither looking
// nor "Can't reach"; Bluetooth not allowed; pair again; no invented power or distance state.

import SimCompanionProtocol
import SimCompanionShell
import Testing

private func inputs(_ link: LinkState = .discovering, _ pairing: PairingState = .paired, connected: Bool = false,
                    bluetooth: BluetoothAccess = .allowed) -> LinkInputs {
    LinkInputs(bluetooth: bluetooth, link: link, pairing: pairing, commandsConnected: connected)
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
        #expect(CompanionStatus.allCases.count == 10)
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
