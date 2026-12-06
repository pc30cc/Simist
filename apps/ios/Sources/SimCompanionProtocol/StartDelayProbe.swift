/// The plan and log lines of the iPhone's start-delay probe (EV-B04-BG-3 F12, option D step 2; DEBUG builds only, the
/// app's `StartDelayProbeRunner`): which `CBConnectPeripheralOptionStartDelayKey` values iOS takes. In B9 #1 iOS refused
/// the paced connects (`invalidParameters`); their start delays were fractional seconds (milliseconds / 1000). The probe
/// connects to the gateway once per step, in order: a control without a start delay, then a whole and a fractional value
/// near 1, 2.5, 5, 10 and 16 s, passed as the link's connects pass them (a Double number of seconds). It logs each
/// outcome and the time it took, under its own prefix, and nothing else; each connect is cancelled after its outcome or
/// once its bound passed. The link session does not run meanwhile. Pure, so it is tested on Linux. No release
/// behaviour, and `SharedCentral.connect` is unchanged (no rounding to whole seconds before the probe's result).
public enum StartDelayProbe {
    public enum Mode: Equatable, Sendable {
        /// Starts at once.
        case front
        /// Starts once the app is in the background (at once for a process iOS started in the background).
        case background
    }

    public struct Step: Equatable, Sendable {
        /// The start delay in seconds; nil: the control, without the option.
        public let seconds: Double?

        public init(seconds: Double?) { self.seconds = seconds }

        /// A whole number of seconds (the control is neither whole nor fractional).
        public var whole: Bool { seconds.map { $0.rounded() == $0 } ?? false }

        /// The longest the probe waits for this connect's outcome before it cancels it: the delay and a margin.
        public var boundMs: Int64 { Int64(((seconds ?? 0) * 1_000).rounded()) + StartDelayProbe.marginMs }

        var label: String {
            guard let s = seconds else { return "none (control)" }
            return whole ? "\(Int64(s)) s (whole)" : "\(s) s (fractional)"
        }
    }

    public enum Outcome: Equatable, Sendable {
        case connected
        case failed(String)
        case disconnected(String)
        /// The bound passed: the connect is cancelled.
        case noOutcome
    }

    /// What a step may take beyond its delay before it is cancelled.
    public static let marginMs: Int64 = 10_000

    public static let plan: [Step] = [Step(seconds: nil)]
        + [1, 1.25, 2, 2.5, 5, 5.47, 10, 10.25, 16, 16.5].map { Step(seconds: $0) }

    /// The launch argument's value (`-sc_start_delay_probe front|background`), read by the app inside `#if DEBUG` only.
    public static func mode(_ raw: String?) -> Mode? {
        switch raw {
        case "front": return .front
        case "background": return .background
        default: return nil
        }
    }

    public static func started(_ mode: Mode) -> String {
        let when = mode == .front ? "runs at once" : "runs once the app is in the background"
        return "PROBE start delay: \(plan.count) connects (DEBUG build), \(when); the link session is not started"
    }

    public static let foundGateway = "PROBE start delay: gateway found, the connects start"
    public static let done = "PROBE start delay: done"

    /// One step's outcome and the time from its connect call to it (`afterMs`).
    public static func line(step n: Int, of count: Int, _ step: Step, _ outcome: Outcome, afterMs: Int64) -> String {
        let head = "PROBE start delay \(n)/\(count) \(step.label): "
        switch outcome {
        case .connected: return head + "connected after \(afterMs) ms"
        case .failed(let why): return head + "failed after \(afterMs) ms: \(why)"
        case .disconnected(let why): return head + "disconnected after \(afterMs) ms: \(why)"
        case .noOutcome: return head + "no outcome after \(afterMs) ms: cancelled"
        }
    }
}
