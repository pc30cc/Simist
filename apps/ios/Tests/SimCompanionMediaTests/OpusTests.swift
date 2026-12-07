import Foundation
import Testing
@testable import SimCompanionMedia

// libopus 1.5.2 with the media.opus profile, the sender → receiver path, the cross-language fixtures and the call
// media pipeline. Synthetic signal on the host: none of this is evidence for G2-MEDIA. Mirrors OpusConcentusTest.kt and
// OpusCrossTest.kt; quality is a correlation score, never bytes.
@Suite struct OpusTests {
    let frames = 100

    func roundTrip(drop: Set<Int> = []) throws -> ([Int16], MediaReceiver) {
        let sender = MediaSender(stream: .downlink, encoder: try #require(LibOpusEncoder()),
                                 initialSequence: 65500, initialTimestamp: 0xFFFF_F000)
        let receiver = MediaReceiver(expected: .downlink, decoder: try #require(LibOpusDecoder()))
        var out: [Int16] = []
        var now: Int64 = 0
        var i = 0
        // Pull until every frame of the stream was played or concealed (no tail of concealment after its end).
        while receiver.stats.played + receiver.stats.lost < Int64(frames) {
            if i < frames {
                let rec = try #require(sender.frame(SyntheticSignal.frame(i)))
                if !drop.contains(i) { receiver.onRecord(rec, nowMs: now + 3) }
            }
            i += 1
            now += 20
            let pcm = receiver.pull(nowMs: now)
            if receiver.lastAction != .buffering { out += pcm }
        }
        return (out, receiver)
    }

    @Test func encodesEveryFrameWithinTheLimits() throws {
        let enc = try #require(LibOpusEncoder())
        var total = 0
        for i in 0..<50 {
            let p = try #require(enc.encode(SyntheticSignal.frame(i)))
            #expect((1...MediaConstants.maxPayloadBytes).contains(p.count))
            total += p.count
        }
        #expect((2000...6000).contains(total), "total \(total)")
        #expect(enc.encode([Int16](repeating: 0, count: 319)) == nil)
    }

    @Test func cleanRoundTripCorrelates() throws {
        let (out, rx) = try roundTrip()
        let score = Correlation.score(reference: SyntheticSignal.samples(frames: frames), decoded: out,
                                      from: 2 * 320, to: (frames - 8) * 320)
        #expect(score > 0.9, "correlation \(score)")
        #expect(rx.stats.played == Int64(frames))
        #expect(rx.stats.lost == 0)
        #expect(rx.decodeFailures == 0)
    }

    @Test func singleLossesUseFec() throws {
        let (out, rx) = try roundTrip(drop: [20, 40, 60, 80])
        #expect(rx.stats.fec == 4)
        #expect(rx.stats.plc == 0)
        #expect(rx.decodeFailures == 0)
        let score = Correlation.score(reference: SyntheticSignal.samples(frames: frames), decoded: out,
                                      from: 2 * 320, to: (frames - 8) * 320)
        #expect(score > 0.8, "correlation with FEC \(score)")
    }

    @Test func burstLossUsesPlc() throws {
        let (out, rx) = try roundTrip(drop: [30, 31, 32])
        #expect(rx.stats.plc == 2)
        #expect(rx.stats.fec == 1)
        #expect(out.count == frames * 320)
    }

    @Test func receiverCountsInvalidRecords() throws {
        let rx = MediaReceiver(expected: .downlink, decoder: try #require(LibOpusDecoder()))
        #expect(rx.onRecord([0, 1, 2], nowMs: 0) == nil)
        #expect(rx.onRecord(try MediaFrame.encode(stream: .uplink, sequence: 1, timestamp: 960, payload: [1]), nowMs: 0) == nil)
        #expect(rx.frameErrorCount(.tooShort) == 1)
        #expect(rx.frameErrorCount(.wrongStream) == 1)
        #expect(rx.logLine.contains("TOO_SHORT=1"))
    }

    // Cross-language: libopus decodes what Concentus (Kotlin) encoded, and its own fixture; the Kotlin side decodes
    // libopus-encoded.json. Fixtures come from scripts/media-cross-test.sh.
    func fixtureScore(_ name: String) throws -> Double {
        let obj = try loadMediaJSON("packages/test-vectors/media/opus-cross/\(name)")
        #expect(obj["signal"] as? String == SyntheticSignal.name)
        let n = try #require(obj["frames"] as? Int)
        let dec = try #require(LibOpusDecoder())
        var out: [Int16] = []
        for (i, r) in (obj["records"] as! [String]).enumerated() {
            let f = try MediaFrame.decode(hexToBytes(r))
            #expect(Int(f.sequence) == i)
            out += try #require(dec.decode(f.payload))
        }
        return Correlation.score(reference: SyntheticSignal.samples(frames: n), decoded: out, from: 640, to: (n - 3) * 320)
    }

    @Test func libopusDecodesConcentusFixture() throws {
        let s = try fixtureScore("concentus-encoded.json")
        #expect(s > 0.9, "Concentus to libopus correlation \(s)")
    }

    @Test func libopusDecodesItsOwnFixture() throws {
        let s = try fixtureScore("libopus-encoded.json")
        #expect(s > 0.9, "libopus → libopus correlation \(s)")
    }
}

final class Box<T>: @unchecked Sendable {
    var value: T
    init(_ v: T) { value = v }
}

@Suite struct PipelineTests {
    @Test func chunkerMakesWholeFrames() {
        var c = PcmFrameChunker()
        #expect(c.append([Int16](repeating: 1, count: 100)).isEmpty)
        let f = c.append([Int16](repeating: 2, count: 600))
        #expect(f.count == 2)
        #expect(f.allSatisfy { $0.count == MediaConstants.frameSamples })
        #expect(c.buffered == 60)
    }

    @Test func ringOverwritesOldestAndPadsShortfall() {
        let r = SampleRing(capacity: 4)
        r.write([1, 2, 3, 4, 5, 6])
        #expect(r.available == 4)
        #expect(r.overwritten == 2)
        var out = [Float](repeating: -1, count: 6)
        let n = out.withUnsafeMutableBufferPointer { r.read(into: $0.baseAddress!, 6) }
        #expect(n == 4)
        #expect(out == [3, 4, 5, 6, 0, 0])
        #expect(r.shortfall == 2)
    }

    /// Gateway-side sender → records → the companion pipeline → ring; captured audio → uplink records → decoder.
    @Test func pipelineCarriesBothDirections() throws {
        let clock = Box<Int64>(0)
        let sent = Box<[[UInt8]]>([])
        let made = CallMediaPipeline(clock: { clock.value }, sendRecord: { sent.value.append($0) })
        let pipeline = try #require(made)
        let gateway = MediaSender(stream: .downlink, encoder: try #require(LibOpusEncoder()))
        var played: [Float] = []
        var tmp = [Float](repeating: 0, count: MediaConstants.frameSamples)
        for i in 0..<60 {
            clock.value = Int64(i * 20)
            pipeline.receive(record: try #require(gateway.frame(SyntheticSignal.frame(i))))
            pipeline.fillPlayout()
            // The render thread consumes one frame per 20 ms.
            tmp.withUnsafeMutableBufferPointer { _ = pipeline.ring.read(into: $0.baseAddress!, MediaConstants.frameSamples) }
            played += tmp
            // Capture in odd chunk sizes.
            pipeline.captured(Array(SyntheticSignal.frame(i).prefix(200)))
            pipeline.captured(Array(SyntheticSignal.frame(i).suffix(120)))
        }
        #expect(sent.value.count == 60)
        let first = try MediaFrame.decode(sent.value[0], expected: .uplink)
        #expect(first.discontinuity)
        let dec = try #require(LibOpusDecoder())
        var up: [Int16] = []
        for r in sent.value { up += try #require(dec.decode(try MediaFrame.decode(r).payload)) }
        let upScore = Correlation.score(reference: SyntheticSignal.samples(frames: 60), decoded: up, from: 640, to: 57 * 320)
        #expect(upScore > 0.9, "uplink correlation \(upScore)")
        let downPcm = played.map { Int16(clamping: Int(($0 * 32768).rounded())) }
        let start = try #require(downPcm.firstIndex { $0 != 0 })
        let downScore = Correlation.score(reference: SyntheticSignal.samples(frames: 60), decoded: Array(downPcm[start...]),
                                          from: 640, to: 50 * 320)
        #expect(downScore > 0.9, "downlink correlation \(downScore)")
        #expect(pipeline.receiverStats.played > 50)
        #expect(!pipeline.logLine.isEmpty)
    }

    /// Local mute (audio r2 U4): while muted the uplink decodes to near-silence (below -50 dBFS RMS) and the sequence
    /// and timestamp stay continuous; after unmute it correlates with the signal again.
    @Test func muteSendsSilenceWithAContinuousSequence() throws {
        let sent = Box<[[UInt8]]>([])
        let made = CallMediaPipeline(clock: { 0 }, sendRecord: { sent.value.append($0) })
        let pipeline = try #require(made)
        for i in 0..<100 {
            if i == 30 { pipeline.setUplinkMuted(true) }
            if i == 60 { pipeline.setUplinkMuted(false) }
            pipeline.captured(SyntheticSignal.frame(i))
        }
        #expect(!pipeline.uplinkMuted)
        #expect(sent.value.count == 100)
        let frames = try sent.value.map { try MediaFrame.decode($0, expected: .uplink) }
        for (k, f) in frames.enumerated() {
            #expect(f.sequence == UInt16(k) && f.timestamp == UInt32(k) * MediaConstants.ticksPerFrame, "frame \(k)")
        }
        #expect(frames.filter(\.discontinuity).count == 1, "mute is not a new stream")
        let dec = try #require(LibOpusDecoder())
        var pcm: [Int16] = []
        for f in frames { pcm += try #require(dec.decode(f.payload)) }
        // The muted span, after two frames of the codec's own tail.
        let muted = pcm[(32 * 320)..<(60 * 320)]
        let rms = (muted.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(muted.count)).squareRoot()
        #expect(rms < 104, "muted RMS \(rms) (-50 dBFS is about 104)")
        let speech = pcm[(5 * 320)..<(28 * 320)]
        let speechRms = (speech.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(speech.count)).squareRoot()
        #expect(speechRms > 1000, "unmuted RMS \(speechRms)")
        let score = Correlation.score(reference: SyntheticSignal.samples(frames: 100), decoded: pcm,
                                      from: 64 * 320, to: 97 * 320)
        #expect(score > 0.9, "correlation after unmute \(score)")
        #expect(pipeline.summary.uplinkMuted == 30)
        #expect(pipeline.summary.uplinkSent == 100)
    }
}
