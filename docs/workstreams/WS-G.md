# WS-G — Media glue: a call's audio over the authenticated L2CAP MEDIA channel

- **Branch:** `claude/ws-g-media-glue` (from `main` 2129beb; `main` 18421b2 merged in before the final runs).
  **Design:** ADR-0008 (decision 7 amended here), LINK.md 5.3, FRAMING.md 7, WS-A/WS-W/WS-I/WS-M records.
- **Status words:**
  - Background exemption in both channel managers (`keepInBackground`): **IMPLEMENTED, AUTOMATED_TEST_VERIFIED** on
    the host (4 new scenario tests in Kotlin and Swift with the same names).
  - Gateway `CallMediaController` + flavor providers + hooks: **IMPLEMENTED, AUTOMATED_TEST_VERIFIED** (12 JVM tests,
    3 lab tests) and **BUILD_VERIFIED** (development and lab debug APKs, development release, lint).
  - iPhone `MediaCallCoordinator`: **IMPLEMENTED, AUTOMATED_TEST_VERIFIED** (6 tests, Linux and macOS CI).
  - iPhone app glue (`MediaCallAudio`, CallKit hook, acceptor, `UIBackgroundModes` `audio`): **IMPLEMENTED; compiled by
    the branch CI's simulator build only** (BUILD SUCCEEDED, Info.plist check OK). Never run.
  - **Nothing is DEVICE_VERIFIED. Not G2-MEDIA evidence.** No phone, no Mac, no call, no helper here (D15).
- No cryptography, protocol, pairing or link change. No audio is written anywhere but the MEDIA channel; logs carry
  states, reasons and counts only. No keepalive, no voip/PushKit, no silent audio, no timer that keeps the app awake.
  Nothing adapted from Tether.

## 1. What was built

| Piece | Where | Notes |
|---|---|---|
| Background exemption | `L2capChannels.kt` / `.swift` `L2capCompanionChannels.keepInBackground(purpose, keep)`, `keptInBackground(purpose)` | Only MEDIA can be kept (false for BULK, nothing changes). While kept: `setForeground(false)` keeps the MEDIA channel, a MEDIA offer is accepted in the background. Everything else still released/declined. Clearing it in the background releases the MEDIA channel at once (`NOT_NEEDED`). |
| ADR | `docs/adr/ADR-0008-l2cap-channels.md` decision 7, "Amendment (coordinator, 2026-12-04; WS-G)" | documented `audio` background mode only while CallKit's audio session is active; no keepalive; to be measured on phones |
| Gateway controller | `app/src/main/.../gateway/media/CallMediaController.kt` | Runs on the link Handler. `onSessionReady(opener)` / `onSessionEnded()` from `GatewayLinkSession`; `onCall(snapshot)` from `CallRegistry` (posted to the link thread; live calls seeded at start). A call that reached ACTIVE (HELD keeps it) + READY authenticated session + a port → one `open(MEDIA, 10 s)`. Bound → `GatewayMediaPump` (port, `MediaRecordChannel` = hand to the link thread then `channel.send`, at most 25 frames in flight, more dropped and counted by the pump). `onRecord` → `pump.onMediaRecord`; `onClosed` → `pump.onChannelClosed`. Last connected call ends → `pump.stop()` then `release()`. Session ends → pump stops, no release (the manager ends channels with SESSION_ENDED). A failed/declined/expired/dropped offer or a port that does not start → at most one more offer per call after 2 s, then nothing until the call ends; a new session during the call starts the count again. |
| Flavor providers | `src/development/kotlin/.../gateway/media/FlavorCallAudioPorts.kt` (null), `src/lab/java/.../gateway/media/FlavorCallAudioPorts.kt` (`LabMediaPort` over `LabBridgeHolder.bridge` when CONNECTED/BRIDGING) | `LabBridgeHolder` (lab) set by `LabActivity` on a successful Connect, cleared on reconnect/destroy |
| Gateway hooks | `GatewayLinkSession(media = …)`: `media.onSessionReady { channels.open(MEDIA, …) }` after `channels.startSession`; `media.onSessionEnded()` before `channels.endSession()`. `LinkTestController`: controller only for the stored pairing's sessions (like commands), call observer added/removed with the session | |
| Lab link (separate commit 3689df0) | `build.gradle.kts` lab `LINK_TEST_ENABLED=true`; lab manifest: `LinkTestService` + FGS permissions as development | without it a lab build runs no LK1 session, so the lab port could never reach the iPhone. Drop the commit if the lab should stay without the link |
| iPhone coordinator | `Sources/SimCompanionMedia/MediaCallCoordinator.swift` | inputs `setCallUp`, `channelDidBind/Close`, `audioSessionActivated/Deactivated` → `.startEngine/.stopEngine/.none`; engine only when all three hold, any order; `acceptsMediaOffer` and `keepMediaInBackground` = call up |
| iPhone glue | `App/SimCompanion/Audio/MediaCallAudio.swift` (rewritten): `MediaCallAudio` (@MainActor; coordinator, engine, `extension MediaCallAudio: CallAudioHook`), `MediaChannelLink` (MEDIA acceptor + `ChannelHandler`, main queue), `MainQueueRecordSender` (capture thread → main queue `channel.send`, ≤ 25 in flight) | `PhoneCenter` owns it (`let media`), sets `callKit.audio = media`, calls `media.setCallUp(planner.hasCalls)` after every plan; `LinkSessionModel` calls `phone.media.install(on: ch)` for each new channel manager. Call up → offers accepted and MEDIA kept in background; call down → flag cleared, channel released |
| CallKit hook | `CallController.swift`: `CallAudioHook.prepareCallAudio()` (default no-op) called before fulfilling `CXStartCallAction` / `CXAnswerCallAction` | `MediaCallAudio.prepareCallAudio()` = `CallAudioSession.configureForCall()` |
| Info.plist | `project.yml`: xcodegen `info:` → `Config/SimCompanion-Info.plist` (git-ignored, written by `xcodegen generate`) with `UIBackgroundModes: [audio]`; `INFOPLIST_KEY_NSMicrophoneUsageDescription` (the engine taps the microphone and the app had no usage string) | `scripts/build-ios.sh` now fails unless the built app's background modes are exactly `audio` and the microphone string exists |
| Mutations | `scripts/mutation-smoke.sh` K46–K51, S54–S58, new `media_suite` (`CallMediaControllerTest`, BLOCKED without SDK like `app_suite`) | |

## 2. Commands and real results (2026-12-04, Linux cloud container)

| # | Command | Result |
|---|---|---|
| 1 | Swift 6.3.3 from download.swift.org, sha256 `da8272a5…c6cd19` checked → `/root/swift-6.3.3`; Android commandlinetools 17093898 + `platforms;android-37.2` `build-tools;36.0.0` `platform-tools` → `/root/android-sdk` | `swift.tgz: OK`, `Swift version 6.3.3`, SDK listed |
| 2 | `scripts/test-protocol.sh` (head 1e6fe8f, after merging main 18421b2) | **exit 0**: vectors fresh; Swift **333 tests in 41 suites passed**; differential 4017 checks, 0 failures |
| 3 | `./gradlew :core:test :labhelper:test :app:testDevelopmentDebugUnitTest :app:testLabDebugUnitTest :app:assembleDevelopmentDebug :app:assembleLabDebug :app:lintDevelopmentDebug` (1e6fe8f) | **exit 0** (BUILD SUCCESSFUL): `:protocol` 703 tests (incl. 37 `L2capChannelsTest`), `:core` 86, `:labhelper` 19, app development 182 (incl. 12 `CallMediaControllerTest`), app lab 190 (incl. 3 `FlavorCallAudioPortsLabTest`), 0 failures; APKs development 39 284 080 B, lab 39 399 331 B; lint 0 errors, 8 warnings, none in `gateway/media` |
| 4 | `scripts/check-lab-isolation.sh` | first run: `! build of developmentRelease failed` (exit 1; the script's quiet `--no-daemon` build). `./gradlew :app:assembleDevelopmentRelease` alone: BUILD SUCCESSFUL. Re-run: **LAB ISOLATION: OK** (developmentDebug, developmentRelease). Extra: `dexdump` of the development APK has **0** `Lcom/example/simcompanion/gateway/lab/` classes |
| 5 | WS-G mutants only (clean clone at 3689df0, `MUTATIONS` filtered to K46–K51/S54–S58) | baseline kotlin/swift/vector/app/media suites pass; **11/11 caught, all reverted**, main tree unchanged, exit 0 |
| 6 | Branch CI run 47435345515 (head 1e6fe8f) | **all three jobs success**; iOS job: `** BUILD SUCCEEDED **`, `OK: Info.plist UIBackgroundModes = audio only; NSMicrophoneUsageDescription present`, macOS `swift test` 333 tests/41 suites. (Run 47435062511 on 1f919e8 was cancelled by the next push.) |

## 3. Not run / not verified
- Any device run: call audio both ways over MEDIA, the iPhone with a locked screen during a call (does iOS keep the
  L2CAP channel and the GATT link with `audio` while CallKit's session is active?), the lab helper bridged to a real
  call, microphone permission prompt. For the coordinator with the owner (G2-MEDIA 3-device procedure, spec §19).
- The full `mutation-smoke.sh` (all ~118 entries): only the 11 new ones were run here.
- iOS app on a Mac with signing: CI's unsigned simulator build only.

## 4. Open questions for the coordinator
1. **Lab link enabled** (commit 3689df0): needed for the lab path to work at all; keep or drop?
2. **`NSMicrophoneUsageDescription`** added (wording is a placeholder for the owner's copy); without it the engine's
   microphone tap would crash the app on the first call audio.
3. `scripts/check-lab-isolation.sh` matches `Lcom/example/simcompanion/lab/` but the lab classes live in
   `…/gateway/lab/`; I did not change WS-M's script (checked by hand, 0 found). Add the `gateway/lab` pattern?
4. If the lab helper is connected only after a call is already ACTIVE, the next call snapshot (e.g. hold) triggers
   the offer; a call with no further state change gets none. Connect the helper before the call (LAB-001 order).
5. The gateway's `GatewayMediaPump` stats go to logcat (`SC.media`), not to the link screen, to keep the screen readable.
