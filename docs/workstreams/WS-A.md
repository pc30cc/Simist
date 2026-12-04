# WS-A — Media path between the gateway and the iPhone (host side)

- **Branch:** `claude/ws-a-media` (from `main` d53cd60). **Rules:** `docs/workstreams/README.md`.
- **Scope:** Opus encode/decode, the MF1 media frame on the `media` channel, a jitter buffer with loss concealment,
  the iPhone audio engine and the gateway media pump. The lab helper that captures and injects call audio is WS-M;
  the CallKit controller is WS-I; wiring to the L2CAP `MEDIA` channel and to a call is the coordinator's.
- **Status words:**
  - MF1 codec, jitter buffer, sender/receiver: **IMPLEMENTED** in the Python reference, Kotlin (`apps/android/core`)
    and Swift (`SimCompanionMedia`); **AUTOMATED_TEST_VERIFIED on the host only** (shared vectors in both languages).
  - Opus: libopus 1.5.2 (Swift, Linux) and Concentus 1.0.2 (Kotlin JVM): **AUTOMATED_TEST_VERIFIED on the host**
    (round trips, FEC, PLC, cross-language decode both ways by correlation score).
  - Gateway pump (`gateway/media`): **AUTOMATED_TEST_VERIFIED** with a fake port on the JVM; **BUILD_VERIFIED** in the
    debug APK. `MediaCodecOpusEncoder/Decoder`: **BUILD_VERIFIED only, never run** (needs Android's MediaCodec).
  - iOS `App/SimCompanion/Audio/**` (`CallAudioEngine`, `CallAudioSession`, `CaptureConverter`): **IMPLEMENTED**;
    compiled only by the branch CI's iOS simulator job (section 3). Never run.
  - **Nothing is DEVICE_VERIFIED. No result here is evidence for G2-MEDIA** (spec §19: synthetic tones, loopback and
    simulators never are). Not wired to any transport, call or screen.
- **No cryptography added:** MF1 rides inside the authenticated channel (ADR-0005, ADR-0008). Nothing from 2tell-old's
  section-3 list was taken (no handshake, JSON framing, adb, debugging, keepalive).

## 1. What was built

| Piece | Where | Notes |
|---|---|---|
| Constants | `constants.json` → `media` | MF1 id/version, 12-byte header, payload 1..1275, 48 kHz timestamps, codec `opus`=1, streams downlink=1/uplink=2, flag DISCONTINUITY 0x01, reserved 0xFE, frame errors; `opus` profile (16 kHz mono, 20 ms, VOIP, 32 kbit/s CVBR, complexity 5, FEC on at 10 %, no DTX); `jitter` defaults; push results and pull actions. All PROPOSED |
| Spec | `FRAMING.md` §7 | wire format, encoder refusal order, decoder check order, Opus profile, jitter-buffer rules (7.5), vectors |
| Reference + vectors | `gen_media_vectors.py` → `packages/test-vectors/media/media-v1.json` | 12 encode, 31 decode, 17 jitter scenarios (3 497 steps: in order, reorder, single loss → FEC, burst → PLC, late, duplicate, sequence wrap, underrun/rebuffer, long gap skip, sender 2 % fast/slow, burst overflow, discontinuity reset, far jump reset, interarrival jitter, target shrink, pulls before any frame); in `scripts/generate-vectors.sh` |
| Kotlin core | `apps/android/core/.../core/media/` | `MediaFrame`, `JitterBuffer`, `ConcentusOpusEncoder/Decoder` (adapted from 2tell-old `Codecs.kt`), `MediaSender`, `MediaReceiver`; Concentus 1.0.2 via the version catalogue |
| Swift | `apps/ios/Sources/COpus` (libopus 1.5.2 vendored, COPYING kept), `Sources/SimCompanionMedia`, `Sources/sc-opus-tool` | the same pieces plus `CallMediaPipeline` (thread-safe: records ↔ jitter buffer ↔ libopus ↔ `SampleRing`; capture chunker), `AudioLock` (os_unfair_lock / pthread) |
| Cross-language | `scripts/media-cross-test.sh`, `packages/test-vectors/media/opus-cross/*.json`, Kotlin `OpusCrossTool` (`:core:opusTool`) | each side encodes `synthetic-v1` as MF1 records; the other decodes; pass = correlation > 0.9. Fixtures regenerated only by the script (`--update`) |
| Gateway pump | `apps/android/app/.../gateway/media/` | `CallAudioPort` (Sink: `onDownlink(frame)`, `nextUplink()` asked at the injection device's pace), `MediaRecordChannel`, `MediaClock`, `GatewayMediaPump` (IDLE/RUNNING/STOPPED), `MediaCodecOpus*` (adapted, compiled only) |
| iPhone engine | `apps/ios/App/SimCompanion/Audio/` | `CallAudioSession.configureForCall()` (playAndRecord, voiceChat, `.allowBluetoothHFP`; never activates the session), `CallAudioEngine.start(audioSession:pipeline:)` / `stop()` (input voice processing, mic tap → 16 kHz Int16 → uplink; `AVAudioSourceNode` reads the ring on the render thread; a 10 ms timer tops the ring up; I/O rebuilt on `AVAudioEngineConfigurationChange` with a new uplink stream); `project.yml` links `SimCompanionMedia` |
| Notices | `THIRD_PARTY_NOTICES` | libopus 1.5.2, Concentus 1.0.2 (jar sha256), the Tether-adapted files |

Adapted files carry `Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): <path>`: `VoiceCodec.kt`,
`MediaCodecOpus.kt`, `LibOpus.swift`, `COpus/config/config.h`, `COpus/include/copus_shim.h` (extended with FEC,
loss %, DTX, CVBR and bandwidth controls). The libopus sources themselves are upstream, unmodified.

## 2. Choices made here (for review)

1. **One Opus frame per MF1 record, 20 ms, 16 kHz mono.** Timestamps in 48 kHz ticks (RFC 7587 habit) so a later
   rate change keeps the clock. `payload_length` duplicates the record length on purpose: a mismatch is refused.
2. **In-band FEC on** (2tell-old ran without: L2CAP is reliable, frames go missing only when dropped late). It costs a
   little bitrate and lets the jitter buffer rebuild a single missing frame from the next one (FEC action).
3. **Packet-level jitter buffer, deterministic and integer-only**, so Python, Kotlin and Swift produce identical
   decisions step by step. Drift handled in the packet domain: drop the head frame after 1 s above target + 2,
   insert one concealed frame (STRETCH) after 1 s below target. 2tell-old's sample-domain playout (quiet-frame
   steering, arrival-percentile target) was not ported; it can replace this later behind the same push/pull.
4. **Playout clock = the audio device.** iPhone: the ring is topped up to two frames as the render thread drains it.
   Gateway: the port asks `nextUplink()` once per frame at the injection device's pace. No free-running timer decides
   playout.
5. **Invalid records are counted, never fatal**, unlike LF1/LS1 framing errors: the channel below already
   authenticated them; a bad media frame is a peer bug, not an attack surface worth ending the call for.
6. **Concentus by default on the gateway**, MediaCodec as a compiled alternative (no FEC or PLC through MediaCodec).

## 3. Commands run and their real results (2026-12-04, Linux cloud container, no device, no Mac)

| # | Command | Result |
|---|---|---|
| 1 | Swift 6.3.3 (download.swift.org, sha256 `da8272a5…c6cd19` checked) into `/root/swift-6.3.3`; Android commandlinetools 17093898 + `sdkmanager "platforms;android-37.2" "build-tools;36.0.0" "platform-tools"` into `/root/android-sdk` | `SWIFT_OK` (6.3.3-RELEASE), `SDK_OK` |
| 2 | `python3 -I packages/test-vectors/generator/gen_media_vectors.py` | wrote `media-v1.json`: 12 encode, 31 decode, 17 jitter scenarios (3 497 steps) |
| 3 | `scripts/generate-vectors.sh --check` | exit 0; all eight generators up to date |
| 4 | `./gradlew :core:test` (first runs) | first run 86 tests, 3 failed (my round-trip test pulled past the stream's end and counted the tail of concealment as loss; test fixed to stop at the stream's end); then **86 tests, 0 failures** (`:core`: MediaFrameVectorTest 47, JitterBufferVectorTest 18, OpusConcentusTest 6, OpusCrossTest 3, existing 12) |
| 5 | `swift build` / `swift test` in `apps/ios` (first runs) | first build: 5 errors (optional pointers into libopus on Linux), then Swift 6 concurrency errors in the new tests; fixed; **226 tests in 28 suites passed** (SimCompanionMediaTests: 17 test functions, the vector ones parameterised over every case) |
| 6 | `scripts/media-cross-test.sh` | first run exit 1 (a `grep -v` with no output under `set -e` in the script itself; fixed); then exit 0: **Concentus decodes libopus: correlation 0.9545; libopus decodes Concentus: 0.9526** (threshold 0.90) |
| 7 | `./gradlew :app:testDevelopmentDebugUnitTest --tests "…gateway.media.*"` | attempt 1 at first FAILED before compiling: Maven Central HTTP 429 on `zxing core 3.5.4` (the known per-IP limit); the retry loop then passed: GatewayMediaPumpTest **5 tests, 0 failures** |
| 8 | `ANDROID_HOME=/root/android-sdk ./gradlew --max-workers=2 :core:test :app:testDevelopmentDebugUnitTest :app:assembleDevelopmentDebug :app:lintDevelopmentDebug` (head d148ce9) | **exit 0**: `:core` 86 tests, `:app` 167 tests, 0 failures; APK built (`app-development-debug.apk`, 39 185 776 B); lint 0 errors, 8 warnings, **none in `gateway/media`** |
| 9 | `PATH=/root/swift-6.3.3/usr/bin:$PATH scripts/test-protocol.sh` (head d148ce9) | **exit 0**: vectors fresh; Kotlin `:protocol` + `:core` pass; Swift **226 tests in 28 suites passed**; differential 4 017 checks, 0 failures |
| 10 | `./gradlew :app:testDevelopmentDebugUnitTest --tests "…gateway.media.*"` after adding `onChannelClosed` | GatewayMediaPumpTest **6 tests, 0 failures** |
| 11 | Branch CI (`gh api repos/pc30cc/Simist/actions/runs?branch=claude/ws-a-media`) | see section 4 |

Not run: `scripts/mutation-smoke.sh` (no mutants were added for MF1 yet; open item), anything on a Mac or a phone.

## 4. CI

The iOS simulator job is the only compile of `App/SimCompanion/Audio/**` (BUILD_VERIFIED there, never run).

| Run | Head | Result |
|---|---|---|
| 47420005507 | 48fba98 | Android job success; the rest cancelled by the next push (concurrency group) |
| 47421190191 | a0e824d | cancelled by the next push |
| 47421423377 | 2b99601 | **success**: host tests, Android build/tests/lint, iOS xcframework + Swift tests on macOS (226 tests) + simulator build. The iOS log showed two warnings in my code: `allowBluetooth` deprecated (renamed `allowBluetoothHFP`) and a captured `self` in the configuration-change observer; both fixed in a420f6e |
| 47422976237 | a420f6e | **success** on all three jobs; no warning or error from `Audio/` or `SimCompanionMedia` in the iOS log |

## 5. Open questions for the coordinator

1. **Background audio during a CallKit call.** The engine declares no background mode. A CallKit call's audio
   normally keeps running in the background only with `UIBackgroundModes` `audio` (used while the CallKit session is
   active, not to stay awake). Adding it is a project/Info.plist decision for the coordinator and WS-I; spec §15/§20
   forbid it as a keepalive, not for an active call. Not added here.
2. **Wiring (coordinator, at merge with WS-I and WS-W):** iPhone: `MediaCallAudio` (Audio/) has the exact methods of
   WS-I's `CallAudioHook`; add `extension MediaCallAudio: CallAudioHook {}` and set `CallController.audio`; its
   `makePipeline` closure builds a `CallMediaPipeline` whose `sendRecord` is WS-W's channel `send(record)`, with
   WS-W's `onRecord` → `pipeline.receive(record:)` and `onClosed` → nil next time (engine stays off);
   `prepareSession()` (= `CallAudioSession.configureForCall()`) before fulfilling the CallKit action. Gateway:
   `GatewayMediaPump(port, MediaRecordChannel { wsw.send(it) }, clock)`, WS-W's `onRecord` → `onMediaRecord`,
   `onClosed(reason)` → `onChannelClosed(reason)`, `stop()` at call end. No L2CAP code was written here.
3. **Version catalogue:** `concentus` was added to `gradle/libs.versions.toml` (one version, one library line).
   `scripts/generate-vectors.sh` got the new generator; `apps/ios/project.yml` links `SimCompanionMedia`.
4. **Mutation smoke** for MF1/jitter (K/S mutants) is not yet added to `scripts/mutation-smoke.sh` (coordinator-owned
   numbering).
5. **Concentus licence** is BSD-3 per upstream; its POM names only "LICENSE" — re-check before any distribution.
