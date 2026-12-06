/// Arrival timing of a media stream's records (audio r2 U4; the gateway mirrors it in Kotlin): the gap between
/// consecutive arrivals against the 20 ms frame interval. Pure, counts only; the clock is the caller's (monotonic ms).
///
/// - `meanDeviationMs`: the mean of |gap − 20 ms| over all gaps;
/// - `worstGapMs`: the longest gap;
/// - `gapsOver50Ms`: gaps longer than 50 ms (a Bluetooth hold-up of more than two frames).
public struct FrameTiming: Sendable, Equatable {
    public static let frameMs: Int64 = 20
    public static let longGapMs: Int64 = 50

    public private(set) var arrivals: Int64 = 0
    public private(set) var worstGapMs: Int64 = 0
    public private(set) var gapsOver50Ms: Int64 = 0
    private var last: Int64?
    private var sumDeviationMs: Int64 = 0

    public init() {}

    public mutating func arrival(nowMs: Int64) {
        arrivals += 1
        defer { last = nowMs }
        guard let last else { return }
        let gap = Swift.max(nowMs - last, 0)
        sumDeviationMs += abs(gap - Self.frameMs)
        if gap > worstGapMs { worstGapMs = gap }
        if gap > Self.longGapMs { gapsOver50Ms += 1 }
    }

    /// Gaps measured (one fewer than the arrivals).
    public var gaps: Int64 { Swift.max(arrivals - 1, 0) }

    public var meanDeviationMs: Double { gaps == 0 ? 0 : Double(sumDeviationMs) / Double(gaps) }

    /// Counts only.
    public var logLine: String {
        "arrivals=\(arrivals) gap_dev_ms=\(Self.oneDecimal(meanDeviationMs)) gap_worst_ms=\(worstGapMs) gaps_over_50ms=\(gapsOver50Ms)"
    }

    private static func oneDecimal(_ v: Double) -> String {
        let tenths = Int64((v * 10).rounded())
        return "\(tenths / 10).\(tenths % 10)"
    }
}
