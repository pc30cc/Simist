import Foundation

/// Synthetic test signal "synthetic-v1" (the same formula as the Kotlin tests' SyntheticSignal.kt): three tones under
/// a slow amplitude envelope, 16 kHz mono. Test data only (tests and sc-opus-tool); never call audio, never evidence
/// for G2-MEDIA.
public enum SyntheticSignal {
    public static let name = "synthetic-v1"

    public static func sample(_ n: Int) -> Int16 {
        let t = Double(n) / Double(MediaConstants.sampleRateHz)
        let env = 0.6 + 0.4 * sin(2 * .pi * 3 * t)
        let s = env * (0.35 * sin(2 * .pi * 220 * t) + 0.2 * sin(2 * .pi * 660 * t + 0.3) + 0.1 * sin(2 * .pi * 1430 * t + 1.1))
        return Int16(clamping: Int((s * 30000).rounded()))
    }

    public static func frame(_ index: Int) -> [Int16] {
        (0..<MediaConstants.frameSamples).map { sample(index * MediaConstants.frameSamples + $0) }
    }

    public static func samples(frames: Int) -> [Int16] { (0..<frames * MediaConstants.frameSamples).map(sample) }
}

public enum Correlation {
    /// Best normalised cross-correlation of `decoded` against `reference` for a codec delay of 0...`maxLag` samples,
    /// over reference[from..<to]. 1.0 = identical shape; independent of gain.
    public static func score(reference: [Int16], decoded: [Int16], from: Int, to: Int, maxLag: Int = 640) -> Double {
        var best = -1.0
        for lag in 0...maxLag {
            if to + lag > decoded.count { break }
            var xy = 0.0, xx = 0.0, yy = 0.0
            for i in from..<to {
                let x = Double(reference[i]), y = Double(decoded[i + lag])
                xy += x * y; xx += x * x; yy += y * y
            }
            if xx > 0 && yy > 0 { best = max(best, xy / (xx * yy).squareRoot()) }
        }
        return best
    }
}
