import Foundation
import Testing
@testable import SimCompanionMedia

// MF1 vectors (packages/test-vectors/media/media-v1.json, Python reference) and constants parity.
// Mirrors MediaFrameVectorTest.kt.
@Suite struct MediaFrameTests {
    @Test func constantsMatchConstantsJson() throws {
        let m = try #require(try loadMediaJSON("packages/protocol/constants.json")["media"] as? [String: Any])
        #expect(m["frame_format"] as? String == "MF1")
        #expect(m["byte_order"] as? String == "big")
        #expect(m["version"] as? Int == Int(MediaConstants.version))
        #expect(m["header_bytes"] as? Int == MediaConstants.headerBytes)
        #expect(m["min_payload_bytes"] as? Int == MediaConstants.minPayloadBytes)
        #expect(m["max_payload_bytes"] as? Int == MediaConstants.maxPayloadBytes)
        #expect(m["timestamp_hz"] as? Int == MediaConstants.timestampHz)
        #expect(m["codecs"] as? [String: Int] == ["opus": Int(MediaConstants.codecOpus)])
        #expect(m["streams"] as? [String: Int]
            == Dictionary(uniqueKeysWithValues: MediaStream.allCases.map { ($0.name, Int($0.rawValue)) }))
        #expect(m["flag_discontinuity"] as? Int == Int(MediaConstants.flagDiscontinuity))
        #expect(m["reserved_flag_mask"] as? Int == Int(MediaConstants.reservedFlagMask))
        #expect(m["frame_errors"] as? [String] == MediaFrameError.allCases.map(\.rawValue))
        #expect(m["push_results"] as? [String] == PushResult.allCases.map(\.rawValue))
        #expect(m["pull_actions"] as? [String] == PullAction.allCases.map(\.rawValue))
        let o = try #require(m["opus"] as? [String: Any])
        #expect(o["sample_rate_hz"] as? Int == MediaConstants.sampleRateHz)
        #expect(o["channels"] as? Int == MediaConstants.channels)
        #expect(o["frame_ms"] as? Int == MediaConstants.frameMs)
        #expect(o["frame_samples"] as? Int == MediaConstants.frameSamples)
        #expect(o["timestamp_ticks_per_frame"] as? Int == Int(MediaConstants.ticksPerFrame))
        #expect(o["application"] as? String == "VOIP")
        #expect(o["bitrate_bps"] as? Int == MediaConstants.bitrateBps)
        #expect(o["complexity"] as? Int == MediaConstants.complexity)
        #expect(o["inband_fec"] as? Bool == MediaConstants.inbandFec)
        #expect(o["expected_packet_loss_percent"] as? Int == MediaConstants.expectedPacketLossPercent)
        #expect(o["dtx"] as? Bool == MediaConstants.dtx)
        #expect(o["max_decoded_samples"] as? Int == MediaConstants.maxDecodedSamples)
        let j = try #require(m["jitter"] as? [String: Int])
        let c = JitterConfig()
        #expect(j == ["initial_target_frames": c.initialTargetFrames, "min_target_frames": c.minTargetFrames,
                      "max_target_frames": c.maxTargetFrames, "capacity_frames": c.capacityFrames,
                      "max_conceal_frames": c.maxConcealFrames, "drift_slack_frames": c.driftSlackFrames,
                      "drift_window_pulls": c.driftWindowPulls, "shrink_after_pulls": c.shrinkAfterPulls])
        let s = try #require(m["send"] as? [String: Any])
        #expect(Set(s.keys) == ["$comment", "max_queued_frames", "max_age_ms", "max_backlog_frames"])
        #expect(s["max_queued_frames"] as? Int == MediaConstants.sendMaxQueuedFrames)
        #expect(s["max_age_ms"] as? Int == Int(MediaConstants.sendMaxAgeMs))
        #expect(s["max_backlog_frames"] as? Int == MediaConstants.sendMaxBacklogFrames)
        // The vector file was generated from these same constants.
        let v = try #require(try loadMediaJSON("packages/test-vectors/media/media-v1.json")["constants"] as? [String: Any])
        let vs = try #require((v["media"] as? [String: Any])?["send"] as? [String: Any])
        #expect(vs["max_queued_frames"] as? Int == MediaConstants.sendMaxQueuedFrames)
        #expect(vs["max_age_ms"] as? Int == Int(MediaConstants.sendMaxAgeMs))
        #expect(vs["max_backlog_frames"] as? Int == MediaConstants.sendMaxBacklogFrames)
    }

    @Test(arguments: namedCases("encode")) func encodeVector(_ nc: NamedCase) throws {
        let c = mediaCases("encode")[nc.index]
        let run = {
            try MediaFrame.encode(codec: UInt8(c["codec"] as! Int), flags: UInt8(c["flags"] as! Int),
                                  stream: UInt8(c["stream"] as! Int), sequence: UInt16(c["seq"] as! Int),
                                  timestamp: UInt32(c["ts"] as! Int), payload: hexToBytes(c["payload"] as! String))
        }
        if let err = c["error"] as? String {
            #expect(throws: MediaFrameError(rawValue: err)!) { try run() }
        } else {
            #expect(bytesToHex(try run()) == c["record"] as! String)
        }
    }

    @Test(arguments: namedCases("decode")) func decodeVector(_ nc: NamedCase) throws {
        let c = mediaCases("decode")[nc.index]
        let record = hexToBytes(c["record"] as! String)
        let expected = (c["expected_stream"] as? Int).map { MediaStream(rawValue: UInt8($0))! }
        if let err = c["error"] as? String {
            #expect(throws: MediaFrameError(rawValue: err)!) { try MediaFrame.decode(record, expected: expected) }
        } else {
            let f = try MediaFrame.decode(record, expected: expected)
            let e = try #require(c["frame"] as? [String: Any])
            #expect(Int(f.codec) == e["codec"] as? Int)
            #expect(Int(f.flags) == e["flags"] as? Int)
            #expect(Int(f.stream.rawValue) == e["stream"] as? Int)
            #expect(Int(f.sequence) == e["seq"] as? Int)
            #expect(Int(f.timestamp) == e["ts"] as? Int)
            #expect(f.payload == hexToBytes(e["payload"] as! String))
            #expect(try MediaFrame.encode(codec: f.codec, flags: f.flags, stream: f.stream.rawValue, sequence: f.sequence,
                                          timestamp: f.timestamp, payload: f.payload) == record)
        }
    }

    @Test func descriptionNeverShowsPayload() throws {
        let f = try MediaFrame.decode(try MediaFrame.encode(stream: .downlink, sequence: 7, timestamp: 960, payload: [0x5A, 0x5A]))
        #expect(!f.description.lowercased().contains("5a"))
        #expect(f.description.contains("bytes=2"))
    }

    @Test func mutatedRecordsOnlyThrowFrameErrors() throws {
        let good = try MediaFrame.encode(stream: .downlink, sequence: 0x1234, timestamp: 0x89AB_CDEF,
                                         payload: (0..<40).map { UInt8(truncatingIfNeeded: $0 * 7) })
        for len in 0...good.count + 2 {
            let r = len <= good.count ? Array(good.prefix(len)) : good + [UInt8](repeating: 0, count: len - good.count)
            _ = try? MediaFrame.decode(r)
        }
        var refused = 0
        for i in 0..<MediaConstants.headerBytes {
            for v in 0...255 {
                var r = good; r[i] = UInt8(v)
                do { _ = try MediaFrame.decode(r) } catch { refused += 1 }
            }
        }
        #expect(refused > 0)
    }
}
