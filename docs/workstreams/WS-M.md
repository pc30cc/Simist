# WS-M — LAB-001 shell-uid call-audio lab helper and lab app side

- **Branch:** `claude/ws-m-lab-helper` (from `main` d53cd60). **Rules:** `docs/workstreams/README.md`.
- **Session:** cloud container (Linux x86_64), 2026-12-04. **No Mac, no phones, no SIM: nothing was installed or run on
  a device.** The coordinator runs H2–H6 with the owner and a consenting third line (D15).
- **Authorization:** D04 (ADR-0006 R9, `docs/lab/LAB-001-debugging-assisted-call-audio.md`). H1 passed earlier on the
  gateway phone; H2–H6 are not run.
- **Status words:** the lab helper and the lab app side are **IMPLEMENTED** and **BUILD_VERIFIED** (labhelper + lab
  debug APK + development debug APK assembled on the host Android SDK). The pure helper logic (framing, mutual auth,
  peer-uid lookup, synthetic phrase, detector) is **AUTOMATED_TEST_VERIFIED on the host** (19 JVM tests). The Mac
  scripts and the device procedure are **DOCUMENTED, NOT RUN**. **Nothing is DEVICE_VERIFIED; no hypothesis H2–H6 is
  resolved; D04's production decision stays OPEN.**

## 1. What was built

| Item | Where | Status |
|---|---|---|
| New Gradle module `:labhelper` (shell-uid helper, runs via `app_process`) | `apps/android/labhelper/` | IMPLEMENTED, BUILD_VERIFIED |
| Downlink capture, uplink injection, `isPstnCallAudioInterceptable` probe (hidden APIs by reflection only) | `labhelper/.../helper/CallAudio.kt` | IMPLEMENTED (reduced from 2tell: no vendor mute / mic / redirect / Net / Diag) |
| Shell environment for `app_process` (system context as `com.android.shell`) | `labhelper/.../helper/ShellEnv.kt` | IMPLEMENTED (adapted) |
| Mutual challenge-response (HMAC, label-bound, token never on the wire) | `labhelper/.../helper/HelperAuth.kt` | IMPLEMENTED, AUTOMATED_TEST_VERIFIED (3 tests) |
| Loopback server: 127.0.0.1 only, **peer-uid gate** (only the lab app's uid) + challenge-response, serve/probe/selftest | `labhelper/.../helper/HelperMain.kt` | IMPLEMENTED, BUILD_VERIFIED |
| Peer-uid lookup via `/proc/net/tcp*` (pure) | `labhelper/.../helper/PeerUid.kt` | IMPLEMENTED, AUTOMATED_TEST_VERIFIED (5 tests) |
| Framing (length-prefixed, PCM/JSON) | `labhelper/.../helper/Frames.kt` | IMPLEMENTED, AUTOMATED_TEST_VERIFIED (3 tests) |
| Synthetic test phrase + in-memory detector (H3/H4), pure Kotlin | `labhelper/.../helper/SynthPhrase.kt`, `ToneDetector.kt` | IMPLEMENTED, AUTOMATED_TEST_VERIFIED (8 tests: clean/noise/steady-tone/delay/gain/wrong-phrase) |
| `lab` product flavor (`.lab`, debug signing only; release variant disabled) | `apps/android/app/build.gradle.kts` | IMPLEMENTED, BUILD_VERIFIED |
| `LabCallAudioPort` (seam for WS-A media) | `apps/android/app/src/lab/.../lab/LabCallAudioPort.kt` | IMPLEMENTED |
| `HelperBridge` — connect-only (no self-ADB; connects to a helper the tester's computer started) | `apps/android/app/src/lab/.../lab/HelperBridge.kt` | IMPLEMENTED, BUILD_VERIFIED |
| Lab screen / launcher (connect, probe, self-test, start/stop) | `apps/android/app/src/lab/.../lab/LabActivity.kt`, `src/lab/AndroidManifest.xml`, `src/lab/res/values/strings.xml` | IMPLEMENTED, BUILD_VERIFIED |
| `include(":labhelper")` (SDK-gated, beside `:app`) | `apps/android/settings.gradle.kts` | IMPLEMENTED |
| Isolation check (fails if a dev/production variant carries lab/helper/`app_process`/hidden-API symbols) | `scripts/check-lab-isolation.sh` | IMPLEMENTED, host-run PASS; added to CI android job |
| Mac scripts (not run): start helper (USB adb only), H2–H5 run + report | `scripts/mac/lab-helper-start.sh`, `lab-001-run.sh`, `lab-001-report.py` | DOCUMENTED, NOT RUN |
| Device procedure + H6 socket threat notes | `docs/lab/LAB-001-procedure.md` | DOCUMENTED |
| MIT notice + adapted-file list | `THIRD_PARTY_NOTICES` | DONE |

Not built (out of WS-M scope): Opus / the link transport (the port is left for the coordinator to glue to WS-A); the
vendor earpiece/mic muting and redirect-mode ladder (they write vendor audio params, not needed for H2–H4); self-ADB
and anything that turns debugging on (FORBIDDEN).

## 2. Design decisions

### 2.1 Isolation (LAB-001 "Isolation")
- All shell-uid code is in `:labhelper`, packed **only** into the `.lab` flavor via `labImplementation(project(":labhelper"))`.
  The `.lab` flavor has its own id suffix `.lab`, debug signing only; the `lab`+`release` variant is disabled in
  `androidComponents { beforeVariants … }` so no release/store build of it can exist.
- `scripts/check-lab-isolation.sh` dexdumps the `developmentDebug`/`developmentRelease` APKs and fails on any of:
  `Lcom/example/simcompanion/lab/`, `app_process`, `getCallDownlinkExtractionAudioRecord`,
  `getCallUplinkInjectionAudioTrack`, `isPstnCallAudioInterceptable`, `registerAudioPolicy`; and it fails if
  `:labhelper` is on the development runtime classpath. Verified meaningful: the `.lab` APK contains 967
  `Lcom/example/simcompanion/lab/` refs + the two interception APIs; the development APK contains none.

### 2.2 Socket reachability (LAB-001 H6)
- The helper binds `127.0.0.1` only — never a routable address. Two independent gates before any audio: (1) a
  **peer-uid check** (the connecting socket's owner, from `/proc/net/tcp*`, must equal the lab app's uid passed on the
  command line); (2) the **mutual challenge-response** over a per-launch token that never crosses the socket. `HelperMain`
  refuses to `serve` any uid below 10000. See `docs/lab/LAB-001-procedure.md` "H6" for the full notes.

### 2.3 No self-ADB (LAB-001 "Forbidden"; comparison section 3)
- The app's `HelperBridge` is connect-only: it has no `Adb`, no `HelperLife`, no launch command, no `adb tcpip`, no
  Wireless-debugging pairing, nothing that turns debugging on. The helper is always started by the tester's computer
  over USB (`scripts/mac/lab-helper-start.sh`, which refuses when there is no USB device and changes no setting).

### 2.4 Synthetic audio only, nothing stored (LAB-001 "Forbidden")
- H3/H4 use a `SynthPhrase` (a deterministic hopping-tone codeword), never real audio. The detector (`ToneDetector`)
  returns a score in memory; captured samples are discarded. No PCM is written to a file, log or network. The helper's
  logs carry events/states/counts and detector scores only.

### 2.5 Reuse (D18)
- Adapted from Tether 1.3.3 (MIT, public upstream d1f97d3; same code as 2tell-old b5998b5 per comparison §1 — the
  coordinator's convention). Each adapted file carries the header naming its original tether path, and
  `THIRD_PARTY_NOTICES` lists them and keeps the MIT notice. New (no Tether code): `PeerUid`, `SynthPhrase`, the
  detector scoring, `LabCallAudioPort`, `LabActivity`.

## 3. Commands run and real results (host; 2026-12-04)

Android SDK installed into `/root/android-sdk` (commandlinetools 17093898; `platforms;android-37.2`,
`build-tools;36.0.0`, `platform-tools`). JDK 21.0.13.1 (the build targets 17). Swift not installed in this session.

| # | Command | Result |
|---|---|---|
| 1 | `./gradlew :labhelper:test` | **BUILD SUCCESSFUL**; JUnit XML: Frames 3, HelperAuth 3, PeerUid 5, ToneDetector 8 — **19 tests, 0 failures, 0 errors, 0 skipped** |
| 2 | `./gradlew :app:testDevelopmentDebugUnitTest` | **BUILD SUCCESSFUL** (existing WS-T/other dev unit tests; unaffected by WS-M) |
| 3 | `./gradlew :app:assembleLabDebug` | **BUILD SUCCESSFUL**; `app-lab-debug.apk` (≈38.7 MB) |
| 4 | `./gradlew :app:assembleDevelopmentDebug` | **BUILD SUCCESSFUL**; `app-development-debug.apk` (≈38.6 MB) |
| 5 | `scripts/check-lab-isolation.sh` (ANDROID_HOME set) | **LAB ISOLATION: OK** (developmentDebug, developmentRelease; exit 0) |
| 6 | `scripts/test-protocol.sh` | vectors fresh; Kotlin `:protocol`/`:core` **pass**; Swift package + differential **BLOCKED (no Swift toolchain in this session)** → exit 3. WS-M changes touch no protocol/vector code; the CI macOS job covers Swift. |

One real failure found and fixed during development: `ToneDetector` scored pure noise 0.60 (> 0.55) because the
offset search inflated a single ratio; the score now multiplies the energy ratio by the matched-segment fraction, so
noise cannot reach threshold by a lucky alignment (test `pureNoiseScoresLow` green).

## 4. CI
- Added to the existing `android` job in `.github/workflows/ci.yml`: `:labhelper:test` + `:app:assembleLabDebug`, then
  `scripts/check-lab-isolation.sh` (all deviceless). Branch CI result: _to be read from the branch run after push_
  (`gh api repos/pc30cc/Simist/actions/runs?branch=claude/ws-m-lab-helper`).

## 5. Open questions for the coordinator
- **Media glue (WS-A):** `LabCallAudioPort` exposes downlink-out / uplink-in / sampleRate / state. Confirm the frame
  size / rate contract (16 kHz, 20 ms mono PCM here) matches WS-A's codec expectations before wiring.
- **Lab app id:** I used `com.example.simcompanion.gateway.dev.lab` as the default in the Mac scripts (the `.lab`
  flavor over the `development` base gives `…gateway.dev.lab`). Confirm, or set `LAB_APP_ID` when running.
  *Coordinator at merge (TEST_RESULTS #147):* `lab` is a sibling flavor of `development` in the `channel` dimension, so
  it does not inherit `.dev`; `aapt2 dump badging` of `app-lab-debug.apk` reads `com.example.simcompanion.gateway.lab`.
  The two Mac scripts and the procedure now use that id.
- **H4 verdict on line C:** the procedure judges injection on C's own detector (A's `VOICE_UPLINK` can be blind). The
  coordinator needs a way to run the detector on C (a second lab phone, or C plays-then-listens). Noted in the procedure.
- **Device runs:** H2–H6 need the owner, a live consenting call and (for H4) a detector on C. All exit-4 "needs owner"
  points are marked in `lab-001-run.sh`.
