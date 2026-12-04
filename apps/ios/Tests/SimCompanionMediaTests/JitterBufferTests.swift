import Foundation
import Testing
@testable import SimCompanionMedia

// The jitter scenarios of media-v1.json (FRAMING.md 7.5), step by step, then the final counters. Mirrors
// JitterBufferVectorTest.kt, so both languages behave the same.
@Suite struct JitterBufferTests {
    @Test(arguments: namedCases("jitter")) func scenario(_ nc: NamedCase) throws {
        let sc = mediaCases("jitter")[nc.index]
        var jb = JitterBuffer<String>()
        for (i, st) in (sc["steps"] as! [[String: Any]]).enumerated() {
            let at = Int64(st["at"] as! Int)
            if st["op"] as? String == "push" {
                let seq = st["seq"] as! Int
                let r = jb.push(sequence: UInt16(seq), timestamp: UInt32(st["ts"] as! Int), flags: UInt8(st["flags"] as! Int),
                                frame: "s\(seq)", nowMs: at)
                #expect(r.rawValue == st["expect"] as? String, "step \(i) push seq \(seq)")
            } else {
                let d = jb.pull(nowMs: at)
                let e = st["expect"] as! [String: Any]
                #expect(d.action.rawValue == e["action"] as? String, "step \(i) pull at \(at)")
                #expect(d.sequence.map(Int.init) == e["seq"] as? Int, "step \(i) seq")
                #expect(d.frame == e["tag"] as? String, "step \(i) tag")
            }
        }
        let f = sc["final"] as! [String: Any]
        let s = jb.stats
        let actual: [String: Int64] = [
            "received": s.received, "accepted": s.accepted, "late": s.late, "duplicate": s.duplicate,
            "overflow": s.overflow, "resets": s.resets, "played": s.played, "fec": s.fec, "plc": s.plc, "lost": s.lost,
            "skipped": s.skipped, "drift_drops": s.driftDrops, "stretched": s.stretched, "underruns": s.underruns,
            "buffering": s.buffering, "depth": Int64(s.depth), "target": Int64(s.target), "jitter_q4": s.jitterQ4,
        ]
        #expect(Set(f.keys).subtracting(["started"]) == Set(actual.keys))
        for (k, v) in actual { #expect(Int64(f[k] as! Int) == v, "\(k)") }
        #expect(f["started"] as? Bool == s.started)
    }

    @Test func depthBoundedAndLogLineCountsOnly() {
        var jb = JitterBuffer<[UInt8]>()
        for i in 0..<500 {
            jb.push(sequence: UInt16(truncatingIfNeeded: i * 7919), timestamp: UInt32(truncatingIfNeeded: i * 960),
                    flags: 0, frame: [0x42], nowMs: Int64(i))
            #expect(jb.depth <= JitterConfig().capacityFrames)
            if i % 3 == 0 { _ = jb.pull(nowMs: Int64(i)) }
        }
        #expect(jb.stats.logLine.hasPrefix("recv=500"))
    }
}
