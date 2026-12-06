# AUDIO-R2-LAB — audio r2 units U2 (lab bridge) and U8 (LAB-001 media step, G2-MEDIA procedure)

- **Branch:** `claude/audio-r2-lab`, from `main` 2531fc5. The other units of the reviewed plan are elsewhere: U1, U3,
  U4, U6 and U7 on `claude/audio-r2-ios`; U5 later.
- **Scope rules kept:** lab isolation (INTERNET in the lab flavor manifest only, loopback to the helper only; the
  development variants are checked to have none); nothing from 2tell-old comparison section 3 or the LAB-001
  "Forbidden" list (no debugging turned on by code, no `adb tcpip`, no self-ADB, no network switches, no recording or
  storing of call audio). `LinkTestController.kt` and `scripts/mac/capture-lt1.sh` are not touched.
- **Status words:** see each unit. **Nothing here is DEVICE_VERIFIED. Nothing here is G2-MEDIA evidence; G2-MEDIA stays
  BLOCKED.** No phone and no Mac were used: nothing ran on a device.
- Not edited here (the coordinator moves these records): `docs/STATE.md`, `docs/BACKLOG.md`, `docs/TEST_RESULTS.md`,
  `CLAUDE.md`.

## U2 — the lab bridge can connect and fails honestly

**Status:** IMPLEMENTED; AUTOMATED_TEST_VERIFIED on the host (JVM and Robolectric tests below); BUILD_VERIFIED (lab
debug, development debug and release APKs built by the isolation check). Never run on a phone: whether the bridge now
connects on phone A, whether START reports the capture state honestly there, and whether a bridge connected mid-call
gets a MEDIA offer there are device questions for the coordinator with the owner.

### What changed
| Piece | Where | Change |
|---|---|---|
| INTERNET, lab only | `apps/android/app/src/lab/AndroidManifest.xml` | Declared with a comment: loopback to the helper only (Android needs it even for 127.0.0.1). |
| Isolation check | `scripts/check-lab-isolation.sh` | Always builds developmentDebug, developmentRelease and labDebug first (their old APKs removed before the build, so a stale APK is never read); fails if a development APK declares `android.permission.INTERNET` (aapt2 `dump permissions`); requires it in the lab debug APK (positive control); BLOCKED (exit 3) without aapt2. `${v^}` (bash 4) replaced. |
| Honest START | `labhelper/.../StartReport.kt` (new, pure), `HelperMain.kt` | `started` is true only when capture opened; each direction's method and open flag; errors carry the direction, the method and the root exception's class only (no message). The old `routed` field (it carried the device's product name) is gone; `routedToCall` stays. |
| Bridge | `src/lab/.../HelperBridge.kt`, `LabCallAudioPort.kt` | New `onFailed`: called once when a START is answered `started: false`, or when the helper connection ends while BRIDGING (outside the bridge's lock). BRIDGING still only on `started: true`. A connect without HELLO now closes the socket. Log tag `sim-lab` → `SC.lab` (read by the U8 media capture); logs carry exception class names, never messages. |
| Lab port | `src/lab/.../LabMediaPort.kt` | Forwards `onFailed` to the new `CallAudioPort.Sink.onPortFailed`, once per start, under its lock, never after `stop()`. |
| Pump | `gateway/media/GatewayMediaPump.kt`, `CallAudioPort.kt` | `Sink.onPortFailed(reason)`: the pump stops at once on the port's thread; logs the fixed reason. |
| Controller | `gateway/media/CallMediaController.kt` | `CallAudioPortSource.observe(listener)` (default: a no-op handle, so the development provider is unchanged). Registered in `onSessionReady`, closed in `onSessionEnded`; a change posts `portsChanged()` to the link Handler, which offers MEDIA to a call already ACTIVE. Each attempt wraps its port so that a port failure reaches `portFailed()` on the link context: the channel is released and the one retry is used. `LinkTestController.kt` is not touched. |
| Lab provider | `src/lab/.../LabBridgeHolder.kt`, `src/lab/.../media/FlavorCallAudioPorts.kt` | The holder notifies observers when `set`/`clear` change the bridge; the lab provider's `observe` uses it. |
| Lab screen | `src/lab/.../LabActivity.kt` | Connect runs on one background thread (`lab-bridge-io`) and posts the result; Probe, Self-test, Start and Stop too (they write to the socket, which Android also refuses on the main thread). |
| CI | `.github/workflows/ci.yml` | The lab step also runs `gateway.media.*` (one line). |
| Privacy map | `docs/PRIVACY_DATA_MAP.md` | G22 and RG17 (INTERNET lab only, loopback, checked absent from the development APKs; honest START; release on failure), the "No IP egress" scope bullet, G20 and the canary row (`SC.lab`). |
| Mutants | `scripts/mutation-smoke.sh` | New `lab_suite` (`:labhelper:test` + the lab variant's `gateway.lab.*` and `gateway.media.*`; Android SDK, so in `blocked_reason` and the baseline loop). LM1, KM5, KM6 appended at the end. |

### Tests added
- `StartReportTest` (labhelper, 4): capture open and inject failed → started, with the inject error; capture failed →
  not started; both open → no errors; error texts are `direction:method ExceptionClass` only (a message with a model,
  a path, a package and a number never appears; a reflection wrapper is unwrapped).
- `HelperBridgeTest` (lab, Robolectric, 3): a fake helper on a loopback socket of this host (HelperAuth's helper side,
  HELLO, START answered by the real `StartReport`): `started: false` → `onFailed(REASON_NO_CAPTURE)` once, state stays
  CONNECTED, an unsolicited answer fails nothing; `started: true` → BRIDGING, then the helper's socket closing →
  `onFailed(REASON_CONNECTION_ENDED)` once; a bridge stopped before the helper goes away fails nothing.
- `LabMediaPortTest` (+1): an `onFailed` reaches the sink once per start; nothing after `stop()`.
- `FlavorCallAudioPortsLabTest` (+1): setting and clearing the bridge notify an observer once each; no notification
  for the same bridge again, for clearing another bridge, or after the handle is closed. Now run by CI.
- `CallMediaControllerTest` (+2, 1 extended): a port that appears after ACTIVE gives exactly one offer (posted to the
  link context; none without an ACTIVE call; none after the session ended, whose end also stops observing); a port
  failure releases the channel and uses the one retry (then no loop; a late failure changes nothing); the development
  provider still never offers (also through a controller over the real development `FlavorCallAudioPorts`).
- `GatewayMediaPumpTest` (+1): `onPortFailed` stops the pump once, nothing is encoded after it, the log has the fixed
  reason line and a counts-only stop line with no payload bytes.

### Commands and real results (Linux cloud container, 2026-12-06; `ANDROID_HOME=/root/android-sdk`, build-tools 36.0.0)
| # | Command | Result |
|---|---|---|
| U2-1 | Baseline on the unmodified tree: `(cd apps/android && ./gradlew --no-daemon :labhelper:test :app:testLabDebugUnitTest --tests 'com.example.simcompanion.gateway.lab.*' --tests 'com.example.simcompanion.gateway.media.*' :app:testDevelopmentDebugUnitTest --tests '*CallMediaControllerTest*' --tests '*GatewayMediaPumpTest*')` | BUILD SUCCESSFUL |
| U2-2 | Baseline `./gradlew -q :app:assembleDevelopmentDebug :app:assembleDevelopmentRelease :app:assembleLabDebug`, then `aapt2 dump permissions` on each APK | exit 0; **no APK declared INTERNET** (development debug and release: 15 permissions each; lab debug: 15). So the new check does not fail on the current tree (the plan's stop condition did not occur). |
| U2-3 | The same Gradle command as U2-1, after U2 | **BUILD SUCCESSFUL**, 0 failures: labhelper 23 (StartReport 4, HelperAuth 3, ToneDetector 8, Frames 3, PeerUid 5); lab variant 34 (LabMediaPort 6, HelperBridge 3, GatewayMediaPump 7, FlavorCallAudioPortsLab 4, CallMediaController 14); development 21 (GatewayMediaPump 7, CallMediaController 14) |
| U2-4 | `ANDROID_HOME=/root/android-sdk scripts/check-lab-isolation.sh` | **exit 0** in 4 min 19 s: `building developmentDebug developmentRelease labDebug ...`, `scanning developmentDebug`, `scanning developmentRelease`, `positive control labDebug: declares android.permission.INTERNET (loopback to the helper)`, `LAB ISOLATION: OK (no lab/helper/app_process/hidden-API symbols and no INTERNET in: developmentDebug developmentRelease; INTERNET in labDebug)` |
| U2-5 | `grep -n gateway.media .github/workflows/ci.yml` | line 125: the lab step runs `--tests 'com.example.simcompanion.gateway.lab.*' --tests 'com.example.simcompanion.gateway.media.*'` |
| U2-6 | `bash -n scripts/mutation-smoke.sh`; `grep -cF` of the LM1, KM5, KM6 target texts and of K49, K50, K51 | syntax OK; each target text found exactly **1** time |
