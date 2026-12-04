import Foundation

/// `media.jitter` (PROPOSED defaults; counts are 20 ms frames, pulls are playout ticks).
public struct JitterConfig: Sendable, Equatable {
    public var initialTargetFrames = 3
    public var minTargetFrames = 2
    public var maxTargetFrames = 10
    public var capacityFrames = 50
    public var maxConcealFrames = 5
    public var driftSlackFrames = 2
    public var driftWindowPulls = 50
    public var shrinkAfterPulls = 500
    public init() {}
}

/// `media.push_results`.
public enum PushResult: String, CaseIterable, Sendable { case accepted = "ACCEPTED", reset = "RESET", late = "LATE", duplicate = "DUPLICATE" }

/// `media.pull_actions`.
public enum PullAction: String, CaseIterable, Sendable {
    case buffering = "BUFFERING", play = "PLAY", fec = "FEC", plc = "PLC", stretch = "STRETCH"
}

/// What to play for one 20 ms tick. play: decode `frame`. fec: rebuild `sequence` from `frame`'s in-band FEC (the next
/// frame, which stays queued). plc / stretch: the decoder's concealment. buffering: silence.
public struct PullDecision<T> {
    public let action: PullAction
    public let sequence: UInt16?
    public let frame: T?
}

/// Counters of a jitter buffer: numbers only, safe to log.
public struct JitterStats: Sendable, Equatable {
    public var received: Int64 = 0, accepted: Int64 = 0, late: Int64 = 0, duplicate: Int64 = 0, overflow: Int64 = 0
    public var resets: Int64 = 0, played: Int64 = 0, fec: Int64 = 0, plc: Int64 = 0, lost: Int64 = 0, skipped: Int64 = 0
    public var driftDrops: Int64 = 0, stretched: Int64 = 0, underruns: Int64 = 0, buffering: Int64 = 0
    public var depth = 0, target = 0, started = false, jitterQ4: Int64 = 0

    public var lossPercent: Double { played + lost == 0 ? 0 : 100 * Double(lost) / Double(played + lost) }
    public var latePercent: Double { received == 0 ? 0 : 100 * Double(late) / Double(received) }
    public var jitterMs: Double { Double(jitterQ4) / 16 / Double(MediaConstants.timestampHz / 1000) }

    public var logLine: String {
        "recv=\(received) played=\(played) fec=\(fec) plc=\(plc) lost=\(lost) (\(String(format: "%.1f", lossPercent))%) "
            + "late=\(late) (\(String(format: "%.1f", latePercent))%) dup=\(duplicate) ovf=\(overflow) drift_drop=\(driftDrops) "
            + "stretch=\(stretched) underruns=\(underruns) resets=\(resets) depth=\(depth) target=\(target) "
            + "jitter_ms=\(String(format: "%.1f", jitterMs))"
    }
}

/// The receiver's jitter buffer (FRAMING.md 7.5); the same rules as Kotlin's JitterBuffer and the Python reference.
/// Not thread safe: the owner serialises push and pull. Deterministic: the clock is the `nowMs` argument (monotonic
/// milliseconds, injected).
public struct JitterBuffer<T> {
    private let config: JitterConfig
    private var buf: [Int64: T] = [:]
    private var started = false
    private var next: Int64?
    private var highest: Int64?
    private var concealRun = 0, overDepthRun = 0, underDepthRun = 0, cleanPulls = 0
    private var prevArrival: (now: Int64, ts: UInt32)?
    private var counters = JitterStats()
    public private(set) var target: Int

    public init(config: JitterConfig = JitterConfig()) {
        self.config = config
        target = config.initialTargetFrames
    }

    public var depth: Int { buf.count }

    public var stats: JitterStats {
        var s = counters
        s.depth = buf.count; s.target = target; s.started = started
        return s
    }

    private func unwrap(_ seq: UInt16) -> Int64 {
        guard let h = highest else { return Int64(seq) }
        var delta = (Int64(seq) - (h & 0xFFFF)) & 0xFFFF
        if delta >= 0x8000 { delta -= 0x10000 }
        return h + delta
    }

    private mutating func forget() {
        buf.removeAll(); started = false; next = nil; highest = nil
        concealRun = 0; overDepthRun = 0; underDepthRun = 0; cleanPulls = 0; prevArrival = nil
    }

    private mutating func noteArrival(_ ts: UInt32, _ now: Int64) {
        if let p = prevArrival {
            let tsDelta = Int64(Int32(bitPattern: ts &- p.ts))
            let d = abs((now - p.now) * Int64(MediaConstants.timestampHz / 1000) - tsDelta)
            counters.jitterQ4 += d - ((counters.jitterQ4 + 8) >> 4)
        }
        prevArrival = (now, ts)
    }

    @discardableResult
    public mutating func push(sequence: UInt16, timestamp: UInt32, flags: UInt8, frame: T, nowMs: Int64) -> PushResult {
        counters.received += 1
        var result = PushResult.accepted
        if flags & MediaConstants.flagDiscontinuity != 0 && highest != nil {
            forget(); counters.resets += 1; result = .reset
        }
        let ext = unwrap(sequence)
        if let n = next, ext < n {
            counters.late += 1
            target = min(config.maxTargetFrames, target + 1)
            cleanPulls = 0
            noteArrival(timestamp, nowMs)
            return .late
        }
        if buf[ext] != nil {
            counters.duplicate += 1
            return .duplicate
        }
        if let n = next, ext >= n + Int64(config.capacityFrames) {
            forget(); counters.resets += 1; result = .reset
        }
        noteArrival(timestamp, nowMs)
        buf[ext] = frame
        highest = highest.map { max($0, ext) } ?? ext
        counters.accepted += 1
        if buf.count > config.capacityFrames, let lowest = buf.keys.min() {
            buf.removeValue(forKey: lowest)
            counters.overflow += 1
        }
        return result
    }

    private static func wire(_ v: Int64) -> UInt16 { UInt16(truncatingIfNeeded: v & 0xFFFF) }

    /// One playout tick (20 ms).
    public mutating func pull(nowMs: Int64) -> PullDecision<T> {
        if !started {
            if !buf.isEmpty && buf.count >= target, let first = buf.keys.min() {
                started = true
                next = first
                concealRun = 0; overDepthRun = 0; underDepthRun = 0
            } else {
                counters.buffering += 1
                return PullDecision(action: .buffering, sequence: nil, frame: nil)
            }
        }
        var n = next!
        let depth = buf.count
        overDepthRun = depth > target + config.driftSlackFrames ? overDepthRun + 1 : 0
        underDepthRun = depth < target ? underDepthRun + 1 : 0
        if overDepthRun >= config.driftWindowPulls {
            overDepthRun = 0
            buf.removeValue(forKey: n)
            counters.driftDrops += 1
            n += 1
        } else if underDepthRun >= config.driftWindowPulls && concealRun == 0 {
            underDepthRun = 0
            counters.stretched += 1
            next = n
            return PullDecision(action: .stretch, sequence: Self.wire(n), frame: nil)
        }
        if buf[n] == nil && buf[n + 1] == nil && concealRun >= config.maxConcealFrames {
            if buf.isEmpty {
                // Underrun: the concealed frames may still come (a paused sender); give their numbers back.
                next = n - Int64(concealRun)
                started = false
                counters.underruns += 1
                target = min(config.maxTargetFrames, target + 1)
                concealRun = 0
                cleanPulls = 0
                counters.buffering += 1
                return PullDecision(action: .buffering, sequence: nil, frame: nil)
            }
            let first = buf.keys.min()!
            counters.skipped += first - n
            counters.lost += first - n
            n = first
        }
        let seq = n
        if let frame = buf.removeValue(forKey: seq) {
            next = n + 1
            concealRun = 0
            counters.played += 1
            cleanPulls += 1
            if cleanPulls >= config.shrinkAfterPulls {
                cleanPulls = 0
                if target > config.minTargetFrames { target -= 1 }
            }
            return PullDecision(action: .play, sequence: Self.wire(seq), frame: frame)
        }
        next = n + 1
        counters.lost += 1
        cleanPulls = 0
        if let following = buf[seq + 1] {
            counters.fec += 1
            return PullDecision(action: .fec, sequence: Self.wire(seq), frame: following)
        }
        concealRun += 1
        counters.plc += 1
        return PullDecision(action: .plc, sequence: Self.wire(seq), frame: nil)
    }

    /// Forgets everything (end of a call); counters stay for the final log line.
    public mutating func clear() { forget() }
}
