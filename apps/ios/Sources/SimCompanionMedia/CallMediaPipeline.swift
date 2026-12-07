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

/// Fixed-size Float sample ring between a real-time audio thread and a timer: the playout feeder and the render thread,
/// or the capture sink node and the capture pump. Preallocated; the real-time side only copies under `AudioLock`. When
/// full, a write drops the oldest samples (counted).
///
/// Render request sizes (review round 1): `largestRead` is the largest request of the current and the previous window
/// of `readWindowSamples` samples read (2 s of 16 kHz playout), so one large request (a route change, a rebuild) stops
/// raising the playout low-water mark after at most two windows; `clear()` and `resetReadSizes()` forget it at once.
/// `largestReadSeen` keeps the largest of the ring's life for the end-of-call summary.
public final class SampleRing: @unchecked Sendable {
    /// The window of `largestRead`, in samples read.
    public static let readWindowSamples = 32_000

    private let lock = AudioLock()
    private let buf: UnsafeMutablePointer<Float>
    public let capacity: Int
    private let readWindow: Int
    private var r = 0, w = 0, count = 0
    private var _overwritten = 0, _shortfall = 0, _largestSeen = 0
    private var windowMax = 0, previousWindowMax = 0, windowRead = 0

    public init(capacity: Int, readWindow: Int = SampleRing.readWindowSamples) {
        precondition(capacity > 0 && readWindow > 0)
        self.capacity = capacity
        self.readWindow = readWindow
        buf = .allocate(capacity: capacity)
        buf.initialize(repeating: 0, count: capacity)
    }
    deinit { buf.deallocate() }

    public var available: Int { lock.with { count } }
    /// Samples dropped because the ring was full / samples the render thread asked for and did not get.
    public var overwritten: Int { lock.with { _overwritten } }
    public var shortfall: Int { lock.with { _shortfall } }
    /// The largest recent render request (`read(into:_:)`, this window and the previous one), in samples.
    public var largestRead: Int { lock.with { Swift.max(windowMax, previousWindowMax) } }
    /// The largest render request since the ring was made (the summary's `largest_read`).
    public var largestReadSeen: Int { lock.with { _largestSeen } }

    public func write(_ src: [Float]) {
        lock.with {
            for s in src {
                buf[w] = s
                w = (w + 1) % capacity
                if count == capacity { r = (r + 1) % capacity; _overwritten += 1 } else { count += 1 }
            }
        }
    }

    /// Capture sink node (real-time thread): stores `n` samples taken every `stride` values from `src` (channel 0 of an
    /// interleaved buffer; stride 1 for a planar one). One short lock section, no allocation, no logging.
    public func write(from src: UnsafePointer<Float>, count n: Int, stride: Int) {
        let step = Swift.max(stride, 1)
        lock.with {
            var j = 0
            for _ in 0..<n {
                buf[w] = src[j]
                j += step
                w += 1
                if w == capacity { w = 0 }
                if count == capacity {
                    r += 1
                    if r == capacity { r = 0 }
                    _overwritten += 1
                } else {
                    count += 1
                }
            }
        }
    }

    /// The capture pump: moves up to `max` stored samples into `dst` (no padding), returns how many.
    public func readAvailable(into dst: UnsafeMutablePointer<Float>, max: Int) -> Int {
        lock.with {
            let k = Swift.min(max, count)
            for i in 0..<k { dst[i] = buf[r]; r = (r + 1) % capacity }
            count -= k
            return k
        }
    }

    /// Render thread: fills `n` samples (zeros past the available audio), returns how many were real.
    @discardableResult
    public func read(into dst: UnsafeMutablePointer<Float>, _ n: Int) -> Int {
        lock.with {
            if n > windowMax { windowMax = n }
            if n > _largestSeen { _largestSeen = n }
            windowRead += n
            if windowRead >= readWindow { previousWindowMax = windowMax; windowMax = 0; windowRead = 0 }
            let k = min(n, count)
            for i in 0..<k { dst[i] = buf[r]; r = (r + 1) % capacity }
            count -= k
            if k < n { for i in k..<n { dst[i] = 0 }; _shortfall += n - k }
            return k
        }
    }

    /// Empties the ring and forgets the recent render request sizes.
    public func clear() { lock.with { r = 0; w = 0; count = 0; forgetReadSizes() } }

    /// Forgets the recent render request sizes (a rebuilt engine renders in its own sizes); keeps the audio.
    public func resetReadSizes() { lock.with { forgetReadSizes() } }

    /// Under the lock.
    private func forgetReadSizes() { windowMax = 0; previousWindowMax = 0; windowRead = 0 }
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
/// ring holds less than `lowWaterSamples`. Thread safe; the clock (monotonic ms) is injected. Logs counts only.
public final class CallMediaPipeline: @unchecked Sendable {
    /// Ring capacity in frames (200 ms).
    public static let ringFrames = 10
    /// The low-water mark (audio r2 U4): 30 ms, or the largest recent render request plus 10 ms, whichever is larger,
    /// capped one frame below the ring's capacity; the ring then holds about 30-50 ms instead of 40-60 ms. "Recent" is
    /// the ring's two windows of 2 s (`SampleRing.largestRead`), so one large request does not delay the whole call.
    public static let lowWaterMinSamples = 480
    public static let lowWaterMarginSamples = 160

    private let lock = AudioLock()
    private let receiver: MediaReceiver
    private let sender: MediaSender
    private var chunker = PcmFrameChunker()
    private let sendRecord: @Sendable ([UInt8]) -> Void
    private let clock: @Sendable () -> Int64
    public let ring: SampleRing
    private var muted: Bool
    private var mutedFrames: Int64 = 0
    private var timing = FrameTiming()
    private let zeroFrame = [Int16](repeating: 0, count: MediaConstants.frameSamples)

    /// `uplinkMuted`: the call's mute state when the pipeline is made (review round 1), so the first frame a new
    /// engine captures already follows it.
    public init(encoder: VoiceEncoder, decoder: VoiceDecoder, config: JitterConfig = JitterConfig(), uplinkMuted: Bool = false,
                clock: @escaping @Sendable () -> Int64, sendRecord: @escaping @Sendable ([UInt8]) -> Void) {
        receiver = MediaReceiver(expected: .downlink, decoder: decoder, config: config)
        sender = MediaSender(stream: .uplink, encoder: encoder)
        self.clock = clock
        self.sendRecord = sendRecord
        muted = uplinkMuted // the state before any capture
        ring = SampleRing(capacity: MediaConstants.frameSamples * CallMediaPipeline.ringFrames)
    }

    /// libopus encoder and decoder with the media.opus profile; nil if libopus refused to start.
    public convenience init?(uplinkMuted: Bool = false, clock: @escaping @Sendable () -> Int64,
                             sendRecord: @escaping @Sendable ([UInt8]) -> Void) {
        guard let e = LibOpusEncoder(), let d = LibOpusDecoder() else { return nil }
        self.init(encoder: e, decoder: d, uplinkMuted: uplinkMuted, clock: clock, sendRecord: sendRecord)
    }

    /// A record from the media channel (any thread).
    public func receive(record: [UInt8]) {
        let now = clock()
        lock.with {
            timing.arrival(nowMs: now)
            _ = receiver.onRecord(record, nowMs: now)
        }
    }

    /// Captured microphone samples, already 16 kHz mono 16-bit (any chunk size). Sends one record per full frame;
    /// while muted, each frame is encoded from zeros instead, so the sequence and timestamp stay continuous.
    public func captured(_ samples: [Int16]) {
        let records: [[UInt8]] = lock.with {
            chunker.append(samples).compactMap { pcm in
                guard muted else { return sender.frame(pcm) }
                mutedFrames += 1
                return sender.frame(zeroFrame)
            }
        }
        for r in records { sendRecord(r) }
    }

    /// Local mute (CallKit's CXSetMutedCallAction): the uplink carries silence; MF1 is unchanged.
    public func setUplinkMuted(_ m: Bool) { lock.with { muted = m } }
    public var uplinkMuted: Bool { lock.with { muted } }

    /// The current low-water mark in samples (see `lowWaterMinSamples`).
    public var lowWaterSamples: Int {
        let want = Swift.max(Self.lowWaterMinSamples, ring.largestRead + Self.lowWaterMarginSamples)
        return Swift.min(want, ring.capacity - MediaConstants.frameSamples)
    }

    /// Keeps the ring at `lowWaterSamples` or more; returns the frames pulled. Called from a timer on the media
    /// queue (every 5 ms) or after each render; never from the render thread itself.
    @discardableResult
    public func fillPlayout() -> Int {
        var pulled = 0
        let low = lowWaterSamples
        while ring.available < low {
            let now = clock()
            let pcm = lock.with { receiver.pull(nowMs: now) }
            ring.write(pcm.map { Float($0) / 32768 })
            pulled += 1
        }
        return pulled
    }

    /// The next uplink frame starts a new stream (after the audio route changed or the engine restarted).
    public func restartUplink() { lock.with { sender.restart(); chunker.reset() } }

    /// The downlink starts afresh (an interruption ended): the jitter buffer, the ring and its render request sizes.
    public func resetDownlink() { lock.with { receiver.reset() }; ring.clear() }

    /// A rebuilt engine renders in its own request sizes: the low-water mark starts again from them.
    public func resetRenderSize() { ring.resetReadSizes() }

    public var receiverStats: JitterStats { lock.with { receiver.stats } }

    /// Counts only: never samples or payload bytes.
    public var logLine: String {
        lock.with { "\(receiver.logLine) | \(sender.logLine) | ring_overwritten=\(ring.overwritten) ring_shortfall=\(ring.shortfall)" }
    }

    /// The end-of-call counts (audio r2 U4).
    public struct Summary: Sendable, Equatable {
        public let downlink: JitterStats
        public let timing: FrameTiming
        public let ringShortfall: Int
        public let ringOverwritten: Int
        public let largestRead: Int
        public let lowWater: Int
        public let uplinkSent: Int64
        public let uplinkMuted: Int64

        /// Counts only: never samples, payload bytes, numbers or names.
        public var logLine: String {
            "rx \(downlink.logLine) \(timing.logLine) ring_shortfall=\(ringShortfall) ring_overwritten=\(ringOverwritten) "
                + "largest_read=\(largestRead) low_water=\(lowWater) tx_sent=\(uplinkSent) tx_muted=\(uplinkMuted)"
        }
    }

    public var summary: Summary {
        let low = lowWaterSamples
        return lock.with {
            Summary(downlink: receiver.stats, timing: timing, ringShortfall: ring.shortfall, ringOverwritten: ring.overwritten,
                    largestRead: ring.largestReadSeen, lowWater: low, uplinkSent: sender.sent, uplinkMuted: mutedFrames)
        }
    }
}
