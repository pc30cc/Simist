import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// A small mutex for the audio render thread: `os_unfair_lock` on Apple platforms, a pthread mutex elsewhere. Every
/// critical section that uses it is a few array copies long; nothing allocates or logs while holding it.
public final class AudioLock: @unchecked Sendable {
    #if canImport(Darwin)
    private let l: UnsafeMutablePointer<os_unfair_lock>
    public init() { l = .allocate(capacity: 1); l.initialize(to: os_unfair_lock()) }
    deinit { l.deinitialize(count: 1); l.deallocate() }
    public func lock() { os_unfair_lock_lock(l) }
    public func unlock() { os_unfair_lock_unlock(l) }
    #else
    private let m: UnsafeMutablePointer<pthread_mutex_t>
    public init() { m = .allocate(capacity: 1); m.initialize(to: pthread_mutex_t()); pthread_mutex_init(m, nil) }
    deinit { pthread_mutex_destroy(m); m.deinitialize(count: 1); m.deallocate() }
    public func lock() { pthread_mutex_lock(m) }
    public func unlock() { pthread_mutex_unlock(m) }
    #endif
    @inline(__always) public func with<R>(_ body: () throws -> R) rethrows -> R { lock(); defer { unlock() }; return try body() }
}

/// Fixed-size Float sample ring between the playout feeder and the audio render thread. Preallocated; the render side
/// only copies under `AudioLock`. When full, a write drops the oldest samples (counted).
public final class SampleRing: @unchecked Sendable {
    private let lock = AudioLock()
    private let buf: UnsafeMutablePointer<Float>
    public let capacity: Int
    private var r = 0, w = 0, count = 0
    private var _overwritten = 0, _shortfall = 0

    public init(capacity: Int) {
        precondition(capacity > 0)
        self.capacity = capacity
        buf = .allocate(capacity: capacity)
        buf.initialize(repeating: 0, count: capacity)
    }
    deinit { buf.deallocate() }

    public var available: Int { lock.with { count } }
    /// Samples dropped because the ring was full / samples the render thread asked for and did not get.
    public var overwritten: Int { lock.with { _overwritten } }
    public var shortfall: Int { lock.with { _shortfall } }

    public func write(_ src: [Float]) {
        lock.with {
            for s in src {
                buf[w] = s
                w = (w + 1) % capacity
                if count == capacity { r = (r + 1) % capacity; _overwritten += 1 } else { count += 1 }
            }
        }
    }

    /// Render thread: fills `n` samples (zeros past the available audio), returns how many were real.
    @discardableResult
    public func read(into dst: UnsafeMutablePointer<Float>, _ n: Int) -> Int {
        lock.with {
            let k = min(n, count)
            for i in 0..<k { dst[i] = buf[r]; r = (r + 1) % capacity }
            count -= k
            if k < n { for i in k..<n { dst[i] = 0 }; _shortfall += n - k }
            return k
        }
    }

    public func clear() { lock.with { r = 0; w = 0; count = 0 } }
}

/// Collects captured samples of any chunk size into 20 ms frames (`MediaConstants.frameSamples`).
public struct PcmFrameChunker: Sendable {
    private var pending: [Int16] = []
    public init() {}

    public mutating func append(_ samples: [Int16]) -> [[Int16]] {
        pending.append(contentsOf: samples)
        var frames: [[Int16]] = []
        let n = MediaConstants.frameSamples
        while pending.count >= n {
            frames.append(Array(pending.prefix(n)))
            pending.removeFirst(n)
        }
        return frames
    }

    public var buffered: Int { pending.count }
    public mutating func reset() { pending.removeAll() }
}

/// The companion's call media path, independent of the platform audio API: downlink MF1 records → jitter buffer →
/// Opus decode → a sample ring the render thread reads; captured 16 kHz mono samples → 20 ms frames → Opus → uplink
/// MF1 records. The playout ticks follow the audio device's consumption: `fillPlayout()` pulls a frame whenever the
/// ring holds less than `lowWaterFrames` frames. Thread safe; the clock (monotonic ms) is injected. Logs counts only.
public final class CallMediaPipeline: @unchecked Sendable {
    public static let lowWaterFrames = 2

    private let lock = AudioLock()
    private let receiver: MediaReceiver
    private let sender: MediaSender
    private var chunker = PcmFrameChunker()
    private let sendRecord: @Sendable ([UInt8]) -> Void
    private let clock: @Sendable () -> Int64
    public let ring: SampleRing

    public init(encoder: VoiceEncoder, decoder: VoiceDecoder, config: JitterConfig = JitterConfig(),
                clock: @escaping @Sendable () -> Int64, sendRecord: @escaping @Sendable ([UInt8]) -> Void) {
        receiver = MediaReceiver(expected: .downlink, decoder: decoder, config: config)
        sender = MediaSender(stream: .uplink, encoder: encoder)
        self.clock = clock
        self.sendRecord = sendRecord
        ring = SampleRing(capacity: MediaConstants.frameSamples * (CallMediaPipeline.lowWaterFrames + 8))
    }

    /// libopus encoder and decoder with the media.opus profile; nil if libopus refused to start.
    public convenience init?(clock: @escaping @Sendable () -> Int64, sendRecord: @escaping @Sendable ([UInt8]) -> Void) {
        guard let e = LibOpusEncoder(), let d = LibOpusDecoder() else { return nil }
        self.init(encoder: e, decoder: d, clock: clock, sendRecord: sendRecord)
    }

    /// A record from the media channel (any thread).
    public func receive(record: [UInt8]) {
        let now = clock()
        lock.with { _ = receiver.onRecord(record, nowMs: now) }
    }

    /// Captured microphone samples, already 16 kHz mono 16-bit (any chunk size). Sends one record per full frame.
    public func captured(_ samples: [Int16]) {
        let records: [[UInt8]] = lock.with {
            chunker.append(samples).compactMap { sender.frame($0) }
        }
        for r in records { sendRecord(r) }
    }

    /// Keeps the ring at `lowWaterFrames` frames or more; returns the frames pulled. Called from a timer on the media
    /// queue (every 10 ms) or after each render; never from the render thread itself.
    @discardableResult
    public func fillPlayout() -> Int {
        var pulled = 0
        while ring.available < CallMediaPipeline.lowWaterFrames * MediaConstants.frameSamples {
            let now = clock()
            let pcm = lock.with { receiver.pull(nowMs: now) }
            ring.write(pcm.map { Float($0) / 32768 })
            pulled += 1
        }
        return pulled
    }

    /// The next uplink frame starts a new stream (after the audio route changed or the engine restarted).
    public func restartUplink() { lock.with { sender.restart(); chunker.reset() } }

    public func resetDownlink() { lock.with { receiver.reset() }; ring.clear() }

    public var receiverStats: JitterStats { lock.with { receiver.stats } }

    /// Counts only: never samples or payload bytes.
    public var logLine: String {
        lock.with { "\(receiver.logLine) | \(sender.logLine) | ring_overwritten=\(ring.overwritten) ring_shortfall=\(ring.shortfall)" }
    }
}
