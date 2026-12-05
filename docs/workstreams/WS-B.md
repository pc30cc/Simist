# WS-B — The companion's link in the background and on the lock screen; the gateway after a reboot (ADR-0009)

- **Branch:** `claude/ws-b-background` (from `main` 4b43c02). **Design:** `docs/adr/ADR-0009-companion-background-link.md`
  (PROPOSED; decisions unchanged, notes added), ADR-0008 decision 7, `packages/protocol/LINK.md` 5.1 (rewritten).
  **Rules:** `docs/workstreams/README.md` and the owner's rules of 2026-12-05 (repeated in section 6).
- **Status words** (nothing here is DEVICE_VERIFIED; WS-B has no Mac and no phones, D15):
  - Liveness in `LinkDriver` (Kotlin `:protocol`, Swift `SimCompanionProtocol`): **IMPLEMENTED, AUTOMATED_TEST_VERIFIED
    on the host** (12 new/rewritten scenario tests per language, same names; mutation entries KB1–KB7, SB1–SB7, PB1).
  - `synthetic_event` EV1 body (field 32, debug only), constants `link.liveness`: **IMPLEMENTED, AUTOMATED_TEST_VERIFIED
    on the host** (vectors regenerated, catalogue vectors, differential test).
  - Android gateway `BootReceiver` and the debug synthetic-event action: **IMPLEMENTED, BUILD_VERIFIED** (development
    debug and release APKs built by `check-lab-isolation.sh`; `:app` unit tests incl. Robolectric). Never run on a phone.
  - iPhone App code (`CompanionLinkService`, `SharedCentral`, transports, model, notifier, project.yml): **IMPLEMENTED;
    compiled by the branch CI's simulator build only** (App code needs Xcode; see section 3 for the CI result). Never run.
  - `scripts/mac/lk1-background-run.sh` / `lk1-background-report.py`: **written, not run**; the report was checked
    against synthetic log lines only (`--self-test`); the run script only for syntax (`zsh -n`) and its usage/BLOCKED
    exits.

## 1. What was built

| Piece | Where | Notes |
|---|---|---|
| No idle-silence rule | `LinkDriver.kt` / `LinkDriver.swift` | The 5 s automatic Heartbeat and the 15 s "no record → QualityDropped" rule are gone. Nothing arriving is never a failure; a suspended iPhone app keeps its session. Received Heartbeats are still consumed (a side may send one with `send`). |
| Bounded probes | same | `probe()` and `sendAcknowledged(channel, fill)` (envelope, then a probe Ping). Each probe's Pong is due within `link.liveness.probe_reply_ms` (10 000). A miss while READY → `QualityDropped` (DEGRADED) + one more probe; grace `degraded_grace` (20 s) → RECONNECTING. A Pong answers its probe and every earlier one (ordered records). Probe Pongs, also late ones (16 expired ids remembered), never reach the app. Handshake timeouts and command deadlines unchanged. |
| Suspended time is not failure | same | A timer that runs more than `check_interval_ms` (5 000) late = this process was paused: a probe deadline gives every outstanding probe a new window; the DEGRADED grace and the DISCOVERING timeout wait again (DEGRADED sends a new probe); a reconnect attempt's timeout lets the attempt go on (attempts are not used up by suspension). Handshake phases are not extended. |
| Session renewal timer | same | Own timer at `max_session_age_ms`, then every `check_interval_ms` while deferred (was: the 5 s liveness tick). The iPhone's `renewNow` also requires the app in front. |
| Constants | `constants.json` `link.liveness {probe_reply_ms, check_interval_ms}` replaces `link.heartbeat {interval_ms, silence_ms}`; `LinkPolicy.PROBE_REPLY_MS/CHECK_INTERVAL_MS`, `probeReplyMs/checkIntervalMs`; parity tests `ConstantsTest`, `LinkFramingTests` | `$comment` explains the change and the evidence (EV-B04-LIFE-1). |
| Debug synthetic event | `envelope.proto` `SyntheticEvent { uint32 seq = 1; uint64 sent_session_ms = 2; }`, `synthetic_event = 32` (diagnostics range 30–39), G→C, control, minor ≥ 1, rule `seq ≥ 1`; `constants.json` catalogue, `catalogue_reference.py`, `gen_catalogue_vectors.py`, both `CatalogueValidator`s, generated semantics, Swift protobuf code; MESSAGES.md §2/§4/§10a, ENVELOPE.md §5 | Debug builds only send or act on it; a release iPhone build ignores the body. |
| Gateway debug action | `SyntheticEventSender` (pure, tested), `GatewayLinkSession.sendSyntheticEvents`, `LinkTestController.sendSyntheticEvents`, `MainActivity` extra `sc_synthetic_event` | `adb shell am start --activity-single-top -n com.example.simcompanion.gateway.dev/com.example.simcompanion.gateway.MainActivity --ei sc_synthetic_event N`: N events, 2 s apart, each `sendAcknowledged`; logs `SYNTH sent seq=… t=<elapsedRealtime ms> session_ms=…` (SCLinkTest). Refused in release builds, without an authenticated READY session, or N outside 1..100 (`SYNTH refused: …`). |
| Gateway after a reboot | `gateway/link/BootReceiver.kt`; development flavor manifest: `RECEIVE_BOOT_COMPLETED`, receiver `exported="false"`, `directBootAware="false"` | Starts `LinkTestService` (connectedDevice) in SESSION mode only when `GatewayPairing.hasStoredTrust` and BLUETOOTH_ADVERTISE/CONNECT are granted. Logs `start: after boot, pairing stored and Bluetooth permissions granted: …` or `start: after boot skipped: no pairing stored` / `… Bluetooth permissions not granted`. Keystore and trust storage untouched; nothing in device-protected storage. The lab flavor (WS-M's manifest) gets no receiver. |
| iOS background mode | `apps/ios/project.yml` `UIBackgroundModes: [audio, bluetooth-central]`; `scripts/build-ios.sh` expects exactly `audio bluetooth-central` | |
| One link service per process | `App/SimCompanion/Link/CompanionLinkService.swift` + `AppDelegate` (`@UIApplicationDelegateAdaptor` in `SimCompanionApp`) | Created at `didFinishLaunching`, also on a background relaunch; owns `SharedCentral` and the one `LinkSessionModel`; starts the session at launch (plain launch, `-sc_link_mode session`, or a pairing argument). `LinkSessionView` only observes `CompanionLinkService.shared.session` (no `@State` model, no autostart). Debug builds only, like the LK1 session; a release build creates no manager. Logs `LK1 process start: app=front|background protected_data=yes|no`. |
| Shared central + restoration | `Link/SharedCentral.swift`; `BLECentralTransport(central:)`, `CentralLinkPort(central:)`, `LinkTestModel` | One `CBCentralManager` with `CBCentralManagerOptionRestoreIdentifierKey = "com.example.simcompanion.companion.central"`, created at launch when Bluetooth is already allowed (no prompt at launch), else at the first session start. Delegate routing: discovery → the scanning transport; connect/fail/disconnect → the peripheral's owner; state → all registered transports. `willRestoreState`: restored peripherals adopted (delegate set); connected ones are disconnected once Bluetooth is on and then offered to the next transport, which connects to them again (pending connect) while its service-filtered scan runs (whichever answers first wins); every connection discovers services/characteristics and subscribes again; a restored scan continues only when a session runs (`sessionWillRun`), else it is stopped. Logs `LK1 BLE state restored by iOS: n peripheral(s), k connected, scan=yes|no` and what was done. |
| Background rules in the model | `LinkSessionModel.swift` | Dev RTT Pings only while in front (stopped on `didEnterBackground`, restarted on `willEnterForeground` when READY); renewal only in front; the stored pairing's session never gives up looking for its gateway (the 10-round limit stays for other sessions); `LK1 app front|background state=…` lines. |
| Before the first unlock | same | If the stored pairing exists but cannot be read (InstallCheck deferred / Keychain unavailable), `trustUnreadable`: no session, no unauthenticated fallback, no new pairing, nothing deleted; `start()` is deferred until `UIApplication.protectedDataDidBecomeAvailableNotification`, then the pairing is read again and the session starts. Keychain class (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`), the install check and the deletion after a reinstall are unchanged. |
| Synthetic event on the iPhone | `LinkSessionModel.syntheticEvent`, `Link/SyntheticEventNotifier.swift`, a dev-screen button "Allow test-event notifications (debug)" | Debug builds: `LK1 SYNTH recv seq=… state=… authenticated=… app=front|background|locked-protected-data gw_session_ms=…`, then a local notification "Test event N" ("Debug link test (not a message or a call)", own thread) if authorized; `LK1 SYNTH notification posted seq=… ok=…` or `… not posted seq=…: authorization=…`. Authorization is requested only from the button. |
| LT1 gating | `SimCompanionApp.swift`, `LinkSessionView.labToolsEnabled` | The LT1 tab (and its start/soak buttons) exists only with `-sc_link_mode lt1soak` or `-sc_lab_tools YES`; a plain launch shows the session tab and diagnostics only. |
| Device-run tooling | `scripts/mac/lk1-background-run.sh`, `scripts/mac/lk1-background-report.py` | States B1 app background (screen on), B2 locked, B3 gateway out of range/back, B4 iPhone Bluetooth off/on, B5 force quit (expected: no relaunch), B6 iPhone restart, B7 gateway restart. Guided: the owner does every iPhone action and confirms with Enter; the script never locks a screen nor sends anything to the iPhone; it triggers one synthetic event over adb after each silence (default 60/300/900 s, `--silences`), asks whether the notification showed, and reboots only the gateway in B7. The report gives per state: BLE phases, central connects, authenticated READYs (each a new session/epoch), RECONNECT handshakes, process starts, boot starts, each event's send/receipt/app place/notification/owner's answer and the send→receive delay (cross-device log clocks). Checks: no unauthenticated session, events only over authenticated sessions, no event received twice. |

### Audio review (ADR-0009 decision 5a)

Read `Audio/CallAudioSession.swift`, `Audio/CallAudioEngine.swift`, `Audio/MediaCallAudio.swift`,
`Calls/CallController.swift` (the CallKit hooks) and searched the App and package sources for `AVAudioSession`,
`setActive`, `AVAudioEngine`, `AVAudioPlayer`, `AVPlayer`, `AudioServices`. Finding: the app never activates or
deactivates an audio session itself (no `setActive` anywhere); the category (`playAndRecord`/`voiceChat`) is set only
in `prepareCallAudio()`, which `CallController` calls before fulfilling `CXStartCallAction`/`CXAnswerCallAction`; the
`AVAudioEngine` is created and started only by `MediaCallAudio.startEngine()`, which `MediaCallCoordinator` triggers only
when a CallKit call is up, the MEDIA channel is bound and CallKit has called `provider(_:didActivate:)`; it stops on
`didDeactivate`, at the call's end or when the channel closes. Nothing plays audio outside a call; no player, no
silent audio. The `audio` mode is therefore used only for its documented purpose. WS-B changed none of these files.

## 2. Commands run and their real results (2026-12-05, Linux cloud container, no device, no Mac)

| # | Command | Result |
|---|---|---|
| 1 | Swift 6.3.3 (download.swift.org, sha256 `da8272a5…c6cd19` checked) into `/root/swift-6.3.3`; Android commandlinetools + `sdkmanager "platforms;android-37.2" "build-tools;36.0.0" "platform-tools"` into `/root/android-sdk`; `apps/android/local.properties` (ignored by git) | installed; `Swift version 6.3.3 (swift-6.3.3-RELEASE)`; `android-37.2` |
| 2 | `scripts/generate-vectors.sh`, `scripts/generate-swift-proto.sh` | catalogue 231 cases (2 new), semantics 24 bodies; `envelope.pb.swift` regenerated (protoc 36.2) |
| 3 | `./gradlew :protocol:test :core:test` | pass (Maven Central answered 429 twice before; retried) |
| 4 | `swift test` (apps/ios) | `Test run with 339 tests in 41 suites passed` |
| 5 | `scripts/test-protocol.sh` | exit 0; vector freshness, Kotlin, Swift 339 tests, `differential: 4041 checks, 0 failures; byte-identical encodings across producers (informational): 334/334` |
| 6 | `scripts/generate-vectors.sh --check`; `scripts/generate-swift-proto.sh --check` | exit 0; `OK: Swift generated code is up to date` |
| 7 | `./gradlew :app:testDevelopmentDebugUnitTest` | exit 0; 193 tests, 0 failures (BootReceiverTest 4, SyntheticEventSenderTest 7) |
| 8 | `scripts/check-lab-isolation.sh` | `LAB ISOLATION: OK (no lab/helper/app_process/hidden-API symbols in: developmentDebug developmentRelease)` |
| 9 | `python3 -I scripts/mac/lk1-background-report.py --self-test` | `self-test: OK (3 states, 3 triggers, synthetic lines only)` |
| 10 | `zsh -n scripts/mac/lk1-background-run.sh`; `--list`; `--states B9` (rc 2); `--states B1` without capture (rc 3, BLOCKED) | as expected |
| 11 | Mutation targets of KB1–KB7, SB1–SB7, PB1 each found exactly once (bash, the script's own array) | 15/15 |
| 12 | `scripts/mutation-smoke.sh` from a clean clone of the branch | see section 3 |

## 3. Results

- Host: every suite above green. The driver tests (both languages): `anIdleSessionStaysReadyForTenMinutesWithoutRecords`,
  `anUnansweredProbeDegradesThenReconnects`, `anAcknowledgedEventThatIsAnsweredStaysReady`,
  `anAcknowledgedEventThatIsNotAnsweredDegrades`, `anAcknowledgedEventIsNotSentBeforeReady`,
  `aStalledLinkRecoversWithoutReconnecting`, `aLateTimerAfterASuspensionDoesNotDegrade`,
  `aLateProbeDeadlineStillCatchesADeadPeer`, `aLateGraceTimerAfterASuspensionWaitsForThePeer`,
  `aLateReconnectAttemptTimerDoesNotUseUpTheAttempts`, `aRecordOfAnOlderConnectionIsDroppedAfterAReconnect`,
  `aNewConnectionAlwaysRunsANewHandshake`; the renewal tests pass unchanged on the new renewal timer.
- `aNewConnectionAlwaysRunsANewHandshake` first failed in Swift with a 2 s wait: in the simulated world the gateway's
  own backoff had not started when the companion's attempt connected, so the gateway refused that connection and the
  companion waited for its NEGOTIATE timeout. This is the existing behaviour of a peripheral in RECONNECTING (not
  changed here); the test now waits 30 s per loss and checks that every READY came from its own handshake.
- CI (GitHub Actions run 47502717533, commit a53e3f5): **host tests success, Android debug build/unit tests/lint
  success, iOS xcframework + Swift tests on macOS + simulator build success** — the iPhone App code of this branch
  compiles. (Run 47501866650 for 8ea5db7: host tests failed on a Maven Central download of
  `kotlinx-serialization-json` pom, not on code; the run was then cancelled by the next push.)
- Mutation smoke from a clean clone: baseline pass on kotlin, swift, vector, app and media suites; result in the
  coordinator summary (the run takes over an hour).

## 4. Not run / not verified, and why

- No device step: nothing installed or run on a phone (D15). Every iOS background claim of ADR-0009 (that a
  `bluetooth-central` app gets the disconnect, the Ping and the synthetic event while suspended or locked, the
  restoration paths, the relaunch rules) is **UNKNOWN until `lk1-background-run.sh` runs with the owner**.
- iOS App code was not compiled here (no Xcode). Restoration (`willRestoreState`) cannot be exercised by any host test.
- **AccessorySetupKit: not done** (ADR-0009 "Not decided here"). TN3115 (rev. 2025-09-15) note 5: "Starting in iOS 26
  and iPadOS 26, only apps that use AccessorySetupKit to setup Bluetooth accessories will be relaunched" (rows: force
  quit, Control Center Bluetooth toggle, Airplane Mode, restart). The test iPhone runs iOS 27, so B4 (Control Center
  variant), B6 and any relaunch after the process ended may not relaunch this app; B6 is an observation.
- Force quit (B5): by TN3115 the app is not relaunched for Bluetooth; nothing in this branch tries to change that.
- The gateway's BootReceiver was not run (needs a phone reboot with the owner, B7). Android 15's BOOT_COMPLETED
  foreground-service rules allow `connectedDevice`; not checked on the SM-A185N's Android version.

## 5. Open points for the coordinator

1. Merge note: `constants.json`, `envelope.proto`, MESSAGES.md and the catalogue generator are WS-P's files; WS-B
   changed them only for `link.liveness` and `synthetic_event` (field 32). Mutation ids use the new prefixes KB/SB/PB to
   avoid collisions with other branches.
2. `LINK.md` 5.1's old heartbeat text is kept as one historical sentence; TEST_RESULTS #82/#87/#88 remain the
   evidence for the GATT guards and the late-timer rule.
3. The iPhone's `commandTick` (1 s, the command client's deadlines) still runs while READY; it does not keep the app
   alive (iOS suspends it) and only paces deadlines while the process runs. Stop it in the background if the device run
   shows any cost.
4. After the device run: ADR-0009 status, capability rows IOS_LOCKED_DELIVERY / IOS_SUSPENDED_DELIVERY (synthetic event
   only), STATE/BACKLOG/TEST_RESULTS (coordinator's files; not edited here).

## 6. Owner's rules (2026-12-05) and where each is kept

| Rule | Kept by |
|---|---|
| Idle silence is not a definite failure; no permanent 5 s ping as a condition | driver: no silence rule, no automatic heartbeat; iPhone dev Pings only in front |
| Handshake and real requests keep bounded timeouts | handshake timeouts unchanged; probes `probe_reply_ms`; commands unchanged |
| Foreground/background notice authenticated and not relied on | none added; nothing depends on one |
| Epoch guard and re-authentication | unchanged; tests `aRecordOfAnOlderConnectionIsDroppedAfterAReconnect`, `aNewConnectionAlwaysRunsANewHandshake`; restored connections dropped and reconnected |
| Restored BLE link is never a crypto session | `SharedCentral`: restored connected peripherals disconnected; new connection → new RECONNECT |
| Keychain/Keystore protection unchanged; install check and deletion after reinstall unchanged | no change to `KeychainTrustStore`, `InstallCheck`, `KeystoreStorage`, `GatewayPairing` |
| No `audio` mode / silent audio / unrelated feature for Bluetooth | section 1 audio review; `bluetooth-central` only |
| No polling or timers to stay alive in the background | none added; timers only pace work while the process runs and never count suspended time |
| No keys or private data in device-protected storage on Android | BootReceiver not direct-boot aware; trust stays in `noBackupFilesDir` (credential-encrypted) |
