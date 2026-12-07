import Foundation
import Testing
@testable import SimCompanionMedia

/// The iPhone capture and playout timing pieces (audio r2 U4): the sink node's strided ring write, the pump's read,
/// the playout low-water mark that follows the render request size, downlink arrival timing and the end-of-call summary.
/// Synthetic data on the host only.
@Suite struct PipelineTimingTests {
    /// An interleaved 3-channel buffer: only channel 0 is stored.
    @Test func aStridedWriteStoresChannelZeroOnly() {
        let frames = 6
        var interleaved: [Float] = []
        for i in 0..<frames { interleaved += [Float(i + 1), -100, -200] }
        let r = SampleRing(capacity: 16)
        interleaved.withUnsafeBufferPointer { r.write(from: $0.baseAddress!, count: frames, stride: 3) }
        #expect(r.available == frames)
        var out = [Float](repeating: 0, count: 10)
        let n = out.withUnsafeMutableBufferPointer { r.readAvailable(into: $0.baseAddress!, max: 10) }
        #expect(n == frames)
        #expect(Array(out.prefix(n)) == [1, 2, 3, 4, 5, 6])
        // A planar buffer (stride 1), and a stride below 1 read as 1.
        let planar: [Float] = [7, 8, 9]
        planar.withUnsafeBufferPointer { r.write(from: $0.baseAddress!, count: 3, stride: 1) }
        planar.withUnsafeBufferPointer { r.write(from: $0.baseAddress!, count: 3, stride: 0) }
        let m = out.withUnsafeMutableBufferPointer { r.readAvailable(into: $0.baseAddress!, max: 10) }
        #expect(Array(out.prefix(m)) == [7, 8, 9, 7, 8, 9])
    }

    /// Wrap-around keeps order; a full ring drops the oldest (counted); readAvailable never pads.
    @Test func wrapAroundAndReadAvailable() {
        let r = SampleRing(capacity: 5)
        let a: [Float] = [1, 2, 3, 4]
        a.withUnsafeBufferPointer { r.write(from: $0.baseAddress!, count: 4, stride: 1) }
        var out = [Float](repeating: -1, count: 8)
        #expect(out.withUnsafeMutableBufferPointer { r.readAvailable(into: $0.baseAddress!, max: 3) } == 3)
        #expect(Array(out.prefix(3)) == [1, 2, 3])
        let b: [Float] = [5, 6, 7, 8, 9, 10]
        b.withUnsafeBufferPointer { r.write(from: $0.baseAddress!, count: 6, stride: 1) }
        #expect(r.available == 5)
        #expect(r.overwritten == 2)
        out = [Float](repeating: -1, count: 8)
        let n = out.withUnsafeMutableBufferPointer { r.readAvailable(into: $0.baseAddress!, max: 8) }
        #expect(n == 5)
        #expect(out == [6, 7, 8, 9, 10, -1, -1, -1])
        #expect(r.shortfall == 0, "the pump's read is not a render shortfall")
        #expect(out.withUnsafeMutableBufferPointer { r.readAvailable(into: $0.baseAddress!, max: 8) } == 0)
    }

    /// The largest render request is recorded; the low-water mark is max(480, largest + 160), capped one frame below
    /// the ring's capacity.
    @Test func lowWaterFollowsTheLargestReadWithinItsBounds() throws {
        let made = CallMediaPipeline(clock: { 0 }, sendRecord: { _ in })
        let pipeline = try #require(made)
        let cap = pipeline.ring.capacity
        #expect(cap == MediaConstants.frameSamples * CallMediaPipeline.ringFrames)
        #expect(pipeline.lowWaterSamples == 480, "nothing rendered yet: 30 ms")
        var tmp = [Float](repeating: 0, count: 4000)
        for (request, expected) in [(160, 480), (320, 480), (341, 501), (1024, 1184), (300, 1184), (3000, cap - 320)] {
            tmp.withUnsafeMutableBufferPointer { _ = pipeline.ring.read(into: $0.baseAddress!, request) }
            #expect(pipeline.lowWaterSamples == expected, "after a request of \(request)")
        }
        #expect(pipeline.ring.largestRead == 3000)
    }

    /// The feeder tops the ring up to the low-water mark in whole frames: two frames for the initial 30 ms, three once
    /// a render request of 800 samples raised the mark to 960.
    @Test func fillPlayoutStopsAtTheLowWaterMark() throws {
        let made = CallMediaPipeline(clock: { 0 }, sendRecord: { _ in })
        let pipeline = try #require(made)
        #expect(pipeline.fillPlayout() == 2, "480 samples need two 320-sample frames")
        #expect(pipeline.ring.available == 640)
        var tmp = [Float](repeating: 0, count: 2000)
        tmp.withUnsafeMutableBufferPointer { _ = pipeline.ring.read(into: $0.baseAddress!, 800) }
        // Largest read 800: the mark is 960; the ring is empty after the 800-sample request (640 were there).
        #expect(pipeline.lowWaterSamples == 960)
        #expect(pipeline.fillPlayout() == 3)
        #expect(pipeline.ring.available == 960)
    }

    /// Review round 1: one large render request raises the mark only for the window it fell in and the next one
    /// (2 s each of 16 kHz playout); then the mark follows the requests the device makes now.
    @Test func lowWaterForgetsALargeRequestAfterTwoWindows() throws {
        let made = CallMediaPipeline(clock: { 0 }, sendRecord: { _ in })
        let pipeline = try #require(made)
        let cap = pipeline.ring.capacity
        #expect(SampleRing.readWindowSamples == 32_000)
        var tmp = [Float](repeating: 0, count: 4096)
        func render(_ n: Int, times: Int = 1) {
            for _ in 0..<times { tmp.withUnsafeMutableBufferPointer { _ = pipeline.ring.read(into: $0.baseAddress!, n) } }
        }
        render(160, times: 10)
        render(4000) // a route change asks for 250 ms once
        #expect(pipeline.lowWaterSamples == cap - 320, "capped one frame below capacity")
        // The rest of this window (32 000 - 1600 - 4000 = 26 400 samples, 165 requests of 160) still remembers it ...
        render(160, times: 164)
        #expect(pipeline.ring.largestRead == 4000)
        render(160) // ... the window closes with this request: the next window still remembers it
        #expect(pipeline.ring.largestRead == 4000, "the previous window's largest still counts")
        render(160, times: 199) // 31 840 samples into the next window
        #expect(pipeline.ring.largestRead == 4000)
        render(160) // the second window closes: the large request is forgotten
        #expect(pipeline.ring.largestRead == 160)
        #expect(pipeline.lowWaterSamples == 480)
        #expect(pipeline.ring.largestReadSeen == 4000, "the summary keeps the largest of the call")
        #expect(pipeline.summary.largestRead == 4000)
    }

    /// Review round 1: the downlink reset (an interruption ended) and a rebuilt engine forget the request sizes at once.
    @Test func resetDownlinkAndRebuildForgetTheRequestSize() throws {
        let made = CallMediaPipeline(clock: { 0 }, sendRecord: { _ in })
        let pipeline = try #require(made)
        var tmp = [Float](repeating: 0, count: 2048)
        tmp.withUnsafeMutableBufferPointer { _ = pipeline.ring.read(into: $0.baseAddress!, 1024) }
        #expect(pipeline.lowWaterSamples == 1184)
        pipeline.resetDownlink()
        #expect(pipeline.ring.largestRead == 0)
        #expect(pipeline.lowWaterSamples == 480)
        tmp.withUnsafeMutableBufferPointer { _ = pipeline.ring.read(into: $0.baseAddress!, 1024) }
        #expect(pipeline.fillPlayout() == 4, "1184 samples need four frames")
        pipeline.resetRenderSize()
        #expect(pipeline.ring.largestRead == 0)
        #expect(pipeline.lowWaterSamples == 480)
        #expect(pipeline.ring.available == 1280, "a rebuild keeps the audio already queued")
        #expect(pipeline.ring.largestReadSeen == 1024)
    }

    /// Review round 1: a pipeline made for a muted call sends silence from its very first frame (an engine start or a
    /// start retry while muted never leaks the microphone), and follows unmute afterwards.
    @Test func aPipelineMadeMutedSendsSilenceFromItsFirstFrame() throws {
        let sent = Box<[[UInt8]]>([])
        let made = CallMediaPipeline(uplinkMuted: true, clock: { 0 }, sendRecord: { sent.value.append($0) })
        let pipeline = try #require(made)
        #expect(pipeline.uplinkMuted)
        for i in 0..<10 { pipeline.captured(SyntheticSignal.frame(i)) }
        #expect(sent.value.count == 10)
        #expect(pipeline.summary.uplinkMuted == 10, "every frame from the first was muted")
        let dec = try #require(LibOpusDecoder())
        var pcm: [Int16] = []
        for r in sent.value { pcm += try #require(dec.decode(try MediaFrame.decode(r, expected: .uplink).payload)) }
        let peak = pcm.map { abs(Int($0)) }.max() ?? 0
        #expect(peak < 104, "muted from the first frame: peak \(peak)")
        pipeline.setUplinkMuted(false)
        pipeline.captured(SyntheticSignal.frame(10))
        #expect(pipeline.summary.uplinkMuted == 10)
        #expect(pipeline.summary.uplinkSent == 11)
        // The default is unmuted.
        let madePlain = CallMediaPipeline(clock: { 0 }, sendRecord: { _ in })
        let plain = try #require(madePlain)
        #expect(!plain.uplinkMuted)
    }

    /// FrameTiming on synthetic arrival times.
    @Test func frameTimingOnSyntheticArrivals() {
        var t = FrameTiming()
        #expect(t.gaps == 0 && t.meanDeviationMs == 0)
        // Gaps: 20, 20, 15, 25, 77 (a hold-up), 3, 20.
        for ms: Int64 in [0, 20, 40, 55, 80, 157, 160, 180] { t.arrival(nowMs: ms) }
        #expect(t.arrivals == 8)
        #expect(t.gaps == 7)
        #expect(t.worstGapMs == 77)
        #expect(t.gapsOver50Ms == 1)
        // |dev|: 0, 0, 5, 5, 57, 17, 0 = 84 over 7 gaps.
        #expect(abs(t.meanDeviationMs - 12.0) < 1e-9)
        #expect(t.logLine == "arrivals=8 gap_dev_ms=12.0 gap_worst_ms=77 gaps_over_50ms=1")
        // A gap of exactly 50 ms is not over 50; a clock going back counts as a zero gap.
        var u = FrameTiming()
        for ms: Int64 in [100, 150, 140] { u.arrival(nowMs: ms) }
        #expect(u.gapsOver50Ms == 0)
        #expect(u.worstGapMs == 50)
    }

    /// The end-of-call summary carries counts only.
    @Test func summaryLineCarriesCountsOnly() throws {
        let clock = Box<Int64>(0)
        let made = CallMediaPipeline(clock: { clock.value }, sendRecord: { _ in })
        let pipeline = try #require(made)
        let gateway = MediaSender(stream: .downlink, encoder: try #require(LibOpusEncoder()))
        for i in 0..<10 {
            clock.value = Int64(i * 20)
            pipeline.receive(record: try #require(gateway.frame(SyntheticSignal.frame(i))))
            pipeline.captured(SyntheticSignal.frame(i))
        }
        pipeline.setUplinkMuted(true)
        pipeline.captured(SyntheticSignal.frame(10))
        let s = pipeline.summary
        #expect(s.uplinkSent == 11 && s.uplinkMuted == 1)
        #expect(s.timing.arrivals == 10)
        let line = s.logLine
        // key=value pairs whose values are numbers (a percentage in brackets for loss and late).
        let pattern = #"^rx( [a-z_0-9]+=-?[0-9]+(\.[0-9]+)?( \([0-9]+\.[0-9]%\))?)+$"#
        #expect(line.range(of: pattern, options: .regularExpression) != nil, "\(line)")
        #expect(line.contains("tx_muted=1"))
    }
}
