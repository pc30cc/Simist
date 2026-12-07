// Host tests of the Android phone card: battery as a bucket, never a precise percent; no status is "checking", never
// "no SIM"; 0, 1 and 2 SIMs with their names, defaults, signal and service; no device name. Synthetic statuses only.

import Foundation
import SimCompanionProtocol
import SimCompanionShell
import Testing

private func status(battery: UInt32? = nil, charging: Bool? = nil, sims: [SCv1_SimStatus] = []) -> SCv1_DeviceStatus {
    var s = SCv1_DeviceStatus()
    if let battery { s.batteryPercent = battery }
    if let charging { s.charging = charging }
    s.sims = sims
    s.revision = 7
    return s
}

private func sim(label: String = "", carrier: String = "", slot: UInt32? = nil, signal: UInt32? = nil, roaming: Bool = false,
                 service: SCv1_CellularServiceState = .inService, calls: Bool = false, sms: Bool = false) -> SCv1_SimStatus {
    var s = SCv1_SimStatus()
    s.simRef = Data(repeating: 0xA5, count: 12)
    s.userLabel = label
    s.carrierName = carrier
    if let slot { s.slotIndex = slot }
    if let signal { s.signalLevel = signal }
    s.roaming = roaming
    s.serviceState = service
    s.defaultForCalls = calls
    s.defaultForSms = sms
    return s
}

private func report(_ s: SCv1_DeviceStatus) -> GatewayReport? {
    if case .reported(let r) = GatewayCard.of(s) { return r }
    return nil
}

@Suite struct GatewayCardTests {
    @Test func batteryIsABucket() {
        let expected: [UInt32: BatteryBucket] = [0: .low, 5: .low, 20: .low, 21: .medium, 50: .medium, 51: .high, 60: .high,
                                                 90: .high, 94: .high, 95: .full, 100: .full]
        for (p, b) in expected {
            #expect(BatteryBucket.of(percent: p) == b, "\(p)")
            #expect(report(status(battery: p))?.battery == b, "\(p)")
        }
        #expect(BatteryBucket.of(percent: nil) == .unknown)
        #expect(BatteryBucket.of(percent: 101) == .unknown)
        #expect(report(status())?.battery == .unknown)
        #expect(BatteryBucket.low.tone == .warning)
        #expect(Set(BatteryBucket.allCases.map(\.symbol)).count == BatteryBucket.allCases.count)
    }

    @Test func anUnknownBatteryIsNotDrawnAsALevel() {
        // No battery_percent: no battery glyph at all (an empty battery would read as "flat").
        #expect(BatteryBucket.unknown.symbol == "questionmark.circle")
        #expect(!BatteryBucket.unknown.symbol.hasPrefix("battery"))
        #expect(BatteryBucket.unknown.word == .batteryUnknown)
        // Each known bucket's glyph level is the one nearest the middle of its range (0-20, 21-50, 51-94, 95-100).
        let glyphs: [BatteryBucket: String] = [.low: "battery.0percent", .medium: "battery.25percent",
                                               .high: "battery.75percent", .full: "battery.100percent"]
        for (b, g) in glyphs { #expect(b.symbol == g, "\(b)") }
        // The 21-50 bucket is "medium", never "half".
        #expect(BatteryBucket.medium.word == .batteryMedium)
        #expect(ShellKey.batteryMedium.rawValue == "battery.medium")
    }

    @Test func neverAPrecisePercent() {
        // Two percents in one bucket give the same card: the number is not kept.
        #expect(report(status(battery: 25)) == report(status(battery: 45)))
        #expect(report(status(battery: 60)) == report(status(battery: 90)))
        let labels = Mirror(reflecting: report(status(battery: 60))!).children.compactMap(\.label)
        #expect(labels == ["battery", "charging", "sims"])
        for l in labels { #expect(!l.lowercased().contains("percent")) }
    }

    @Test func chargingIsKnownOnlyWhenSent() {
        #expect(report(status())?.charging == .unknown)
        #expect(report(status(charging: true))?.charging == .charging)
        #expect(report(status(charging: false))?.charging == .notCharging)
        #expect(ChargingState.unknown.word == nil)
        #expect(ChargingState.charging.word == .batteryCharging)
    }

    @Test func aReportShownWhileNotLinkedSaysItIsTheLastOne() {
        // The command client keeps the last status after the link drops (only Forget clears it): the card says the
        // values are the last report while not linked (review H2), never while linked, for the sample phone, or before
        // any report.
        let card = GatewayCard.of(status(battery: 80, charging: true, sims: [sim(carrier: "Example Mobile", signal: 4)]))
        #expect(card.lastReportedNote(badge: .notLinked) == .deviceLastReported)
        #expect(card.lastReportedNote(badge: .notPaired) == .deviceLastReported)
        #expect(card.lastReportedNote(badge: .linked) == nil)
        #expect(card.lastReportedNote(badge: .sample) == nil)
        for badge in LinkBadge.allCases { #expect(GatewayCard.checking.lastReportedNote(badge: badge) == nil) }
        #expect(ShellKey.deviceLastReported.rawValue == "device.last_reported")
    }

    @Test func noStatusIsCheckingNeverNoSim() {
        #expect(GatewayCard.of(nil) == .checking)
        #expect(GatewayCard.of(nil).deviceDetails == .notSharedByThisVersion)
        // A received status with no SIM (what today's phones send) says so.
        let none = report(status(battery: 80, charging: true))
        #expect(none?.sims.isEmpty == true)
        #expect(none?.noSimText == .simNoneReported)
        #expect(none?.showsSimChoice == false)
    }

    @Test func oneSimWithItsLabelCarrierAndDefaults() {
        let r = report(status(sims: [sim(label: "Work", carrier: "Example Mobile", slot: 0, signal: 3, roaming: true,
                                         calls: true, sms: false)]))
        #expect(r?.sims.count == 1)
        let s = r!.sims[0]
        #expect(s.name == .label("Work"))
        #expect(s.carrier == "Example Mobile")
        #expect(s.signal == .bars(3))
        #expect(s.roaming)
        #expect(s.service == .inService)
        #expect(s.defaultForCalls && !s.defaultForTexts)
        #expect(r?.noSimText == nil)
        #expect(r?.showsSimChoice == false)
    }

    @Test func twoSimsAndTheNameFallbacks() {
        let r = report(status(sims: [sim(carrier: "Example Mobile", slot: 0, sms: true), sim(slot: 1, signal: 0),
                                     sim()]))!
        #expect(r.sims.map(\.name) == [.carrier("Example Mobile"), .numbered(2), .numbered(3)])
        #expect(r.sims[0].carrier == nil)
        #expect(r.sims[0].defaultForTexts && !r.sims[0].defaultForCalls)
        #expect(r.sims[1].signal == .bars(0))
        #expect(r.showsSimChoice)
        // The slot index wins over the position, as on the development screens.
        let slotted = report(status(sims: [sim(slot: 3)]))!
        #expect(slotted.sims[0].name == .numbered(4))
    }

    @Test func carriersForTheSettingsCardInOrderAsWritten() {
        // A carrier as the SIM's name and a carrier under a label both count; a SIM without one adds none.
        let r = report(status(sims: [sim(carrier: "Example Mobile", slot: 0), sim(label: "Work", carrier: "Sample Tel"),
                                     sim(label: "Travel"), sim()]))!
        #expect(r.carriers == ["Example Mobile", "Sample Tel"])
        // No SIM (today's phones): no carrier, and the card says "no SIM card" instead.
        let none = report(status(battery: 80))!
        #expect(none.carriers.isEmpty && none.noSimText == .simNoneReported)
    }

    @Test func signalBarsAndWords() {
        #expect(SignalBars.of(level: nil) == .unknown)
        #expect(SignalBars.of(level: 5) == .unknown)
        #expect(SignalBars.unknown.fraction == nil)
        let words = (0...4).map { SignalBars.of(level: UInt32($0)).word }
        #expect(words == [.signalNone, .signalWeak, .signalFair, .signalGood, .signalStrong])
        #expect(SignalBars.of(level: 4).fraction == 1)
        #expect(SignalBars.of(level: 2).fraction == 0.5)
        #expect(report(status(sims: [sim()]))?.sims[0].signal == .unknown)
    }

    @Test func serviceStates() {
        #expect(SimService.of(.inService) == .inService)
        #expect(SimService.of(.noService) == .noService)
        #expect(SimService.of(.emergencyOnly) == .emergencyOnly)
        #expect(SimService.of(.radioOff) == .radioOff)
        #expect(SimService.of(.unspecified) == .unknown)
        #expect(SimService.of(.UNRECOGNIZED(42)) == .unknown)
        #expect(Set(SimService.allCases.map(\.word)).count == SimService.allCases.count)
    }

    @Test func noDeviceNameModelOrOS() {
        let full = status(battery: 100, charging: true, sims: [sim(label: "A"), sim(label: "B")])
        #expect(GatewayCard.of(full).deviceDetails == .notSharedByThisVersion)
        #expect(DeviceDetails.allCases == [.notSharedByThisVersion])
        #expect(DeviceDetails.notSharedByThisVersion.word == .deviceDetailsNotShared)
        let simLabels = Mirror(reflecting: report(full)!.sims[0]).children.compactMap(\.label)
        #expect(simLabels == ["name", "carrier", "signal", "roaming", "service", "defaultForCalls", "defaultForTexts"])
    }
}
