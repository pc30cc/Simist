// LT1 link probe: a transport self-test over RecordLink (packages/protocol/LINK.md section 8).
//
// DIAGNOSTICS ONLY. The probe sends deterministic synthetic records and expects the peer to echo
// each one back unchanged on the same channel. It proves that LF1 records cross a real transport
// in both directions, in order, intact, at every fragmentation boundary. It runs WITHOUT the
// ADR-0005 handshake, so it is never evidence of a secure session, of pairing, or of any feature;
// it carries no user data.

/// One probe step: records of `sizes` sent back to back on `channel` (a burst when > 1).
public struct LinkProbeStep: Sendable, Equatable {
    public let channel: LinkFraming.Channel
    public let sizes: [Int]

    public init(_ channel: LinkFraming.Channel, _ sizes: [Int]) {
        self.channel = channel
        self.sizes = sizes
    }
}

public enum LinkProbePlan {
    /// Sizes straddle the LF1 unit boundaries for the default ATT MTU (20-byte units: 10 bytes of
    /// payload in a first unit) and a common iOS MTU (182-byte units: 172 bytes of payload), then
    /// grow to the largest logical payload. One step per channel, and one 16-record burst.
    public static let standard: [LinkProbeStep] = [
        LinkProbeStep(.control, [1]),
        LinkProbeStep(.control, [10]),
        LinkProbeStep(.control, [11]),
        LinkProbeStep(.control, [100]),
        LinkProbeStep(.control, [172]),
        LinkProbeStep(.control, [173]),
        LinkProbeStep(.control, [500]),
        LinkProbeStep(.control, [1_000]),
        LinkProbeStep(.bulk, [4_096]),
        LinkProbeStep(.media, [1_024]),
        LinkProbeStep(.control, Array(repeating: 64, count: 16)),
        LinkProbeStep(.bulk, [16_384]),
        LinkProbeStep(.bulk, [ProtocolLimits.maxLogicalPayloadBytes]),
    ]
}

public struct LinkProbeResult: Sendable, Equatable {
    public enum Outcome: Sendable, Equatable {
        case passed
        /// Echo number `record` differed from what was sent.
        case mismatch(record: Int)
        /// Echo number `record` came back on another channel.
        case wrongChannel(record: Int)
        /// An echo arrived that no step was waiting for.
        case unexpectedRecord
        /// The driver's timer fired with `received` of the step's echoes in.
        case timedOut(received: Int)
        /// LF1 rejected an incoming unit, or the transport failed.
        case linkError(String)
        /// `RecordLink.send` refused a record (it is never expected with the standard plan).
        case sendFailed(String)
    }

    public let index: Int
    public let channel: LinkFraming.Channel
    public let sizes: [Int]
    public let outcome: Outcome
    /// From the first send of the step to its last echo (or to the failure).
    public let elapsedNanos: UInt64

    public var passed: Bool { outcome == .passed }
    /// Payload bytes sent in this step (the same number comes back).
    public var bytes: Int { sizes.reduce(0, +) }
}

/// Runs a probe plan over a `RecordLink` whose peer echoes records. Pure: the caller injects the
/// clock and owns the timers (`onStepStarted` → arm a timer → `timeout(step:)`). Not thread-safe;
/// call it from the connection owner's queue. Any failure ends the whole probe: after a lost or
/// corrupted record the link is not trustworthy for the remaining steps.
public final class LinkProbe {
    private let link: RecordLink
    public let steps: [LinkProbeStep]
    private let clock: () -> UInt64

    public var onStepStarted: ((Int) -> Void)?
    public var onStepFinished: ((LinkProbeResult) -> Void)?
    public var onFinished: (([LinkProbeResult]) -> Void)?

    public private(set) var results: [LinkProbeResult] = []
    public private(set) var isRunning = false
    public private(set) var currentStep: Int?

    private var expected: [[UInt8]] = []
    private var received = 0
    private var startedAt: UInt64 = 0
    private var sending = false
    private var completedWhileSending = false

    public init(link: RecordLink, steps: [LinkProbeStep] = LinkProbePlan.standard, clock: @escaping () -> UInt64) {
        self.link = link
        self.steps = steps
        self.clock = clock
    }

    /// Deterministic synthetic payload (SplitMix64). Identical on every platform, so either side
    /// can verify a record from its size and seed alone.
    public static func payload(size: Int, seed: UInt64) -> [UInt8] {
        var s = seed
        var out = [UInt8]()
        out.reserveCapacity(size)
        for _ in 0..<size {
            s &+= 0x9E37_79B9_7F4A_7C15
            var z = s
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            out.append(UInt8(truncatingIfNeeded: z ^ (z >> 31)))
        }
        return out
    }

    public static func seed(step: Int, record: Int) -> UInt64 {
        (UInt64(step) << 32) | UInt64(record)
    }

    /// Take over the link's record and error callbacks and run the plan from step 0.
    public func start() {
        precondition(!isRunning && results.isEmpty, "a LinkProbe runs once")
        link.onRecord = { [weak self] channel, bytes in self?.handle(channel, bytes) }
        link.onError = { [weak self] error in self?.fail(.linkError(error.rawValue)) }
        isRunning = true
        begin(0)
    }

    /// The driver's timer for `step` fired. Ignored when that step already finished (stale timer).
    public func timeout(step: Int) {
        guard isRunning, currentStep == step else { return }
        fail(.timedOut(received: received))
    }

    /// The transport below the link failed (disconnect, write error).
    public func transportFailed(_ reason: String) {
        guard isRunning else { return }
        fail(.linkError(reason))
    }

    private func begin(_ index: Int) {
        guard index < steps.count else { return finish() }
        let step = steps[index]
        currentStep = index
        expected = step.sizes.enumerated().map { j, size in
            Self.payload(size: size, seed: Self.seed(step: index, record: j))
        }
        received = 0
        completedWhileSending = false
        startedAt = clock()
        onStepStarted?(index)
        sending = true
        for record in expected {
            do {
                try link.send(step.channel, record)
            } catch {
                sending = false
                return fail(.sendFailed(String(describing: error)))
            }
            guard isRunning, currentStep == index else { sending = false; return }   // failed re-entrantly
        }
        sending = false
        if completedWhileSending { complete() }
    }

    private func handle(_ channel: LinkFraming.Channel, _ bytes: [UInt8]) {
        guard isRunning, let index = currentStep else { return }
        guard received < expected.count else { return fail(.unexpectedRecord) }
        guard channel == steps[index].channel else { return fail(.wrongChannel(record: received)) }
        guard bytes == expected[received] else { return fail(.mismatch(record: received)) }
        received += 1
        if received == expected.count {
            if sending { completedWhileSending = true } else { complete() }
        }
    }

    private func complete() {
        guard let index = currentStep else { return }
        record(index, .passed)
        begin(index + 1)
    }

    private func fail(_ outcome: LinkProbeResult.Outcome) {
        guard isRunning else { return }
        if let index = currentStep { record(index, outcome) }
        finish()
    }

    private func record(_ index: Int, _ outcome: LinkProbeResult.Outcome) {
        let now = clock()
        let result = LinkProbeResult(
            index: index, channel: steps[index].channel, sizes: steps[index].sizes,
            outcome: outcome, elapsedNanos: now >= startedAt ? now - startedAt : 0)
        results.append(result)
        onStepFinished?(result)
    }

    private func finish() {
        isRunning = false
        currentStep = nil
        expected = []
        onFinished?(results)
    }
}
