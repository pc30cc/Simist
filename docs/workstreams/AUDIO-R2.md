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
  - the iPhone app glue under `apps/ios/App` is **IMPLEMENTED only**. It was not compiled here (section 6).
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
| — | (this file) | this record |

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
  `L2CAPChannelTransport.pendingSends`.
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
- `setUplinkMuted(_:)` encodes zeros, so sequence and timestamp stay continuous.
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
`xcodebuild` (`scripts/build-ios.sh`) before any device run:
- `apps/ios/App/SimCompanion/Audio/CallAudioEngine.swift`. U1, U3 and U4 changed it:
  - the sink node, the pump and the feeder;
  - the observers and the watchdog;
  - `stop()` returning the summary.
- `apps/ios/App/SimCompanion/Audio/CallAudioSession.swift` (U3: `configureForCall` is `@discardableResult throws ->
  String?`).
- `apps/ios/App/SimCompanion/Audio/CaptureConverter.swift` (U4: mono Float32 input, reused output buffer).
- `apps/ios/App/SimCompanion/Audio/MediaCallAudio.swift`. U1, U3 and U4 changed it:
  - `QueuedRecordSender`;
  - start retries and the media-services-reset observer;
  - mute and `micWarning`.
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

All of these ran at 35648b6, the U6 commit; this record changes no code.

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
6. **U6, the docs.** The r1/r2 table and the failure are recorded here instead of in TEST_RESULTS and BACKLOG, which
   this session may not edit.
7. **U7 not implemented**, because of the gate (section 5).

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
