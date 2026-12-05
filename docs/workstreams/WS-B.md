# WS-B — The companion's link in the background and on the lock screen; the gateway after a reboot (ADR-0009)

- **Branch:** `claude/ws-b-background` (from `main` 4b43c02; `main` e0e5c42 merged in for the corrected ADR-0009 text). **Design:** `docs/adr/ADR-0009-companion-background-link.md`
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
    compiled by the branch CI's simulator build** (App code needs Xcode; see section 3 for the CI result). Corrected
    2026-12-05 (coordinator): as merged (a8d9bec) it was built on the Mac (TR #172) and run on the phones with the owner
    (TR #173, synthetic events, PARTIAL).
  - `scripts/mac/lk1-background-run.sh` / `lk1-background-report.py`: the a8d9bec versions were run with the owner (TR
    #173; the report's output matched the Mac's, TR #174). The additions merged in f27d2d1 (B11–B13, the event after each
    restore, timed restarts, repeated states, capture restarts; TR #179) are **written, not run**; the report was checked
    against synthetic log lines (`--self-test`) and the run 20261205-125741 excerpts in `evidence/EV-B04-BG-1/`; the run
    script for syntax (`zsh -n`), its usage/BLOCKED exits and, for the B9/B13 prompts, driven through a pty with an adb
    stub; `capture-lt1.sh`'s iPhone relay restarts in a host simulation with a relay stub. Never on the Mac or a phone.

## 1. What was built

| Piece | Where | Notes |
|---|---|---|
| No idle-silence rule | `LinkDriver.kt` / `LinkDriver.swift` | The 5 s automatic Heartbeat and the 15 s "no record → QualityDropped" rule are gone. Nothing arriving is never a failure; a suspended iPhone app keeps its session. Received Heartbeats are still consumed (a side may send one with `send`). |
| Bounded probes | same | `probe()` and `sendAcknowledged(channel, fill)` (envelope, then a probe Ping). Each probe's Pong is due within `link.liveness.probe_reply_ms` (10 000). A miss while READY → `QualityDropped` (DEGRADED) + one more probe; grace `degraded_grace` (20 s) → RECONNECTING. A Pong answers its probe and every earlier one (ordered records). Probe Pongs, also late ones (16 expired ids remembered), never reach the app. Handshake timeouts and command deadlines unchanged. |
| Suspended time is not failure | same | A timer that runs more than `check_interval_ms` (5 000) late = this process was paused: a probe deadline gives every outstanding probe a new window; the DEGRADED grace and the DISCOVERING timeout wait again (DEGRADED sends a new probe); a reconnect attempt's timeout lets the attempt go on (attempts are not used up by suspension). Handshake phases are not extended. |
| Session renewal timer | same | Own timer at `max_session_age_ms`, then every `check_interval_ms` while deferred (was: the 5 s liveness tick). The iPhone's `renewNow` also requires the app in front. |
| Constants | `constants.json` `link.liveness {probe_reply_ms, check_interval_ms}` replaces `link.heartbeat {interval_ms, silence_ms}`; `LinkPolicy.PROBE_REPLY_MS/CHECK_INTERVAL_MS`, `probeReplyMs/checkIntervalMs`; parity tests `ConstantsTest`, `LinkFramingTests` | `$comment` explains the change and the evidence (EV-B04-LIFE-1). |
| Debug synthetic event | `envelope.proto` `SyntheticEvent { uint32 seq = 1; uint64 sent_session_ms = 2; }`, `synthetic_event = 32` (diagnostics range 30–39), G→C, control, minor ≥ 1, rule `seq ≥ 1`; `constants.json` catalogue, `catalogue_reference.py`, `gen_catalogue_vectors.py`, both `CatalogueValidator`s, generated semantics, Swift protobuf code; MESSAGES.md §2/§4/§10a, ENVELOPE.md §5 | Debug builds only send or act on it; a release iPhone build ignores the body. |
| Gateway debug action | `SyntheticEventSender` (pure, tested), `GatewayLinkSession.sendSyntheticEvents`, `LinkTestController.sendSyntheticEvents`, `MainActivity` extra `sc_synthetic_event` | `adb shell am start --activity-single-top -n com.example.simcompanion.gateway.dev/com.example.simcompanion.gateway.MainActivity --ei sc_synthetic_event N`: N events, 2 s apart, each `sendAcknowledged`; logs `SYNTH queued seq=… t=<elapsedRealtime ms> session_ms=…` once the link took the record (was `SYNTH sent` before device run 20261205-125741), then `SYNTH acked seq=… after_ms=…` or `SYNTH not acknowledged seq=…: no Pong by the probe deadline (after_ms=…)|session ended before the Pong` (SCLinkTest; `after_ms` is the time since that event was queued: the oldest probe's deadline expires every waiting probe, so a later event of a series can show less than 10000; the first form `no Pong within 10000 ms` is still read by `lk1-background-report.py`). Refused in release builds, without an authenticated READY session, or N outside 1..100 (`SYNTH refused: …`). |
| Gateway after a reboot | `gateway/link/BootReceiver.kt`; development flavor manifest: `RECEIVE_BOOT_COMPLETED`, receiver `exported="false"`, `directBootAware="false"` | Starts `LinkTestService` (connectedDevice) in SESSION mode only when `GatewayPairing.hasStoredTrust` and BLUETOOTH_ADVERTISE/CONNECT are granted. Logs `start: after boot, pairing stored and Bluetooth permissions granted: …` or `start: after boot skipped: no pairing stored` / `… Bluetooth permissions not granted`. Keystore and trust storage untouched; nothing in device-protected storage. The lab flavor (WS-M's manifest) gets no receiver. |
| iOS background mode | `apps/ios/project.yml` `UIBackgroundModes: [audio, bluetooth-central]`; `scripts/build-ios.sh` expects exactly `audio bluetooth-central` | |
| One link service per process | `App/SimCompanion/Link/CompanionLinkService.swift` + `AppDelegate` (`@UIApplicationDelegateAdaptor` in `SimCompanionApp`) | Created at `didFinishLaunching`, also on a background relaunch; owns `SharedCentral` and the one `LinkSessionModel`; starts the session at launch (plain launch, `-sc_link_mode session`, or a pairing argument). `LinkSessionView` only observes `CompanionLinkService.shared.session` (no `@State` model, no autostart). Debug builds only, like the LK1 session; a release build creates no manager. Logs `LK1 process start: app=front|background protected_data=yes|no`. |
| Shared central + restoration | `Link/SharedCentral.swift`; `BLECentralTransport(central:)`, `CentralLinkPort(central:)`, `LinkTestModel` | One `CBCentralManager` with `CBCentralManagerOptionRestoreIdentifierKey = "com.example.simcompanion.companion.central"`, created at launch when Bluetooth is already allowed (no prompt at launch), else at the first session start. Delegate routing: discovery → the scanning transport; connect/fail/disconnect → the peripheral's owner; state → all registered transports. `willRestoreState`: restored peripherals adopted (delegate set); connected ones are disconnected once Bluetooth is on and then offered to the next transport, which connects to them again (pending connect) while its service-filtered scan runs (whichever answers first wins); every connection discovers services/characteristics and subscribes again; a restored scan continues only when a session runs (`sessionWillRun`), else it is stopped. Logs `LK1 BLE state restored by iOS: n peripheral(s), k connected, scan=yes|no` and what was done. Branch ws-g/ios-connect-pending (host-tested only, App code not compiled here, never run on a phone): `startScan` stops a running scan first (iOS reports a peripheral once per scan), `cancel` cancels only the caller's own connect, `connect` can carry `CBConnectPeripheralOptionStartDelayKey` (the driver's pacing; LINK.md 5.1 "Pending work"), a connect that replaces a pending one keeps the rest of its start delay, a transport the port replaced is retired at once (it neither scans nor connects, so it cannot take the scan at a power-on), and a disconnect before link up ends that transport's scan. Review round 4 (same branch, stand-in only): each connect the transport issues once asked is reported to the driver (`connectStarted`, with its start delay), so the 30 s refresh window counts from the real connect; a `didConnect` with no owner and no restored entry is cancelled at once (`BLE connection with no owner dropped`: the gateway serves one central and stops advertising while connected); a transport's teardown clears the peripheral's delegate only if it is still its own; a peripheral a transport connects to leaves the restored list. The change helps B9 only if (i) a pending connect completes when it has no deadline, (ii) the gateway's advertising address changes, or (iii) the app runs when the 30 s refresh is due (LINK.md 5.1); each is UNKNOWN until the B9/B13 re-run. |
| Background rules in the model | `LinkSessionModel.swift` (note: `start()` still sets `isIdleTimerDisabled = true`, debug builds, as before; iOS Auto-Lock therefore does not lock the iPhone while the app is in front with a session: in the device run every "locked" state comes from the owner pressing the side button, never from Auto-Lock) | Dev RTT Pings only while in front (stopped on `didEnterBackground`, restarted on `willEnterForeground` when READY); renewal only in front; the stored pairing's session never gives up looking for its gateway (the 10-round limit stays for other sessions); `LK1 app front|background state=…` lines. Branch ws-g/ios-connect-pending (not compiled here): when the scene becomes active (where DIAG1 logs app-active) and nothing marked the app in front, it counts as coming to the front (`LK1 app front state=… (became active)`, re-issues a pending connect): EV-B04-BG-1 B9 logged DIAG1 at the owner's opening but no `LK1 app front`; whether `willEnterForeground` comes for a process iOS launched in the background is UNKNOWN. |
| Before the first unlock | same | Logged distinctly: `LK1 stored pairing not readable before the first unlock (protected data unavailable): waiting …` versus `LK1 stored pairing unreadable with protected data available: not started; nothing deleted` (no notification will fix the second). If the stored pairing exists but cannot be read (InstallCheck deferred / Keychain unavailable), `trustUnreadable`: no session, no unauthenticated fallback, no new pairing, nothing deleted; `start()` is deferred until `UIApplication.protectedDataDidBecomeAvailableNotification`, then the pairing is read again and the session starts. Keychain class (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`), the install check and the deletion after a reinstall are unchanged. |
| Synthetic event on the iPhone | `LinkSessionModel.syntheticEvent`, `Link/SyntheticEventNotifier.swift`, a dev-screen button "Allow test-event notifications (debug)" | Debug builds: `LK1 SYNTH recv seq=… state=… authenticated=… app=front|background|locked-protected-data gw_session_ms=…`, then a local notification "Test event N" ("Debug link test (not a message or a call)", own thread) if authorized; `LK1 SYNTH notification posted seq=… ok=…` or `… not posted seq=…: authorization=…`. Authorization is requested only from the button. |
| LT1 gating | `SimCompanionApp.swift`, `LinkSessionView.labToolsEnabled` | The LT1 tab (and its start/soak buttons) exists only with `-sc_link_mode lt1soak` or `-sc_lab_tools YES`; a plain launch shows the session tab and diagnostics only. |
| Device-run tooling | `scripts/mac/lk1-background-run.sh`, `scripts/mac/lk1-background-report.py` | One action per state: B0 baseline (app on screen), B1 app background (screen on), B2 locked, B3 gateway carried out of range and back, B4 gateway Bluetooth off/on (its quick settings), B5 iPhone Bluetooth off/on in Settings (TN3115 "No (note 2)" for a terminated app; an app in memory gets the power-on update), B6 iPhone Bluetooth off/on in Control Center (TN3115 "Yes (note 5)", to be measured for a non-ASK app), B7 process ended from the debug button (TN3115 "App crashed: Yes"), B8 force quit (TN3115 "No (note 5)"), B9 iPhone restart (TN3115 "Yes (note 4)": relaunch after the first unlock), B10 gateway restart (the owner must not open the gateway app). Guided: the owner does every iPhone action and confirms with Enter; the script never locks a screen nor sends anything to the iPhone; it triggers one synthetic event over adb after each silence (default 60/300/900 s, `--silences`), asks whether the notification showed, and reboots only the gateway in B10 (recording `sys.boot_completed` with the gateway's clock). The trigger brings the gateway's activity to the front, so this run does not measure the gateway's own background behaviour (lifecycle run S1/S2 did). The report gives per state: BLE phases, central connects, authenticated READYs (each a new session/epoch), RECONNECT handshakes, process starts, boot starts, each event's send/receipt/app place/notification/owner's answer, the raw send→receive delay (two device clocks; the clock basis is printed) and the delay minus the B0 median; for B10 the "start: after boot" time, the first authenticated READY, whether it came before the first trigger reached the gateway, and boot_completed→READY. Checks: no unauthenticated session, events only over authenticated sessions, no event received twice (key: iPhone session number + `gw_session_ms`). "App ended by the system (memory)" is not a state: it stays NOT RUN unless it happens on its own. **Extended after device run 20261205-125741** (findings F1, F5, F6; host-checked only, never run on the Mac or a phone): B11 gateway Bluetooth off/on with no iPhone connected (the iPhone app's session Stop/Start with the app on screen, its Bluetooth untouched), B12 the gateway app's Stop while its Bluetooth is off, Bluetooth on, then "Start LK1 session" (B4, B11 and B12 use one 60 s silence; B4 and B11 keep the gateway's Bluetooth off from the SETUP step to the RESTORE step, so they differ only by whether a central was connected at off; the B11/B12 texts warn off the Unpair button below Stop and Start on each phone); B9 and B13 (iPhone restart with the gateway out of range until after the first unlock) with a timed first unlock (Enter at the lock screen after the boot, 120 s counted, Enter at the one first unlock; B13 then asks for the gateway back, logged as its arrival next to the iPhone); one more trigger after every RESTORE step with its own question (`--no-restore-trigger` turns it off); a `Bn setup` line before each SETUP step and a `Bn restore step shown` line before each RESTORE step; `--states B9,B9,B9` runs a state again; "s" at a step inside a state (FIRST UNLOCK, GATEWAY BACK, B10's gateway unlock) ends the state without logging the step; input typed before a prompt shows is thrown away. Default order B0 B1 B2 B3 B4 B11 B12 B5 B6 B7 B8 B9 B13 B10. The report keys repeated states `B9`, `B9#2`, …; gives `after_restore_event` apart from the silence events, `during_setup` and `capture_notes`; the iPhone's state transitions with their reasons; `ended_by_the_owner`; for B4/B11/B12 the gateway's adapter lines with their times (`adapter off: link lost, GATT server closed (central=yes|no)`, `adapter on: GATT server opened again[ (attempt N of 4)]`, `adapter on: GATT server not opened (…)`, `advertising not started: …`), whether it advertised after the reopen, the reopen → advertising and reopen → first READY times, and whether the gateway was READY again before the restore trigger's line (reported); for B12 the check `stopped_gateway_stays_down` (the stopped gateway neither reopened, advertised, accepted a central nor reached READY before its next start; exit 1 if it did); for B9/B13 lock screen → first unlock → first process start, first authenticated READY (with the app's place, DIAG1's app-active line counting as front) and first event, whether the READY and the first event came before the RESTORE step (where the owner opens the app: iOS's relaunch or the owner's opening, F5; the READY's answer, `ready_before_restore_step`, is the B9/B13 pass signal, also false when the step was shown and no READY came, summarised as `iphone_restart_pass`, reported and not an exit-code check), every `CONNECTING -> … on timeout` after the restart (a diagnostic since the merge into ws-g/ios-connect-pending, with `link_up_before_it`: in run 20261205-125741 the timeout ended nothing, the connect stayed pending), the iPhone central's `first_found`, `connects` (start delay, outcome: link up, failed, refreshed or replaced), `refreshes` and `first_link_up` (LINK.md 5.1 "Pending work" lines; older logs give their CONNECTING and link-up phases), and for B13 the gateway's own first central after the first unlock (the reconnect; the gateway-back time is the arrival). Review round 4 (branch ws-g/ios-connect-pending): the restart's lines from the owner's lock-screen step on (the owner gets the app READY before the run, never at SETUP); `ready_before_restore_step` also null when the app left the front (`LK1 app background`) before the READY, when an iPhone relay gap after the first unlock may hide a front line (the restart gap's tail, back at most 10 s after the first unlock, excepted), or when the first iPhone READY came after the step but the gateway's READY or SYNTH lines or an authenticated event show a session before it; true read through the restart gap (stated in the reason) when the gateway's READY lies in it and an authenticated background event follows before the step; `scans` (BLE SCANNING → first FOUND or CONNECTING) and `gateway_advertising`; B9 passes only with three true B9 occurrences and a true B13, any false fails, a null is repeated (LINK.md 5.1). `capture-lt1.sh` stops the gateway's logcat while the gateway is off adb and starts a new one when it is back (after a reboot, seen by its /proc/uptime going backwards, the whole new buffer), restarts a stream that falls behind the gateway's own newest line (checked with `adb shell logcat -d`, which never waits for a device), restarts an ended iPhone relay after 2 s and a new relay that prints nothing in its first 4 s (an iPhone not yet unlocked since its boot, which leaves the relay alive and silent) 1 s later, so at most about 6 s after the first unlock are lost (host simulation with stubs: about 2 s), with one status note when it goes down and one when it delivers again. |
| Debug process end | `CommandDevView` (`#if DEBUG`, the development command-test area): "End the process (debug: stands for TN3115 'App crashed')" | Logs `LK1 process ended by the debug button …`, then `kill(getpid(), SIGKILL)`. Only when a person taps it; never in release; never automatic. Used by B7 and reported as a debug-button process end, not a system termination. |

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
| 10 | `zsh -n scripts/mac/lk1-background-run.sh`; `--list`; unknown state (rc 2); a state without capture (rc 3, BLOCKED) | as expected (re-run after the review changes: `zsh -n` OK) |
| 9b | after the coordinator's review: `python3 -I scripts/mac/lk1-background-report.py --self-test` | `self-test: OK (B0 baseline, B1-B3, B10 boot ordering, duplicate key, unauthenticated cases; synthetic lines only)` |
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
- CI run 47504841114 (commit 401f19c, after the merge of main and the review changes): all three jobs success, iOS simulator build included.
- CI (GitHub Actions run 47502717533, commit a53e3f5): **host tests success, Android debug build/unit tests/lint
  success, iOS xcframework + Swift tests on macOS + simulator build success** — the iPhone App code of this branch
  compiles. (Run 47501866650 for 8ea5db7: host tests failed on a Maven Central download of
  `kotlinx-serialization-json` pom, not on code; the run was then cancelled by the next push.)
- Mutation smoke from a clean clone of 76c24ad (`ANDROID_HOME` set, so the app/media entries ran): baseline pass on
  kotlin, swift, vector, app and media suites; 131 mutations caught, **all 15 new WS-B entries (KB1–KB7, SB1–SB7, PB1)
  caught**; `main working tree unchanged: true`; exit 1 because **K27/S30 were no longer caught**. Cause: the renewal
  check now runs on its own timer armed for `max_session_age_ms`, so the age guard inside `renewIfDue` had become a
  second, redundant check (removing it changed nothing). Fix: the guard is removed (the timer is the one age check) and
  K27/S30 now mutate the timer's arming delay to 0. Checked by hand in a copy of the tree: Kotlin `:protocol:test
  --tests '*LinkDriverTest*'` exit 1 with K27 applied; Swift `anIdleSessionIsRenewedAfterItsMaximumAgeWithANewHandshake`
  fails with S30 applied (29 handshakes instead of 1). The unmutated suites pass (`test-protocol.sh` exit 0, Swift 339
  tests, differential 4041/0); every mutation target is found exactly once. A full mutation-smoke re-run after this fix
  was not done (it takes over an hour).

## 4. Not run / not verified, and why

- No device step: nothing installed or run on a phone (D15). Every iOS background claim of ADR-0009 (that a
  `bluetooth-central` app gets the disconnect, the Ping and the synthetic event while suspended or locked, the
  restoration paths, the relaunch rules) is **UNKNOWN until `lk1-background-run.sh` runs with the owner**.
- iOS App code was not compiled here (no Xcode). Restoration (`willRestoreState`) cannot be exercised by any host test.
- **AccessorySetupKit: not done** (ADR-0009 "Not decided here"; research record `docs/lab/ASK-1-accessorysetupkit-feasibility.md`
  on main). TN3115 note 5 ("Starting in iOS 26 and iPadOS 26, only apps that use AccessorySetupKit to setup Bluetooth
  accessories will be relaunched") is attached to "App Force Quit by the user: No" and "Control Center Bluetooth button
  toggled: Yes" (Airplane Mode only through note 3). "Device restarted: Yes (note 4)": relaunch after the first unlock,
  no ASK needed per the documentation. B6 (Control Center) measures what a non-ASK app gets on iOS 27; B9 is an
  observation of note 4.
- Force quit (B8): by TN3115 the app is not relaunched for Bluetooth; nothing in this branch tries to change that.
- Identifier churn (ADR-0009 note from main): a non-bonded peripheral's identifier can change. Nothing in this branch
  relies on a stored identifier: `SharedCentral` keeps only the CBPeripheral objects iOS hands back in
  `willRestoreState`, `takeRestoredPeripheral()` gives each one to one transport once, and that transport connects to it
  next to its own service-filtered scan, taking whichever gateway answers first; later attempts only scan.
- The gateway's BootReceiver was not run (needs a phone reboot with the owner, B10). Android 15's BOOT_COMPLETED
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
