import Testing
@testable import SimCompanionMedia

/// The microphone silence check (audio r2 U4): exact zeros for 6 s give one "silent" event, the first non-zero sample
/// one "sound" event, and the end summary says "captured only silence" after at least 2 s with no sound. Synthetic data.
@Suite struct CaptureSilenceCheckTests {
    /// 10 ms chunks at `rate`.
    func feed(_ c: inout CaptureSilenceCheck, chunk: [Float], times: Int) -> [CaptureSilenceCheck.Event] {
        var events: [CaptureSilenceCheck.Event] = []
        for _ in 0..<times { if let e = c.feed(chunk) { events.append(e) } }
        return events
    }

    @Test func constants() {
        #expect(CaptureSilenceCheck.silentAfterSeconds == 6)
        #expect(CaptureSilenceCheck.summaryMinSeconds == 2)
    }

    /// 6 s of zeros at 48 kHz: exactly one "silent", on the chunk that completes the 6 s.
    @Test func sixSecondsOfZerosAt48kHzGiveOneSilentEvent() {
        var c = CaptureSilenceCheck(rate: 48000)
        let zeros = [Float](repeating: 0, count: 480)
        #expect(feed(&c, chunk: zeros, times: 599).isEmpty, "5.99 s: nothing yet")
        #expect(c.feed(zeros) == .silent)
        #expect(feed(&c, chunk: zeros, times: 1000).isEmpty, "only once")
        #expect(c.silentReported && !c.heardSound)
        #expect(c.summary == .capturedOnlySilence)
    }

    /// The first non-zero sample gives one "sound" event, also after "silent" (the warning can be taken back).
    @Test func theFirstNonZeroSampleGivesOneSoundEvent() {
        var c = CaptureSilenceCheck(rate: 16000)
        let zeros = [Float](repeating: 0, count: 160)
        #expect(feed(&c, chunk: zeros, times: 600) == [.silent])
        var one = zeros
        one[159] = 1.0 / 32768
        #expect(c.feed(one) == .sound)
        #expect(feed(&c, chunk: one, times: 50).isEmpty)
        #expect(feed(&c, chunk: zeros, times: 1000).isEmpty, "zeros after sound: no new event")
        #expect(c.heardSound && c.summary == .sound)
    }

    /// The summary: at least 2 s with no sound is "captured only silence", less is "too short".
    @Test func theTwoSecondSummaryRule() {
        var c = CaptureSilenceCheck(rate: 48000)
        #expect(c.summary == .tooShort)
        let zeros = [Float](repeating: 0, count: 480)
        _ = feed(&c, chunk: zeros, times: 199)
        #expect(c.summary == .tooShort)
        _ = c.feed(zeros)
        #expect(c.summary == .capturedOnlySilence, "exactly 2 s")
        #expect(c.logLine == "mic=only_silence mic_captured_ms=2000 mic_silent_reported=0")
        #expect(!c.silentReported, "the warning itself waits for 6 s")
    }

    /// Steady low noise (never an exact zero) never gives "silent", however long.
    @Test func nonZeroNoiseNeverTriggers() {
        var c = CaptureSilenceCheck(rate: 48000)
        var seed: UInt32 = 12345
        var noise = [Float](repeating: 0, count: 480)
        for i in 0..<noise.count {
            seed = seed &* 1_103_515_245 &+ 12345
            let v = Float(Int(seed >> 16) % 7 - 3) / 32768
            noise[i] = v == 0 ? 1.0 / 32768 : v
        }
        let events = feed(&c, chunk: noise, times: 2000)
        #expect(events == [.sound])
        #expect(!c.silentReported)
        #expect(c.summary == .sound)
        #expect(c.logLine == "mic=sound mic_captured_ms=20000 mic_silent_reported=0")
    }

    /// A rebuild at another rate (48 kHz built-in, 16 kHz hands-free) keeps the time captured so far.
    @Test func aRateChangeKeepsTheTimeCaptured() {
        var c = CaptureSilenceCheck(rate: 48000)
        #expect(feed(&c, chunk: [Float](repeating: 0, count: 480), times: 300).isEmpty, "3 s at 48 kHz")
        c.setRate(16000)
        #expect(c.rate == 16000 && c.captured == 48000)
        let zeros16 = [Float](repeating: 0, count: 160)
        #expect(feed(&c, chunk: zeros16, times: 299).isEmpty)
        #expect(c.feed(zeros16) == .silent, "6 s in all")
        c.setRate(16000)
        #expect(c.captured == 96000)
    }

    @Test func emptyChunksChangeNothing() {
        var c = CaptureSilenceCheck(rate: 0)
        #expect(c.rate == 1)
        #expect(c.feed([]) == nil)
        #expect(c.captured == 0)
    }
}
