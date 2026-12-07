// The Android phone card (Ready, Settings: Android phone, Settings: SIM cards; D17-UI-PLAN.md section 8). Built from
// the last `CommandClient.deviceStatus` only, with nothing invented:
// - Battery as a bucket and never a precise percent (the gateway already sends a multiple of 5; minor 1).
// - No status yet (nil) is "Checking with your Android phone", never "no SIM card".
// - The Android phone's name, model and OS are not in the protocol (the authenticated Hello has no device label,
//   ADR-0007 decision 8): the card says "Not shared by this version yet".
// - SIM names: the user's label, else the carrier, else a numbered fallback ("SIM 1"), as the development screens do.
//   Defaults for calls and texts are shown read-only: they are set on the Android phone.

import SimCompanionProtocol

public enum BatteryBucket: String, Sendable, CaseIterable {
    case unknown
    /// 20 % or less.
    case low
    /// 21–50 %.
    case medium
    /// 51–94 %.
    case high
    /// 95 % or more.
    case full

    /// From `battery_percent`; nil (absent) or out of range is unknown.
    public static func of(percent: UInt32?) -> BatteryBucket {
        guard let p = percent, p <= 100 else { return .unknown }
        switch p {
        case 0...20: return .low
        case 21...50: return .medium
        case 51...94: return .high
        default: return .full
        }
    }

    public var word: ShellKey {
        switch self {
        case .unknown: return .batteryUnknown
        case .low: return .batteryLow
        case .medium: return .batteryMedium
        case .high: return .batteryHigh
        case .full: return .batteryFull
        }
    }

    /// SF Symbol name. An unknown level has no battery glyph (an empty battery would read as "flat"); a known bucket
    /// uses the level glyph nearest the middle of its range, so the drawing never shows a 21 % phone as half full.
    public var symbol: String {
        switch self {
        case .unknown: return "questionmark.circle"
        case .low: return "battery.0percent"
        case .medium: return "battery.25percent"
        case .high: return "battery.75percent"
        case .full: return "battery.100percent"
        }
    }

    public var tone: StatusTone { self == .low ? .warning : .neutral }
}

public enum ChargingState: String, Sendable, CaseIterable {
    case charging
    case notCharging
    case unknown

    public var word: ShellKey? {
        switch self {
        case .charging: return .batteryCharging
        case .notCharging: return .batteryNotCharging
        case .unknown: return nil
        }
    }
}

/// Signal as bars plus a word; `signal_level` is a 0…4 bucket, absent when unknown.
public enum SignalBars: Equatable, Sendable {
    case unknown
    case bars(Int)

    public static func of(level: UInt32?) -> SignalBars {
        guard let l = level, l <= 4 else { return .unknown }
        return .bars(Int(l))
    }

    public var word: ShellKey {
        switch self {
        case .unknown: return .signalUnknown
        case .bars(0): return .signalNone
        case .bars(1): return .signalWeak
        case .bars(2): return .signalFair
        case .bars(3): return .signalGood
        case .bars: return .signalStrong
        }
    }

    /// `cellularbars` with this `variableValue` (0…1); nil when unknown.
    public var fraction: Double? {
        if case .bars(let n) = self { return Double(n) / 4 }
        return nil
    }
}

public enum SimService: String, Sendable, CaseIterable {
    case inService
    case noService
    case emergencyOnly
    case radioOff
    case unknown

    public static func of(_ s: SCv1_CellularServiceState) -> SimService {
        switch s {
        case .inService: return .inService
        case .noService: return .noService
        case .emergencyOnly: return .emergencyOnly
        case .radioOff: return .radioOff
        case .unspecified, .UNRECOGNIZED: return .unknown
        }
    }

    public var word: ShellKey {
        switch self {
        case .inService: return .simServiceInService
        case .noService: return .simServiceNoService
        case .emergencyOnly: return .simServiceEmergencyOnly
        case .radioOff: return .simServiceRadioOff
        case .unknown: return .simServiceUnknown
        }
    }
}

public enum SimName: Equatable, Sendable {
    /// The label the user gave the SIM on the Android phone (shown as written, never translated).
    case label(String)
    /// The carrier's name (shown as written).
    case carrier(String)
    /// "SIM n" (`sim.numbered`, localized), n from 1.
    case numbered(Int)
}

public struct SimCard: Equatable, Sendable {
    public let name: SimName
    /// The carrier, when the SIM's name is its label and the carrier is known.
    public let carrier: String?
    public let signal: SignalBars
    public let roaming: Bool
    public let service: SimService
    /// Read-only: set on the Android phone.
    public let defaultForCalls: Bool
    public let defaultForTexts: Bool

    public init(_ s: SCv1_SimStatus, index: Int) {
        let number = s.hasSlotIndex ? Int(s.slotIndex) + 1 : index + 1
        if !s.userLabel.isEmpty {
            name = .label(s.userLabel)
            carrier = s.carrierName.isEmpty ? nil : s.carrierName
        } else if !s.carrierName.isEmpty {
            name = .carrier(s.carrierName)
            carrier = nil
        } else {
            name = .numbered(number)
            carrier = nil
        }
        signal = SignalBars.of(level: s.hasSignalLevel ? s.signalLevel : nil)
        roaming = s.roaming
        service = SimService.of(s.serviceState)
        defaultForCalls = s.defaultForCalls
        defaultForTexts = s.defaultForSms
    }
}

/// The Android phone's name, model and OS: not in the protocol yet.
public enum DeviceDetails: String, Sendable, CaseIterable {
    case notSharedByThisVersion

    public var word: ShellKey { .deviceDetailsNotShared }
}

public enum GatewayCard: Equatable, Sendable {
    /// No status from the stored pairing yet (`deviceStatus == nil`).
    case checking
    case reported(GatewayReport)

    public static func of(_ status: SCv1_DeviceStatus?) -> GatewayCard {
        guard let s = status else { return .checking }
        return .reported(GatewayReport(s))
    }

    /// Always "Not shared by this version yet", whatever the status says.
    public var deviceDetails: DeviceDetails { .notSharedByThisVersion }

    /// "Last reported by your Android phone" above a report while the link is not up (review H2): the command client
    /// keeps the last status when a session ends (only Forget clears it), so battery, charging, signal and service may
    /// be old; the line says so instead of showing them as now. Nil while linked, for the sample phone and before any
    /// report.
    public func lastReportedNote(badge: LinkBadge) -> ShellKey? {
        guard case .reported = self else { return nil }
        switch badge {
        case .notLinked, .notPaired: return .deviceLastReported
        case .linked, .sample: return nil
        }
    }
}

public struct GatewayReport: Equatable, Sendable {
    public let battery: BatteryBucket
    public let charging: ChargingState
    /// In the gateway's order. Empty: "Your Android phone reports no SIM card".
    public let sims: [SimCard]

    public init(_ s: SCv1_DeviceStatus) {
        battery = BatteryBucket.of(percent: s.hasBatteryPercent ? s.batteryPercent : nil)
        charging = s.hasCharging ? (s.charging ? .charging : .notCharging) : .unknown
        sims = s.sims.enumerated().map { SimCard($0.element, index: $0.offset) }
    }

    /// The text shown in place of the SIM list when there is none.
    public var noSimText: ShellKey? { sims.isEmpty ? .simNoneReported : nil }
    /// The carriers of the SIM cards, in the gateway's order and as written (the Android phone card at the top of
    /// Settings); a SIM whose carrier is not known adds none.
    public var carriers: [String] {
        sims.compactMap { sim in
            if case .carrier(let carrier) = sim.name { return carrier }
            return sim.carrier
        }
    }
    /// A SIM badge (Recents, Messages) and a SIM chooser (keypad, composer) appear only with more than one SIM.
    public var showsSimChoice: Bool { sims.count > 1 }
}
