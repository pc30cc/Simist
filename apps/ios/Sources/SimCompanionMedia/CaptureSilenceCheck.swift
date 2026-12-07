/// Whether the microphone delivers anything but digital silence during a call (audio r2 U4). Pure and host-tested;
/// `CallAudioEngine`'s capture pump feeds it the mono samples at the capture (hardware) rate. A microphone the person
/// has not allowed, or one another app holds, delivers exact zeros: after `silentAfterSeconds` of only zeros the check
/// answers `.silent` once; the first non-zero sample answers `.sound` once (the warning can be taken back). Values only
/// are compared, nothing is stored or logged but the counts.
public struct CaptureSilenceCheck: Sendable, Equatable {
    public enum Event: Sendable, Equatable { case silent, sound }

    public static let silentAfterSeconds = 6
    /// The end-of-call summary says "captured only silence" only after at least this much capture.
    public static let summaryMinSeconds = 2

    public private(set) var rate: Int
    /// Samples fed so far.
    public private(set) var captured: Int64 = 0
    public private(set) var heardSound = false
    public private(set) var silentReported = false

    /// `rate`: the capture rate in Hz (the input node's hardware rate).
    public init(rate: Int) { self.rate = Swift.max(rate, 1) }

    /// One chunk from the capture pump; returns the event it caused, if any (at most one of each per call).
    public mutating func feed(_ samples: UnsafePointer<Float>, count n: Int) -> Event? {
        guard n > 0 else { return nil }
        captured += Int64(n)
        if heardSound { return nil }
        for i in 0..<n where samples[i] != 0 {
            heardSound = true
            return .sound
        }
        if !silentReported && captured >= Int64(rate) * Int64(Self.silentAfterSeconds) {
            silentReported = true
            return .silent
        }
        return nil
    }

    /// The capture rate changed (the engine was rebuilt for another route): the time captured so far is kept.
    public mutating func setRate(_ newRate: Int) {
        let r = Swift.max(newRate, 1)
        guard r != rate else { return }
        captured = captured * Int64(r) / Int64(rate)
        rate = r
    }

    public mutating func feed(_ samples: [Float]) -> Event? {
        samples.withUnsafeBufferPointer { b in
            guard let base = b.baseAddress else { return nil }
            return feed(base, count: b.count)
        }
    }

    public enum Summary: String, Sendable { case sound, capturedOnlySilence = "captured only silence", tooShort = "too short" }

    /// Sound heard, only silence over at least `summaryMinSeconds`, or too little captured to say.
    public var summary: Summary {
        if heardSound { return .sound }
        return captured >= Int64(rate) * Int64(Self.summaryMinSeconds) ? .capturedOnlySilence : .tooShort
    }

    /// Counts only.
    public var logLine: String {
        let token: String
        switch summary {
        case .sound: token = "sound"
        case .capturedOnlySilence: token = "only_silence"
        case .tooShort: token = "too_short"
        }
        return "mic=\(token) mic_captured_ms=\(captured * 1000 / Int64(rate)) mic_silent_reported=\(silentReported ? 1 : 0)"
    }
}
