# AUDIO-R2 — iPhone call-audio improvements, round 2 (units U1, U3, U4, U6)

- **Branch:** `claude/audio-r2-ios` (from `main` 2531fc5). **Rules:** `docs/workstreams/README.md`; the reviewed plan
  "audio r2" (units U1-U8). This branch carries **U1, U3, U4 and U6 only**. U2, U5 and U8 belong to other sessions.
  **U7 was not started, because U6's decision gate failed (section 5).**
- **Session:** cloud container (Linux x86_64), 2026-12-06. Swift 6.4.3 (`find_swift`), Gradle with
  `ANDROID_HOME=/root/android-sdk`, Python 3.13 (`python3 -I`). There is no Mac and no phone, so nothing was built for a
  device, installed or run on one.
- **Status words:**
  - the protocol, library and reference parts (constants.json `media.send`, FRAMING.md 7.7, `MediaSendQueue` in Kotlin
    and Swift, `EngineDecision`, `EngineRecovery`, `MediaCallCoordinator`, `CallMediaPipeline`, `CaptureSilenceCheck`,
    `FrameTiming`, the gateway's `CallMediaController` send path, the r2 prototype in `gen_media_vectors.py`) are
    **IMPLEMENTED** and **AUTOMATED_TEST_VERIFIED on the host only**;
  - the iPhone app glue under `apps/ios/App` is **IMPLEMENTED**. It cannot be compiled on Linux. Since review round 1
    it is **BUILD_VERIFIED for the simulator by CI only** (GitHub Actions, Xcode 26.6, not the pinned 27.2; section
    10). No device build was made (section 6).
  - Nothing here is DEVICE_VERIFIED. **G2-MEDIA stays BLOCKED.** Nothing here is evidence for it: no real call, no real
    route, no real link. The traces in section 5 are synthetic.
- **Not edited:** `docs/STATE.md`, `docs/BACKLOG.md`, `docs/TEST_RESULTS.md` and `CLAUDE.md`, even where the plan lists
  them. The coordinator moves these results there.

## 1. Commits

| Unit | Commit | What |
|---|---|---|
| U1 | c4572ae | `media.send` (FRAMING.md 7.7, PROPOSED): bounded, age-limited MEDIA send queue; the channel's send backlog |
| U1 | 489afb3 | both phones send MEDIA records through `MediaSendQueue` |
| U3 | b15fbda | `EngineDecision` (adapted from 2tell-old) and `EngineRecovery`, host-tested |
| U3 | ea483c3 | iPhone engine lifecycle: start retries, scoped observers, restart/rebuild/retry, interruption, media reset |
| U4 | dfa1c9e | strided capture ring, low water from the render size, local mute, silence check, arrival timing (host-tested) |
| U4 | 25bc96b | sink-node capture with a 5 ms pump, a 5 ms playout feeder, CallKit mute, microphone checks (app glue) |
| U6 | 35648b6 | r2 prototyped in the media reference, `--trace-check`, the decision gate (FAIL) |
| — | a23a3c9 | this record |
| review 1 | 5545832 | merge of origin/main (0a71c76); `PRIVACY_DATA_MAP.md` conflict resolved |
| review 1 | 52c60d7 | iPhone: mute before capture, low water that forgets, host-tested uplink sender, restarts in the budget |
| review 1 | d1db1a0 | gateway test: the DISCONTINUITY carry through `CallMediaController` on real MF1 records |
| review 1 | af5e9bc | U6: the r1/r2 trace output is pinned, so any drift of the reference or the gate fails the check |
| review 1 | b7433cf | merge of origin/main again (a061d91, after D22 calls); the same conflict, resolved the same way |
| review 1 | (this change) | this record, section 10 |

## 2. U1 — bounded MEDIA send queue (gaps of the send path)

**Protocol** (PROPOSED, nothing deployed; the protocol order was followed: constants.json, then FRAMING.md, then the
generator, then the regenerated vectors, then Kotlin and Swift):
- constants.json `media.send`: `max_queued_frames` 5, `max_age_ms` 60, `max_backlog_frames` 4;
- FRAMING.md 7.7 rules:
  - records are dropped before sealing, so the Noise nonce sequence has no gaps;
  - a record older than 60 ms is dropped;
  - nothing is handed to the channel while its send backlog is 4 records or more;
  - the oldest record goes when 5 wait;
  - a dropped record's DISCONTINUITY flag passes to the next record sent;
- `media-v1.json` was regenerated; only its embedded constants changed.

**Libraries:**
- `MediaSendQueue` in `:core` and in SimCompanionMedia;
- `ChannelStream.pendingSends` and `L2capChannel.sendBacklog` (0 unless bound) in both protocol packages.

**Glue:**
- Gateway: `CallMediaController` offers each record it sends (the downlink, from the pump's audio thread) to the
  attempt's queue and posts at most one drain at a time to the link thread. `L2capChannelListener` exposes the
  stream's backlog. The old `maxInFlight` cap is gone.
  - 489afb3's message says "uplink record" here. That is a slip: the gateway sends the downlink. The code and its
    comment are right.
- iPhone: `QueuedRecordSender` in `MediaCallAudio.swift` does the same for the uplink, on the main queue, over
  `L2CAPChannelTransport.pendingSends`. Review round 1 moved it into SimCompanionMedia, with host tests (section 10).
- `PRIVACY_DATA_MAP.md` C17/G22 now say "at most 5 queued records per direction".

**Host checks (real results):**

| Command | Result |
|---|---|
| `scripts/generate-vectors.sh && scripts/generate-vectors.sh --check` | wrote media-v1.json (12 encode, 31 decode, 17 jitter scenarios, 3497 steps); every vector file "up to date" |
| `(cd apps/android && ANDROID_HOME=/root/android-sdk ./gradlew --no-daemon :core:test --tests '*MediaSendQueue*' --tests '*MediaFrameVectorTest*' :protocol:test --tests '*L2capChannelsTest*' :app:testDevelopmentDebugUnitTest --tests '*CallMediaControllerTest*' --tests '*GatewayMediaPumpTest*')` | BUILD SUCCESSFUL, exit 0 |
| `swift test --filter 'MediaSendQueue\|L2capChannels\|MediaFrame\|MediaCallCoordinator\|Opus'` | 30 tests in 5 suites passed, exit 0 |
| `scripts/test-protocol.sh` | exit 0. Swift: 270 + 151 + 32 + 11 + 26 tests passed. Differential: 4041 checks, 0 failures |
| `bash -n scripts/mutation-smoke.sh`; `grep -cF` of each new target | syntax ok; KM1-KM4, SM1-SM3 each found once; K49-K51, S57, S58 still once |

**Mutants:** each was applied once in a clone (`/tmp/claude-0/s/911974856728/scratchpad/mut-u1`), never in the working
tree.
- The unmutated `core_media_suite`, `media_suite` and `swift_suite` pass.
- Caught: KM1, KM2 and KM4 (`core_media_suite`), KM3 (`media_suite`), SM1, SM2 and SM3 (`swift_suite`).
- The existing K49, K50, K51 (`media_suite`) and S57, S58 (`swift_suite`) are still caught.

## 3. U3 — iPhone engine lifecycle

**Pure part** (SimCompanionMedia):
- `EngineDecision.swift`, adapted from Tether 1.3.3 / 2tell-old b5998b5 (`ios/TwoTellCore/Sources/TwoTellCore/AudioRoute.swift`
  lines 130-200; MIT; header line and THIRD_PARTY_NOTICES entry). It provides:
  - `EngineFormat`, which compares sample rates only;
  - `EngineRebuild`: keep, rebuild, restart or retryLater;
  - `onRouteEvent`, with a cap of 4 recent rebuilds;
  - `onInterruption` and `onMediaServicesReset`.
- `EngineRecovery.swift` (new):
  - counts rebuilds in a 3 s window;
  - allows 20 retries, 100 ms apart;
  - then reports exactly one `gaveUp` per call.
  - Review round 1 changed the budget: restarts and rebuilds now take from the same 20 steps, and only 10 s of
    running refills it (section 10).
- `MediaCallCoordinator`:
  - `engineStartFailed()` clears `engineRunning` and answers `.retryStartLater`;
  - `retryStart()` tries at most 3 times, 500 ms apart;
  - `engineGaveUp()` and `engineFailed` are new.

**Glue** (`CallAudioEngine.swift`, `CallAudioSession.swift`, `MediaCallAudio.swift`):
- Observers:
  - the configuration observer is scoped to the current engine;
  - the route-change and interruption observers are scoped to the shared session;
  - there is no `object: nil` in `CallAudioEngine.swift`.
- Every event goes through the decision and the recovery on the engine queue.
- A 1 s watchdog feeds a stopped engine to the same decision.
- Voice processing that fails is retried once with vp=off.
- After a media-services reset, the engine is rebuilt only while a call is up and CallKit's activation stands, with one
  `setActive(true)` per reset.
- The 10 ms I/O buffer preference is non-fatal and logged.

**Host checks:**

| Command | Result |
|---|---|
| `swift test --filter 'EngineDecision\|EngineRecovery\|MediaCallCoordinator'` | 26 tests in 3 suites passed |
| `swift test` (full) | exit 0: 270 + 151 + 52 + 11 + 26 tests passed |
| `! grep -n 'object: nil' apps/ios/App/SimCompanion/Audio/CallAudioEngine.swift` | no match (grep exit 1) |
| `bash -n`; `grep -cF` | ok; SM4, SM5, SM6, S57 and S58 each found once |

**Mutants** (clone; the swift suite was filtered to `EngineDecision|EngineRecovery|MediaCallCoordinator` as the plan
says):
- the unmutated suite passes;
- SM4, SM5 and SM6 are caught;
- S57 and S58 are still caught.

## 4. U4 — iPhone capture and playout timing

**Pure part** (SimCompanionMedia, host-tested):
- `SampleRing.write(from:count:stride:)` takes channel 0 of an interleaved buffer in one lock section, with no
  allocation.
- `readAvailable(into:max:)` and `largestRead` are new.
- Low water = max(480 samples, the largest render request + 160), capped one frame below the ring's capacity.
  Review round 1 made "the largest render request" forget: it covers the current and the previous 2 s window and is
  reset with the downlink and at a rebuild (section 10).
- `setUplinkMuted(_:)` encodes zeros, so sequence and timestamp stay continuous. Since review round 1 a new pipeline
  also takes the call's mute state when it is made, before any capture (section 10).
- `CaptureSilenceCheck` reports:
  - "silent" after 6 s of exact zeros, and "sound" at the first non-zero sample;
  - "captured only silence" in the summary after at least 2 s.
- `FrameTiming` gives the mean |gap − 20 ms|, the worst gap and the gaps over 50 ms.
- The counts-only `Summary` line.

**Glue:**
- Capture:
  - an `AVAudioSinkNode` replaces `installTap`; its block only copies into the ring;
  - a 5 ms pump on the user-interactive engine queue runs the silence check, converts and hands the samples to the
    pipeline;
  - `CaptureConverter` takes mono Float32 at the hardware rate and reuses its output buffer.
- The playout feeder runs every 5 ms.
- The start line gains hardware rate, channels, I/O buffer and latencies; `stop()` returns the summary.
- `MediaCallAudio`:
  - CallKit mute applies only while the engine carries the call;
  - the microphone permission is logged at activation;
  - `micWarning` follows the permission and the silence check.
- `CallController.swift` (minimal):
  - `CallAudioHook.setUplinkMuted(_:) -> Bool` (default `false`);
  - `CXSetMutedCallAction` is fulfilled only when it returns true and fails otherwise, as before.

**Host checks:**

| Command | Result |
|---|---|
| `swift test --filter 'PipelineTiming\|CaptureSilence\|Opus\|MediaCallCoordinator\|MediaSendQueue'` | 46 tests in 6 suites passed |
| `swift test` (full) | exit 0: 270 + 151 + 66 + 11 + 26 tests passed |
| `scripts/test-protocol.sh` | exit 0. Differential: 4041 checks, 0 failures |
| `bash -n`; `grep -cF` | ok; SM7, SM8 and SM9 each found once |

**Mutants** (clone, full `swift test`): the unmutated suite passes; SM7, SM8 and SM9 are caught.

## 5. U6 — playout rules r2 in the Python reference, and the decision gate

`gen_media_vectors.py` gains:
- the integer `QuietDetector` from the plan (floor 1074, cap 1073741, absolute 10737, ratio 6, rise floor // 100 + 1);
- `Jitter(rules="r1" | "r2")`:
  - r1 stays the default and the only rule set of `media-v1.json`, so `--check` is unchanged and nothing in Kotlin or
    Swift changes;
  - r2 changes pull step 2 only: quiet drain, forced drop, and STRETCH after a QUIET frame or 2 × window;
- `--trace-check`, which runs 9 deterministic synthetic traces with r1 and r2 on each:
  - BLE delivery in 15 ms events;
  - a 265 ms start-up hold-up and periodic 60-77 ms hold-ups;
  - stalls of 300, 435 and 880 ms;
  - clocks at ±100 ppm and ±2 %;
  - talk 1.6 s / pause 0.8 s energies, a 6 s monologue right after the 880 ms stall, and a never-quiet trace at about
    −24 dBFS.
- It also runs a detector self-check (silence; −60, −50 and −30 dBFS steps; the speech-like sequence; the never-quiet
  sequence).
- It checks an invariant: r2 never drains a frame without the QUIET hint outside a forced drop.

The synthetic traces are modelled on another project's device numbers. They are not evidence for anything on our
link.

**r1 / r2 table** (real output of `python3 -I packages/test-vectors/generator/gen_media_vectors.py --trace-check`,
r2 constants max_quiet_drops_per_pull=2, forced_drop_window_pulls=250, forced_excess_frames=10). Column key:
- conc = concealed ms per minute (PLC, FEC, STRETCH and BUFFERING pulls after the first PLAY);
- spd = speech frames dropped;
- dr/q/f = all drops / quiet drains / forced drops;
- mean and p95 = depth in ms;
- >s and >s+10 = seconds over target + slack and over target + slack + 10 frames;
- und = underruns;
- max = maximum depth in frames;
- rec = pauses needed after each stall to get back to ≤ target + slack.

| trace | rules | conc | spd | dr/q/f | mean | p95 | >s | >s+10 | und | max | rec |
|---|---|---|---|---|---|---|---|---|---|---|---|
| holdups | r1 | 220.0 | 5 | 10/0/0 | 88.6 | 200 | 8.68 | 0.0 | 1 | 13 | — |
| holdups | r2 | 220.0 | 0 | 10/10/0 | 79.6 | 120 | 2.04 | 0.0 | 1 | 13 | — |
| holdups-100ppm-slow | r1 | 240.0 | 5 | 10/0/0 | 82.0 | 200 | 7.68 | 0.0 | 1 | 13 | — |
| holdups-100ppm-slow | r2 | 240.0 | 0 | 10/10/0 | 73.0 | 100 | 1.36 | 0.0 | 1 | 13 | — |
| holdups-2pc-fast | r1 | 223.3 | 39 | 58/0/0 | 281.4 | 300 | 58.44 | 9.92 | 1 | 15 | — |
| holdups-2pc-fast | r2 | 224.0 | 0 | 68/68/0 | 101.0 | 140 | 26.58 | 0.0 | 1 | 15 | — |
| holdups-2pc-slow | r1 | 1460.0 | 3 | 4/0/0 | 60.4 | 160 | 4.08 | 0.0 | 1 | 14 | — |
| holdups-2pc-slow | r2 | 2840.0 | 0 | 7/7/0 | 76.3 | 160 | 1.36 | 0.0 | 4 | 14 | — |
| stalls | r1 | 1480.0 | 33 | 50/0/0 | 345.2 | 820 | 49.9 | 22.36 | 4 | 44 | 3, 6, never |
| stalls | r2 | 1540.0 | 5 | 76/71/5 | 168.3 | 680 | 16.44 | 9.14 | 4 | 44 | 1, 3, 4 |
| stalls-2pc-fast | r1 | 763.6 | 37 | 55/0/0 | 483.7 | 900 | 58.18 | 37.64 | 3 | 45 | 6, 7, 8 |
| stalls-2pc-fast | r2 | 1507.1 | 2 | 131/129/2 | 171.3 | 440 | 29.56 | 5.28 | 4 | 45 | 1, 2, 3 |
| stalls-2pc-slow | r1 | 1960.0 | 18 | 29/0/0 | 244.2 | 740 | 29.86 | 12.96 | 4 | 43 | 2, 2, 7 |
| stalls-2pc-slow | r2 | 2520.0 | 2 | 42/40/2 | 178.0 | 720 | 10.1 | 4.08 | 5 | 43 | 1, 1, 3 |
| monologue | r1 | 1480.0 | 35 | 50/0/0 | 345.2 | 820 | 49.9 | 22.36 | 4 | 44 | 3, 6, never |
| monologue | r2 | 1540.0 | 15 | 76/67/9 | 209.0 | 820 | 17.16 | 11.42 | 4 | 44 | 1, 3, 1 |
| never-quiet | r1 | 1480.0 | 50 | 50/0/0 | 345.2 | 820 | 49.9 | 22.36 | 4 | 44 | 0, 0, never |
| never-quiet | r2 | 1080.0 | 27 | 27/0/27 | 388.2 | 820 | 58.0 | 20.44 | 3 | 44 | 0, 0, never |

Hold-up trace concealment (recorded, not gated): r1 220.0 and r2 220.0 ms/min. This is below 300, so it does not open
the A21 revisit.

**Gate: FAIL, 13 bounds.** The bounds are applied exactly as the plan words them, and none was loosened.
- holdups-2pc-slow: r2 concealed 2840.0 ms/min, more than r1's 1460.0 + 20.
- stalls:
  - r2 concealed 1540.0 ms/min, more than r1's 1480.0 + 20;
  - 5 speech frames dropped;
  - recovery needed 3 pauses after stall 2 and 4 after stall 3.
- stalls-2pc-fast:
  - r2 concealed 1507.1 ms/min, more than r1's 763.6 + 20;
  - 2 speech frames dropped;
  - recovery needed 3 pauses after stall 3.
- stalls-2pc-slow:
  - r2 concealed 2520.0 ms/min, more than r1's 1960.0 + 20;
  - 2 speech frames dropped;
  - recovery needed 3 pauses after stall 3.
- monologue: r2 concealed 1540.0 ms/min, more than r1's 1480.0 + 20.
- never-quiet: r2 spent 58.0 s over target + slack, not below r1's 49.9 (stall-trace bound).

**Tuning inside the harness** (`/tmp/claude-0/s/911974856728/scratchpad/r2ios/tune_r2.py`, the plan's r2-only
constants):
- 140 combinations of max_quiet_drops_per_pull {1, 2, 3, 4}, forced_drop_window_pulls {150, 250, 500, 1000, off} and
  forced_excess_frames {5, 10, 15, 20, 30, 40, off};
- the best combination still fails 9 bounds;
- these fail in all 140 combinations:
  - concealment above r1 + 20 on holdups-2pc-slow, stalls, stalls-2pc-fast, stalls-2pc-slow and monologue;
  - a stall recovery on stalls-2pc-fast.

**Why r2 loses on these traces** (read from the per-pull output):
- **Concealment counting is not the cause.** Without STRETCH, holdups-2pc-slow is r1 420 against r2 2260 ms/min, and
  the stall traces are unchanged, because their concealment is PLC and BUFFERING.
- **r2 keeps the buffer shallower** (mean 168-209 ms against r1's 345-484 ms on the stall traces). A 435 or 880 ms
  stall therefore empties it more often, giving more BUFFERING pulls (stalls-2pc-fast: 54 against 23).
- **r2's STRETCH can't keep up with a −2 % sender clock.** It waits for a quiet frame or for 2 × the window, so on
  holdups-2pc-slow r2 has 4 underruns against r1's 1.
- **The forced drop above the excess window cuts speech after the 880 ms stall**, and the quiet drain starts only
  after 50 over-depth pulls, so recovery takes 3-4 pauses.

**Decision:** per the plan's decision gate, **U7 (the MF1 QUIET hint and r2 in Kotlin and Swift) is not started.**
`media-v1.json`, constants.json, FRAMING.md, Kotlin and Swift are unchanged by U6. For the coordinator's BACKLOG: the
r2 rules as specified do not beat r1 on stall and ±2 % clock traces. The A25/A26 work needs another rule design
before U7, for example:
- a STRETCH that does not wait for QUIET when the sender clock is slow;
- a quiet drain that keeps a stall cushion.

That is a new plan item, not a change of the bounds.

**Wiring:**
- `--trace-check` exits 1 when the detector self-check or the r2 invariant fails.
- It prints the gate decision, with every failed bound, and exits 0; the decision is recorded, not a test failure.
  `--trace-check --require-pass` also exits 1 on a failed bound.
- Changed in review round 1 (section 10): the whole output (table, verdict, failed bounds) is pinned in
  `packages/test-vectors/media/trace-check-r1-r2.txt`, and `--trace-check` and `--check` also exit 1 when the output
  differs from it.
- `scripts/test-protocol.sh` runs `--trace-check`.
- `mutation-smoke.sh` gains `media_vector_suite` (`--check` and `--trace-check`, also in the baseline loop) and PM1.

**Host checks:**

| Command | Result |
|---|---|
| `python3 -I packages/test-vectors/generator/gen_media_vectors.py --check` | "up to date: packages/test-vectors/media/media-v1.json", exit 0 |
| `python3 -I packages/test-vectors/generator/gen_media_vectors.py --trace-check` | the table above, no self-check or invariant failure, "GATE: FAIL (13 bounds): U7 is not started", exit 0 |
| `... --trace-check --require-pass` | exit 1 (the gate fails) |
| `scripts/test-protocol.sh` | see section 7 |
| `bash -n scripts/mutation-smoke.sh`; `grep -cF` | ok; PM1's target found once |

**Mutant** (clone at 35648b6):
- the unmutated `media_vector_suite` passes;
- PM1 (r2 drains a non-quiet head without a forced condition) is caught: "INVARIANT FAILED: r2 drained a frame without
  the QUIET hint at 1560 ms", exit 1.

## 6. What the coordinator's Mac build must compile

None of these files can be compiled on Linux (AVFoundation, CallKit, CoreBluetooth). They must build in the Mac
`xcodebuild` (`scripts/build-ios.sh`) before any device run.

Since review round 1, CI's iOS job builds the app for the simulator. Its logs show each of these files compiled, and
the build succeeded with no Swift warning (section 10). That build used Xcode 26.6, not the pinned 27.2, and made no
device build, so the Mac build below is still needed. The files:
- `apps/ios/App/SimCompanion/Audio/CallAudioEngine.swift`. U1, U3 and U4 changed it:
  - the sink node, the pump and the feeder;
  - the observers and the watchdog;
  - `stop()` returning the summary.
- `apps/ios/App/SimCompanion/Audio/CallAudioSession.swift` (U3: `configureForCall` is `@discardableResult throws ->
  String?`).
- `apps/ios/App/SimCompanion/Audio/CaptureConverter.swift` (U4: mono Float32 input, reused output buffer).
- `apps/ios/App/SimCompanion/Audio/MediaCallAudio.swift`. U1, U3, U4 and review round 1 changed it:
  - the uplink sender (since review round 1, `QueuedRecordSender` from SimCompanionMedia);
  - start retries and the media-services-reset observer (its token is now held by `ObserverToken`);
  - mute (since review round 1 given to each new pipeline before the engine starts) and `micWarning`.
- `apps/ios/App/SimCompanion/L2CAPChannelTransport.swift` (U1: `pendingSends`).
- `apps/ios/App/SimCompanion/Calls/CallController.swift` (U4: `setUplinkMuted` in `CallAudioHook` and the
  `CXSetMutedCallAction` change).

Points to watch in that build, all written for Swift 6 strict concurrency but never compiled:
- the Sendable captures in the observers' closures;
- the `AVAudioSinkNode` block;
- `AVAudioApplication.shared.recordPermission` (iOS 17 and later; the project's deployment target is 17.0).

The real-time blocks (the sink node's block and the source node's render block) were reviewed by reading only:
- no allocation, no logging;
- only the short `AudioLock` sections.

## 7. Final host checks at the branch head

All of these ran at 35648b6, the U6 commit; this record changes no code. The checks after review round 1 are in
section 10.

| Command | Result |
|---|---|
| `scripts/test-protocol.sh` | **exit 0** |
| — vector freshness | every vector file up to date, including `media-v1.json` |
| — media playout traces | "GATE: FAIL (13 bounds): U7 is not started", with no self-check or invariant failure |
| — Kotlin `:protocol`, `:core` | passed |
| — Swift | generated code up to date; 270 + 151 + 66 + 11 + 26 tests passed |
| — differential | 4041 checks, 0 failures; byte-identical 334/334; selftests detected |
| `(cd apps/android && ANDROID_HOME=/root/android-sdk ./gradlew --no-daemon :core:test --tests '*MediaSendQueue*' --tests '*MediaFrameVectorTest*' :protocol:test --tests '*L2capChannelsTest*' :app:testDevelopmentDebugUnitTest --tests '*CallMediaControllerTest*' --tests '*GatewayMediaPumpTest*')` | BUILD SUCCESSFUL, exit 0. JUnit: 113 tests, 0 failures, 0 errors |
| — by class | MediaFrameVectorTest 47, MediaSendQueueTest 9, L2capChannelsTest 38, CallMediaControllerTest 13, GatewayMediaPumpTest 6 |
| `core_media_suite` (`:core:test --tests '*media*'`) | exit 0, 83 tests, 0 failures |
| `scripts/media-cross-test.sh` (TMPDIR in the scratchpad) | exit 0. libopus to Concentus correlation 0.9545; Concentus to libopus 0.9526 (threshold 0.90) |
| `ANDROID_HOME=/root/android-sdk scripts/check-lab-isolation.sh` | exit 0. "LAB ISOLATION: OK (no lab/helper/app_process/hidden-API symbols in: developmentDebug developmentRelease)". Nothing on Android captures or injects call audio outside the lab flavor; this branch adds no such code |
| `bash -n scripts/mutation-smoke.sh` | ok |
| `grep -cF` of every target (K49-K51, S57, S58, KM1-KM4, SM1-SM9, PM1) | each found exactly once |
| `! grep -n 'object: nil' apps/ios/App/SimCompanion/Audio/CallAudioEngine.swift` | no match |

`scripts/mutation-smoke.sh` as a whole was not run. Every new mutant was applied once in the scratch clone instead, as
sections 2-5 show.

## 8. Deviations from the plan, with reasons

1. **U1, the drain posts are coalesced.** Each sender has at most one drain post pending on the link thread (gateway)
   or main queue (iPhone), instead of one post per record. Without this, a stalled link would grow the post queue
   itself without bound.
2. **U3, SM4.** The plan's mutant ("a running engine with the same formats is rebuilt"), written literally on the keep
   line, is an equivalent mutant: it changes no behaviour. SM4 instead makes `EngineFormat.sameGraph` compare the whole
   format, including channel counts. That reproduces the real regression (voice processing changes the channel counts,
   so every check rebuilds: the rebuild loop), and the tests catch it.
3. **U3, the watchdog** feeds `routeEvent(configurationChanged: true)`. Otherwise a stopped engine whose formats did not
   change would be "kept" (stopped) by the decision table.
4. **U4, the silence check** runs on the hardware-rate mono samples in the pump, before the converter. The plan's text
   reads converter then check. Checking first counts the microphone's own samples at the rate they arrive, so a
   conversion that returns nothing (an error) cannot hide a silent microphone.
5. **U6, `--trace-check` exit status.** The plan says "--trace-check passes with the bounds above" and also that a
   failed gate stops U7.
   - With the gate failing, a non-zero exit would break `scripts/test-protocol.sh` and the tree.
   - So `--trace-check` fails only on the self-check and the invariant, and prints the gate decision.
   - `--require-pass` gives the strict form for U7's start condition.
   - The bounds themselves are unchanged.
   - Review round 1 added the pinned output: `--trace-check` also fails when the table, the verdict or the failed
     bounds change (section 10).
6. **U6, the docs.** The r1/r2 table and the failure are recorded here instead of in TEST_RESULTS and BACKLOG, which
   this session may not edit.
7. **U7 not implemented**, because of the gate (section 5).
8. **Review round 1, FRAMING.md 7.7 rule 3.** The review offered two fixes: drain on the transport's can-send
   signal, or reword the rule. The rule was reworded to say what both phones do: the queue is drained when the
   audio side offers a record, every 20 ms.
   - Draining on can-send as well would need a new callback from both transports and a second drain path in both
     languages.
   - It would gain at most one frame time (20 ms) for a waiting record, inside the 60 ms age limit.

## 9. Still open (device only, from the plan)

- **U1:**
  - whether real BLE hold-ups (start-up 250-280 ms) no longer close MEDIA;
  - drop counts on real links;
  - whether 60 ms and 4 frames are the right thresholds.
- **U3:**
  - no rebuild loop after a voice-processing start;
  - Bluetooth hands-free and AirPods switches mid-call;
  - timer, alarm and Siri interruptions;
  - media services reset (M10);
  - the voice-processing fallback;
  - whether CallKit reactivates the session after a reset.
- **U4:**
  - uplink delay and bursts with the sink node on the receiver, the speaker and Bluetooth HFP;
  - mute heard as silence on line C (M4);
  - a denied microphone permission;
  - whether render request sizes keep the shortfall at 0.
- **U6:** whether real speech and comfort noise classify as the synthetic energies do, and real hold-up and stall
  patterns on our link.

## 10. Review round 1

An independent review of a23a3c9 found no blocker. It confirmed the protocol order, drop-before-seal and the
DISCONTINUITY carry in both languages, and asked for the fixes below. No device work was done, and nothing was
merged to main.

### 10.1 Merges of origin/main

| Commit | main at | Conflicts and how they were resolved |
|---|---|---|
| 5545832 | 0a71c76 | `PRIVACY_DATA_MAP.md` C16-C18: main's C16 and C18 kept; C17 keeps this branch's "at most 5 queued records per direction, FRAMING.md 7.7" |
| b7433cf | a061d91 (D22 calls) | the same rows, resolved the same way. `CallController.swift` merged cleanly; this branch's change there is still only `CallAudioHook.setUplinkMuted` and the `CXSetMutedCallAction` line |
| f5c9656 | e5e6cc6 (audio r2 lab: U2, U8) | see below |

f5c9656 resolved two conflicts, keeping both sides:
- `PRIVACY_DATA_MAP.md` G22: main's row, with this branch's send-queue bound added to its memory cell. Against main,
  the file now differs only in G22's memory cell and in C17.
- `scripts/mutation-smoke.sh`:
  - the baseline loop runs both sides' suites (`core_media_suite`, `media_vector_suite`, `lab_suite`,
    `lab_report_suite`);
  - both sides' entries are kept.

Other points in f5c9656:
- **Renamed mutants.** audio r2 lab took PM3-PM12 first. This branch's review entries PM3 and PM4 (af5e9bc's message
  uses those names) are now **PM13 and PM14**, with the same targets and suites.
- `CallMediaController.kt` and its test merged cleanly. The send queue is still a field of each attempt, so U2's
  port-failure retry starts with a fresh queue.
- After the merge, the 631 ids in `mutation-smoke.sh` are unique, and every target is found exactly once
  (`count_targets.py` in the scratchpad, bash escapes undone).

### 10.2 Fixes (52c60d7, d1db1a0, af5e9bc)

**MINOR: mute was applied too late.** `MediaCallAudio` set the mute after `makeEngine` had started the engine and
its 5 ms capture pump. So the first frames after a start or a start retry could go out unmuted.
- Fix: `CallMediaPipeline(uplinkMuted:clock:sendRecord:)` takes the call's mute state when it is made.
  `MediaCallAudio.startEngine` makes each new pipeline with it before `makeEngine`, and no longer sets it afterwards.
- Test: `aPipelineMadeMutedSendsSilenceFromItsFirstFrame` (`PipelineTimingTests`):
  - all 10 frames are counted as muted;
  - the decoded peak is below −50 dBFS;
  - then the pipeline follows an unmute.
- Mutant: **SM14** (a new pipeline starts unmuted whatever the call's state).

**MINOR: low water never reset.** The playout low-water mark followed `SampleRing.largestRead`, which only grew. So
one large render request could add up to about 180 ms of delay for the rest of the call.
- Fix:
  - `largestRead` is now the largest render request of the current and the previous window. A window is 32 000
    samples read, 2 s at 16 kHz.
  - `clear()` (`resetDownlink`) forgets it at once, and so does the new `CallMediaPipeline.resetRenderSize()`, which
    `CallAudioEngine.rebuild` calls.
  - `largestReadSeen` keeps the call's largest request for the summary line.
- Tests: `lowWaterForgetsALargeRequestAfterTwoWindows` and `resetDownlinkAndRebuildForgetTheRequestSize`.
- Mutants: **SM15** (the window never slides), **SM16** (`clear()` keeps the sizes), **SM17** (`resetRenderSize()`
  does nothing).

**MINOR: the gate check could not catch drift.** `--trace-check` exited 0 even when the gate failed, and
`media_vector_suite` read only the exit status. Two real changes survived: the quiet drain without its depth
condition, and the concealment tolerance changed from +20 to +2000.
- Fix: the whole `--trace-check` output is pinned in `packages/test-vectors/media/trace-check-r1-r2.txt`, next to
  `media-v1.json`. The pinned output holds the r1/r2 table, the recorded hold-up concealment, the r2 constants, every
  failed bound and the verdict.
- How the generator uses the pinned file:
  - `gen_media_vectors.py` with no arguments (and so `scripts/generate-vectors.sh`) writes it. It refuses to write it
    when the detector self-check or the r2 invariant fails.
  - `--check` compares both files.
  - `--trace-check` prints the output and compares it with the pinned file. It exits 1 with "STALE: …" when they
    differ, and also on a self-check or invariant failure. Otherwise it prints "matches the pinned output" and exits
    0, even with the gate failing.
  - `--require-pass` also exits 1 on a failed bound, as before.
- Changing the reference or a bound now needs the file regenerated, so the new numbers and the verdict show in the
  diff. The numbers are unchanged: "GATE: FAIL (13 bounds): U7 is not started".
- `scripts/test-protocol.sh`'s step label says what fails.
- Mutants: **PM13** (the quiet drain without `and len(self.buf) > self.target + slack`) and **PM14** (the
  concealment bound r1 + 2000), both in `media_vector_suite`.

**Tests: `QueuedRecordSender`, carry and drain.** The sender moved from `MediaCallAudio.swift` into
`apps/ios/Sources/SimCompanionMedia/QueuedRecordSender.swift`. The main-queue post, the channel's backlog and its
send are passed in as closures, so it can be tested on the host. `MediaCallAudio` builds it over
`DispatchQueue.main` and `L2CAPChannelTransport`.
- Tests (`QueuedRecordSenderTests`):
  - `oneDrainWaitsHoweverManyRecordsCome`;
  - `aDroppedDiscontinuityPassesToTheNextRecordSent`: real MF1 records; only the flags byte changes;
  - `theBacklogWaitsAndStaleRecordsAreDroppedAtTheNextDrain`;
  - `refusedAndClosed`.
- Mutant: **SM18** (a drain is posted for every record).

**Tests: a controller-level carry check with records larger than 1 byte.** New test
`aDroppedDiscontinuityReachesTheChannelOnTheNextRecord` (`CallMediaControllerTest`):
- seven MF1 downlink records (12-byte header, 4-byte payload) are offered while the link thread is busy;
- the overflow drops the flagged first record and the next one;
- the first record the channel gets carries DISCONTINUITY, and every other byte is as the pump made it;
- the pump's own arrays are unchanged;
- the stop line counts `dropped_overflow=2` and `carried_disc=1`.

There is no production change. Mutant: **KM12** (the carry flags the caller's array in place, not a copy).

**NIT: the media-services-reset observer token.** It is now stored in an `ObserverToken`, which removes it when its
holder goes. This is app glue, compiled by CI only.

**NIT: engine restarts in the budget.** `EngineRecovery` has one budget of 20 steps for:
- every "retry later";
- every restart and every rebuild (the new `beginStep(nowMs:rebuild:)`, used by `CallAudioEngine.restart()` and
  `rebuild()`).

When the budget is used up, the step answers `.gaveUp` once for the call, and the engine stops for good. The budget
refills only after the engine has run for 10 s (`stableMs`) with no step: `engineRunning(nowMs:)` at each successful
start marks the run. So a start-then-stop loop, restarted by the 1 s watchdog, ends in `engineGaveUp` instead of
restarting every second forever.
- Tests (`EngineRecoveryTests`):
  - `aStartThenStopLoopEndsInGaveUp`;
  - `restartsRebuildsAndRetriesShareTheBudget`;
  - `onlyAStableRunRefillsTheBudget`;
  - `stableRunsBetweenStepsNeverGiveUp`;
  - the earlier window, retry and reset tests.
- Mutants: **SM19** (a restart or rebuild takes no budget) and **SM20** (any run refills it).

**NIT: queued frames go out only at the next offer.** FRAMING.md 7.7 rule 3 was reworded to match the code, instead
of adding a drain on the transport's can-send signal (section 8, deviation 8). The rule now says: "The queue is
drained when the audio side offers a record (every 20 ms while the call's audio runs), not on the transport's
can-send signal: a waiting record leaves at the first drain after the backlog has fallen, at most one frame time
later, or is dropped there by rule 2." No constant, vector or code changed with it.

**Mutation ids.** The new entries are SM14-SM20, KM12, PM13 and PM14. The plan's U7 names (SM10-SM13, KM8-KM11,
PM2) stay reserved, and audio r2 lab owns PM3-PM12, KM5 and KM6.

### 10.3 Checks after review round 1

**Host checks.** These ran in a fresh clone of f5c9656, the code head
(`/tmp/claude-0/s/911974856728/scratchpad/mut-rv3`), never in this working tree. Afterwards the clone was still clean
(`git status --porcelain` empty).

| Command | Result |
|---|---|
| `scripts/test-protocol.sh` | **exit 0** |
| — vector freshness | every vector file up to date, including `media-v1.json` and `trace-check-r1-r2.txt` |
| — media playout traces | "GATE: FAIL (13 bounds): U7 is not started", then "matches the pinned output: packages/test-vectors/media/trace-check-r1-r2.txt" |
| — Kotlin `:protocol`, `:core` | passed |
| — Swift | generated code up to date; 270 + 216 + 76 + 11 + 27 = 600 tests passed |
| — differential | 4041 checks, 0 failures; byte-identical 334/334; the three selftests detected |
| `swift test` (full; `swift_suite` with its own `--scratch-path`) | exit 0, the same 600 tests passed |
| `(cd apps/android && ANDROID_HOME=/root/android-sdk ./gradlew --no-daemon :core:test --tests '*MediaSendQueue*' --tests '*MediaFrameVectorTest*' :protocol:test --tests '*L2capChannelsTest*' :app:testDevelopmentDebugUnitTest --tests '*CallMediaControllerTest*' --tests '*GatewayMediaPumpTest*' :app:testLabDebugUnitTest --tests 'com.example.simcompanion.gateway.media.*')` | BUILD SUCCESSFUL, exit 0. JUnit: 144 tests, 0 failures, 0 errors |
| — by class | MediaFrameVectorTest 47, MediaSendQueueTest 9, L2capChannelsTest 38; development: CallMediaControllerTest 16, GatewayMediaPumpTest 7; lab (`gateway.media.*`): CallMediaControllerTest 16, GatewayMediaPumpTest 7, FlavorCallAudioPortsLabTest 4 |
| `ANDROID_HOME=/root/android-sdk scripts/check-lab-isolation.sh` | exit 0. "LAB ISOLATION: OK (no lab/helper/app_process/hidden-API symbols and no INTERNET in: developmentDebug developmentRelease; INTERNET in labDebug)" |
| `scripts/media-cross-test.sh` (TMPDIR in the scratchpad) | exit 0. libopus to Concentus correlation 0.9545; Concentus to libopus 0.9526 (threshold 0.90) |
| `bash -n scripts/mutation-smoke.sh`; ids; targets | syntax ok; 631 ids, none repeated; every target found exactly once |

**Mutants.** Each entry was applied once in the same clone with its `mutation-smoke.sh` suite, then reverted
(`run_mutants.sh` in the scratchpad). After every revert the clone was clean.
- The unmutated `swift_suite`, `core_media_suite`, `media_suite` and `media_vector_suite` pass.
  - The first `swift_suite` baseline stopped while checking out swift-protobuf, because the disk was full ("No space
    left on device", other sessions' builds). It was run again after the mutants, with the same scratch path: it
    passed, with the 600 tests.
  - Every Swift mutant below failed on named tests, not on a build error.
- **All 31 entries are caught:**

| Entries | Suite | Caught by |
|---|---|---|
| SM14 | `swift_suite` | `aPipelineMadeMutedSendsSilenceFromItsFirstFrame` |
| SM15 | `swift_suite` | `lowWaterForgetsALargeRequestAfterTwoWindows` |
| SM16, SM17 | `swift_suite` | `resetDownlinkAndRebuildForgetTheRequestSize` |
| SM18 | `swift_suite` | `oneDrainWaitsHoweverManyRecordsCome`, `refusedAndClosed` |
| SM19 | `swift_suite` | `aStartThenStopLoopEndsInGaveUp`, `onlyAStableRunRefillsTheBudget`, `restartsRebuildsAndRetriesShareTheBudget` |
| SM20 | `swift_suite` | `aStartThenStopLoopEndsInGaveUp`, `onlyAStableRunRefillsTheBudget` |
| KM12 | `media_suite` | `aDroppedDiscontinuityReachesTheChannelOnTheNextRecord` (1 of 16 failed) |
| PM13, PM14 | `media_vector_suite` | "STALE: packages/test-vectors/media/trace-check-r1-r2.txt", exit 1 (both survived before the pinned output) |
| PM1 | `media_vector_suite` | "INVARIANT FAILED: r2 drained a frame without the QUIET hint at 1560 ms" |
| KM1, KM2, KM4 | `core_media_suite` | caught |
| KM3, K49, K50, K51 | `media_suite` | caught |
| SM1-SM9, S57, S58 | `swift_suite` | caught |
| KM5, KM6 (audio r2 lab's, in the same `CallMediaController.kt`) | `media_suite` | caught |

The same entries (with PM13 and PM14 still named PM3 and PM4, and without KM5 and KM6) were all caught at af5e9bc in
an earlier clean clone, before the last two merges.

`scripts/mutation-smoke.sh` as a whole was not run.

**CI** (`.github/workflows/ci.yml`, on push to the branch):

| Run | Commit | Result |
|---|---|---|
| 47709498598 | a23a3c9 | failure. The host job's Gradle step got "429 Too Many Requests" from Maven Central (a network limit, not the code). The iOS and Android jobs passed |
| 47714076000 | af5e9bc | success, all three jobs |
| 47717027736 | b7433cf | cancelled by CI when f5c9656 was pushed |
| **47717917557** | **f5c9656** | **success.** Attempt 1: Android and iOS passed; the host job failed on Maven Central 429 again (`:protocol:extractIncludeTestProto` could not resolve kotlinx-serialization-json and junit-jupiter). Attempt 2 (`gh run rerun --failed`): the host job passed |

What run 47717917557 shows:
- **iOS** (macos-26):
  - Xcode 26.6, with CI's own warning "Xcode 26.6 differs from the pinned 27.2 (record this in TEST_RESULTS)";
  - 600 Swift tests passed on macOS;
  - the simulator build of the app ended with "** BUILD SUCCEEDED **". It compiled `MediaCallAudio.swift`,
    `CallAudioEngine.swift`, `CallAudioSession.swift`, `CaptureConverter.swift`, `L2CAPChannelTransport.swift` and
    `CallController.swift`;
  - no Swift warning or error. The only warnings are 2 in COpus C files and one App Intents note.
- **Android:** BUILD SUCCESSFUL, and "LAB ISOLATION: OK (... INTERNET in labDebug)".
- **Host:**
  - the gate FAIL (13 bounds) with "matches the pinned output";
  - 600 Swift tests on Linux;
  - differential 4041 checks, 0 failures;
  - secure session `cargo test` 12 passed, and `cargo deny` "advisories ok, bans ok, licenses ok, sources ok".

So the app glue is **BUILD_VERIFIED for the simulator by CI**, with Xcode 26.6. It is still not built for a device
or with Xcode 27.2, and nothing is DEVICE_VERIFIED. **G2-MEDIA stays BLOCKED**: nothing in this round is evidence
for it.

This record's own commit changes only this file, so CI's `paths-ignore` (docs) does not run on it. f5c9656 is the
last commit CI built.
