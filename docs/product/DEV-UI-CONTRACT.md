# Development-UI contract (what the D17 preview must not change)

Status: **DOCUMENTED** (step U0, 2026-12-06, under D21). Read against `main` at 8b6b677 (line numbers below are from
that commit and drift; the quoted texts are what counts). The machine check that enforces this contract
(`tests/dev-ui-contract.json` and `scripts/check-dev-ui-contract.py`, run by `scripts/test-ui.sh`) is IMPLEMENTED in
step U1 (section 13).

## 1. The rule
In debug builds, everything that the following rely on stays reachable and unchanged:
- the device-run scripts (`scripts/mac/*.sh`, `scripts/mac/*.py`) and the SETUP / RESTORE / expectation texts they print;
- the owner notes (`docs/kb-fa/`), the lab procedures (`docs/lab/SIM-CONTROL-1.md`, `docs/lab/LAB-001-procedure.md`)
  and `tests/procedures/DIAG-001.md`;
- the evidence records (`evidence/`), which are never rewritten;
- the host tests and the mutation smoke (`scripts/mutation-smoke.sh`, 446 entries at f1e073d).

The product UI is entered only explicitly on the iPhone (the "Preview" tab or `-sc_ui product` without any script
argument) and is never opened by a script launch there; the iPhone's development screens stay the default on every plain,
script or background launch. On the Android gateway's development debug build the app's icon opens the shell since the
owner's handover (2026-12-08: "why is Android still in developer mode"): the launcher alias `shell.ShellLauncher` is that
variant's only LAUNCHER entry and MainActivity's LAUNCHER filter is removed there; every script still names MainActivity
explicitly (`am start -n`), so every script launch lands on the development screens, and the alias's long-press shortcut
and the shell's Settings > Developer row open them too.

## 2. Protected files
**Not edited and hashed (sha256) by the U1 check:**

| Platform | File | Why |
|---|---|---|
| iOS | `apps/ios/App/SimCompanion/Link/LinkSessionView.swift` | Start/Stop above the Pairing section; State row with READY; rejection note; unpair confirmation with "Keep pairing"; verbatim "Allow test-event notifications (debug)"; links Phone, Messages, "Command test (development)"; Log; the call-screen presenter |
| iOS | `apps/ios/App/SimCompanion/Link/LinkTestView.swift` | LT1 tab buttons Start, "Soak (40 runs)", Stop (lt1-soak-report.py) |
| iOS | `apps/ios/App/SimCompanion/Link/CommandDevView.swift` | "Refresh status", "Send SMS once", "Place call", X1, X2, the verbatim "End the process (debug: stands for TN3115 'App crashed')", the lowercase `String(describing:)` call buttons, "DTMF 1" |
| iOS | `apps/ios/App/SimCompanion/Link/PairingScannerView.swift` | the development scanner; its `QRCameraView` stays private (the shell wraps the internal `QRCameraController` in a new representable) |
| iOS | `apps/ios/App/SimCompanion/DiagnosticsView.swift`, `apps/ios/App/SimCompanion/Link/SyntheticEventNotifier.swift` | DIAG-001; "Test event %u", "Debug link test (not a message or a call)" |
| iOS | `apps/ios/App/SimCompanion/Calls/PhoneView.swift`, `Messages/MessagesView.swift`, `Calls/UssdSheet.swift`, `Calls/InCallView.swift` | development phone and messages screens; `CallScreenPresenter` (white on `Color.green`, about 2.0–2.2:1) stays on `LinkSessionView`, the development surface only; the shell presents the unchanged `InCallView` with its own `ShellCallPresenter` (D17-UI-PLAN section 5) |
| iOS | `apps/ios/App/SimCompanion/en.lproj/Localizable.strings`, `fa.lproj/Localizable.strings` | 207 keys each since the merge of main b4031c4 (177 at U0; main's D22 added 13, NF-2 and D27 17), in the same order; line-aligned up to main's NF-2 block, whose two Persian comments are one line longer each; every label the scripts quote, and NF-2's notice and D27 toggle texts (the NF-2 device test with the owner) |
| Android | `apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/MainActivity.kt` | KE11–KE19; tab 0 Diagnostics default, tab 1 "BLE link test"; once-per-launch extras; saved state keys `tab`, `secure_qr` |
| Android | `…/gateway/LaunchExtras.kt` | PG14–PG16 (debug-only extras) |
| Android | `…/gateway/ui/LinkTestScreen.kt` | `private const val PAIRING_ITEM = 3`; the button row; KE9, KE10 |
| Android | `…/gateway/ui/PairingCard.kt` | `QrImage` 280.dp, `FilterQuality.None`, `qrBitmap` ECC M margin 4, FLAG_SECURE unless `sc_pairing_allow_screenshot`, KeepScreenOn, "Pair an iPhone", Cancel, "Unpair the iPhone?" / "Keep pairing", `UnpairConfirmation` |
| Android | `…/gateway/link/LinkTestService.kt` | PG18, PG25, PG26, PG33; the notification tap uses `getLaunchIntentForPackage` |
| Android | `…/gateway/ui/DiagnosticsScreen.kt` | "Refresh" (DIAG-001, `uiautomator dump`) |
| Android | `…/gateway/telephony/ui/DialerActivity.kt`, `…/telephony/ui/InCallActivity.kt`, `apps/android/app/src/lab/java/com/example/simcompanion/gateway/lab/LabActivity.kt` (lab flavor) | SIM-CONTROL-1 dial pad ("Make it the default phone app", the permissions button); ROLE_DIALER UI; LAB-001 |
| Android | `apps/android/app/src/main/res/values/strings.xml`, `values-fa/strings.xml` | PG19, PG20, PG27, PG28; `app_name` "2Tell" (owner decision D36; "SIM Companion (dev)" before); every label the scripts quote |
| Android | `apps/android/app/src/main/AndroidManifest.xml`, `apps/android/app/src/development/AndroidManifest.xml` | `MainActivity` exported LAUNCHER, portrait; `LinkTestService` foreground service; BootReceiver |

**Not edited, covered by text anchors only** (not hashed, because other workstreams change them):
`LinkSessionModel.swift`, `CompanionLinkService.swift`, `CompanionPairing.swift`, `DiagnosticsLog.swift`,
`LinkTestModel.swift`, `SyntheticRunRecorder.swift` (BAT-1), `Sources/SimCompanionCommands/CommandClient.swift`,
`Sources/SimCompanionProtocol/LinkDriver.swift` on iOS; `LinkTestController.kt` and `pairing/GatewayPairing.kt` on
Android. The anchors are the log and refusal texts of section 8 that the reports and run texts parse (on both apps the
`LK1 pairing X -> Y`, `LK1 pairing state …` and `LK1 pairing window …` lines; `LK1 CMD status sims=…`; the start,
stop and refusal lines; `DIAG1 … trigger=app-active`; `LK1 app front`; the LT1 soak lines;
`LK1 pending connect refreshed (asked by the app)`; BAT-1's `LK1 HIST new prev=`) and the wiring that gives the pairing
and command lines their `LK1 ` prefix. Since the merge of main b4031c4 `CompanionLinkService.swift` also carries NF-2's
`NoticeSetup.register()` in `AppDelegate`, anchored before `processStarted()`: the notification delegate and the SMS
Reply category (D27) are set before the app finishes launching. `SharedCentral.swift` has no line a report parses; its
one anchor is the CoreBluetooth restore identifier (`com.example.simcompanion.companion.central`), which must stay the
same on every launch for the background relaunch of the B runs (ADR-0009 decision 3).

**The one existing app source or view file the preview edits** (under `apps/ios/App/` and `apps/ios/Sources/`; on
Android no existing source file is edited): `apps/ios/App/SimCompanion/SimCompanionApp.swift`. The existing build,
tooling and records files that later steps extend (Package.swift, project.yml, ci.yml, mutation-smoke.sh,
build-ios.sh, build.gradle.kts, THIRD_PARTY_NOTICES, docs/CI.md and the records) are listed with their steps in
`D17-UI-PLAN.md` section 2; those edits only add. The DEBUG content of `SimCompanionApp.swift`
becomes a switch on an in-memory `@State` surface. The development branch is today's `TabView` block verbatim (tags
0/1/2, labels `tab.linktest`, `tab.linksession`, `tab.diagnostics`, the `LinkSessionView.labToolsEnabled` condition,
the default `LinkSessionView.launchedForLt1Soak ? 0 : 1`) plus one appended tag 3. The single
`.onChange(of: scenePhase, initial: true)` that writes `DiagnosticsLog.write(…, trigger: "app-active")` and calls
`CompanionLinkService.shared.sceneBecameActive()` stays on the `WindowGroup` content, around both surfaces. Main's
NF-2 (merged at b4031c4) adds, on that same content and anchored in this order: `sceneEnteredBackground()` inside the
hook on `phase == .background`, and `.onReceive(… SmsNoticeTap.name) { _ in tab = 1 }`, which brings the session tab
for a tapped SMS, "Not sent" or "Not confirmed" notice (its conversation sheet, `ThreadTargetPresenter`, is mounted in
`LinkSessionView` only). The `#else DiagnosticsView()` release branch is unchanged. These are anchored, not hashed.
The anchors also pin where the hook sits: it is the first modifier on `content` in the body's only `WindowGroup`,
outside `#if DEBUG`, and the DIAG1 write comes before the `#if DEBUG` that holds only `sceneBecameActive()` (so release
builds keep the DIAG1 line). They forbid `.fullScreenCover`, `.sheet`, `.popover`, `.inspector`, `.overlay`,
`.background` (NF-2's scene-phase comparison `phase == .background` is the one form let through), `ZStack` and
`CallScreenPresenter` in this file, so the product root can only replace the `TabView`, never sit over or under it,
and exactly one `CallScreenPresenter` is mounted.
U7 (IMPLEMENTED) adds the switch and anchors
it: `@State private var surface = AppSurface.initial` once and nothing that persists it (`@AppStorage`,
`@SceneStorage`, `.set(`); one `ShellRootView(` and one `PreviewEntryView` with `.tag(3)`; the leave closure sets
`tab = AppSurface.sessionTab`; and an order group: `switch surface {`, `case .development:`, the TabView through
`.tag(2)`, `PreviewEntryView`, `.tag(3)`, `case .shell(let mode):`, `ShellRootView(`, `tab = AppSurface.sessionTab`,
`surface = .development`, then `#else DiagnosticsView() #endif`. The shell mounts its own `ShellCallPresenter`
(D17-UI-PLAN.md section 5) on its root; `scripts/check-shell-ui.sh` keeps the live link session (`CompanionLinkService`,
`LiveShellSource`, `LiveLinkStatus`) inside `#if DEBUG` in the shell's files.
Leaving the development `TabView` for the shell frees the state its views own: `LinkTestView` keeps its
`LinkTestModel` and its launch-once soak guard as view `@State`, so a running LT1 test would end with no "LT1 stopped"
or soak result line and the idle timer left off, and coming back would start the launch-only soak again. So the
Preview tab is offered only on a launch with no development argument (review R2-DEV-1): `AppSurface.offersPreview`
(Linux-tested; mutation US12), read once into `previewOffered`, and `if Self.previewOffered {` around tag 3 (anchored,
in the order group; mutation UC9). A script or lab launch (`-sc_link_mode lt1soak`, `-sc_lab_tools YES`, …) therefore
shows tags 0/1/2 only and never reaches the shell; the LK1 session itself is the shared
`CompanionLinkService.shared.session` and is not affected either way. A call from the Phone app's Recents
(`onContinueUserActivity`) brings the development root back only when it now waits for its confirmation
(`phone.phoneAppCall != nil` after `CallIntentRoute.continueActivity`; review R2-IOS-3; order group; mutation UC10).
The development tab choice in that handler stays main's: `tab = 1` before the hand-on, for every request, so the
session tab and its "ignored" or emergency log line come up on the development screens as before (review R3-DEV-3).

**`apps/ios/project.yml`:** unchanged apart from the `SimCompanionShell` dependency (U7) and THIRD_PARTY_NOTICES as a
resource (U10). Bundle id `com.example.simcompanion.companion.dev`, `CFBundleDisplayName` "2Tell" (D36),
target/scheme/executable `SimCompanion`, `UIBackgroundModes` exactly `[audio, bluetooth-central]`, portrait only, and
the three usage strings stay as they are.

A legitimate later change to a protected file needs `--update-hash FILE --reason TEXT` in the same commit (U1). That is
a tripwire to re-check the run texts below, not a ban.

## 3. Names, ids and paths the scripts hard-code
- Gateway package `com.example.simcompanion.gateway.dev` (`PKG=` in the scripts that use it) and the component
  `com.example.simcompanion.gateway.dev/com.example.simcompanion.gateway.MainActivity`, written three ways:
  - `ACT=$PKG/com.example.simcompanion.gateway.MainActivity`: lk1-auth-gate-run.sh, lk1-background-run.sh,
    lk1-battery-readback.sh, lk1-battery-start.sh, lk1-g1-run.sh, lk1-ios-reinstall-run.sh, lk1-keystore-run.sh,
    lk1-l2cap-run.sh, lk1-lifecycle-act.sh, lk1-pairing-human-run.sh, lk1-pairing-qa-run.sh, lk1-qronly-run.sh,
    lt1-gateway-matrix.sh;
  - `$PKG/com.example.simcompanion.gateway.MainActivity` inline, without `ACT=`: lk1-gateway-bg-run.sh,
    lk1-noise-run.sh, lk1-pair-run.sh, lk1-reconnect-run.sh;
  - the literal component name: lk1-background-start.sh.
  lk1-stall-run.sh uses only `PKG` (no launch).
- Two launch forms reach `MainActivity`:
  - **single-top with extras**, `am start --activity-single-top -n <MainActivity> [extras]`: lk1-auth-gate-run.sh,
    lk1-background-run.sh, lk1-background-start.sh, lk1-battery-readback.sh, lk1-battery-start.sh, lk1-g1-run.sh,
    lk1-ios-reinstall-run.sh, lk1-keystore-run.sh, lk1-l2cap-run.sh, lk1-lifecycle-act.sh, lk1-noise-run.sh,
    lk1-pair-run.sh, lk1-pairing-human-run.sh, lk1-pairing-qa-run.sh, lk1-qronly-run.sh, lk1-reconnect-run.sh;
  - **plain**, `am start -n <MainActivity>` with no flag and no extra, to bring the app back after `KEYCODE_HOME`:
    lt1-gateway-matrix.sh (`foreground`) and lk1-gateway-bg-run.sh (section 4).
  Both forms must land on `MainActivity` in its own task, also while `ShellActivity` is open, so `MainActivity` stays
  exported and portrait (no longer the launcher entry of the development debug variant since the owner's handover
  2026-12-08: the shell's alias is; an explicit `-n` intent does not need one), and `ShellActivity` keeps its own task
  affinity. U1's contract check
  lists the launch form of each script, so a new or changed form fails until it is reviewed; U6's `ShellLauncherTest`
  resolves both forms (an explicit plain intent and a single-top intent with extras) to `MainActivity` and checks that
  `ShellActivity` is not exported and has a task affinity of its own; U15 observes the plain form on the phone with the
  shell open.
- "Gateway on top": lt1-gateway-matrix.sh greps `topResumedActivity` for `simcompanion`. Foreground service:
  lk1-lifecycle-act.sh reads `isForeground` from `dumpsys activity services $PKG`.
- APK path `apps/android/app/build/outputs/apk/development/debug/app-development-debug.apk` (lk1-background-start.sh;
  DIAG-001.md).
- iPhone bundle id `com.example.simcompanion.companion.dev` (devicectl in lk1-g1-run.sh, lk1-qronly-run.sh,
  lk1-pairing-human-run.sh, lk1-ios-reinstall-run.sh, lk1-lifecycle-act.sh).
- iPhone product name `SimCompanion`: capture-lt1.sh keeps only `SimCompanion(SimCompanion…)` lines starting with
  `LT1 `, `LK1 ` or `DIAG1 `; `SimCompanion.debug.dylib` and `SimCompanion.app` are read by lk1-background-start.sh and
  lk1-ios-reinstall-run.sh; build-ios.sh builds scheme `SimCompanion`.
- Display names "2Tell" on both phones since owner decision D36 (DIAG-001.md "open 2Tell"; "SIM Companion (dev)"
  before, and the gateway's Persian `app_name` was "SIM Companion (توسعه)"). The iPhone's `CFBundleDisplayName` is not
  localized, and the preview adds no `InfoPlist.strings` key for it; the gateway's `app_name` is "2Tell" in English and
  Persian alike, so the launcher label is the same under every system or app language. The bundle ids, package names,
  the target, scheme and process `SimCompanion`, and the log tags below did not change with the name.
- Log tags: gateway `SCLinkTest:I` (all report regexes use `SCLinkTest(`), SIM control `SC-CMD:I SC-TEL:I`; iPhone
  lines are `Logger.notice` with the `LK1 `, `LT1 ` or `DIAG1 ` prefix. Logs live under `~/simist-work/logs`.

## 4. Launch extras and arguments
- Gateway extras (MainActivity, NoiseFixture; debug-only gate in LaunchExtras): `sc_link_test`, `sc_link_mode`,
  `sc_link_unauthenticated`, `sc_pairing_open`, `sc_pairing_cancel`, `sc_pairing_unpair`,
  `sc_pairing_allow_screenshot`, `sc_synthetic_event`, `sc_l2cap_probe`, `sc_noise_static`/`_public`/`_psk`,
  `sc_pairing_attempt`; lab flavor `sc_lab_port`, `sc_lab_token`, and since main 257be67 `sc_lab_trim_backlog`
  (LabActivity only); since main ab95c79 (BAT-1, debug builds only) `sc_synthetic_history_new`, `sc_synthetic_series`
  and `sc_synthetic_series_stop`, defined in `src/debug` `DebugSyntheticRun` and read through `MainActivity`'s
  `controller.syntheticRun?.onLaunch(intent)` (sent by lk1-battery-start.sh and lk1-battery-readback.sh). A launch
  with `sc_link_test` or `sc_pairing_open` selects tab 1; each launch acts once; a plain `am start` brings the app to
  the front without restarting the session. `ShellActivity` reads none of them (pinned by `ShellActivityExtrasTest`,
  U6, which since the merge of main b4031c4 also sends the three BAT-1 extras).
- iPhone arguments (`devicectl … process launch --terminate-existing … --`): `-sc_link_mode session|lt1soak`,
  `-sc_lab_tools YES`, `-sc_pairing_unpair YES`, `-sc_pairing_scan`, `-sc_link_unauthenticated YES`,
  `-sc_replay_probe_after_pongs`, `-sc_session_max_age_ms`, `-sc_l2cap_probe_echo YES`, `-sc_l2cap_probe_stale YES`,
  `-sc_noise_static/_peer/_psk`, `-sc_pairing_qr`; `-sc_pairing_autoconfirm` is still sent by the revision-1
  lk1-pairing-qa-run.sh but read by no app. Every one of them forces the development surface (`AppSurface`, U2; a test
  scans `scripts/mac/*.sh` for `-sc_*` tokens). So do the DEBUG arguments the app reads that no script passes yet:
  `-sc_lab_media` (D22 lab media route) and `-sc_start_delay_probe front|background` (ADR-0009 option D; no link session
  runs, so the shell's pair step must not start one; review R3-DEV-1). A second test scans `apps/ios/App` for every
  `forKey: "sc_…"` read.
- iPhone tab structure: tag 0 "BLE link test" only with lt1soak or lab tools, tag 1 "LK1 session", tag 2 "Diagnostics";
  default tag 1, or 0 for lt1soak. A plain launch or `-sc_link_mode session` starts the session by itself
  (CompanionLinkService); lk1-g1-run.sh waits for "LK1 not started".

## 5. Gateway texts the instructions name (tooling map C)
| Quoted in instructions | Source | Relied on by |
|---|---|---|
| "link test tab", "link-test tab on screen" | `tab_link_test` "BLE link test" (values/strings.xml:22) | lk1-background-run.sh B11/B12 RESTORE; lk1-pairing-human-run.sh header |
| "Stop (in the row with the two Start buttons)"; B12 expects a `stopped` log line | `link_test_stop` "Stop" (strings.xml:27); LinkTestScreen.kt:172 | lk1-background-run.sh B11 RESTORE, B12 expectation |
| 'Start LK1 session' | `link_session_start` (strings.xml:42); LinkTestScreen.kt:171 | lk1-background-run.sh B12 RESTORE and expectation; lk1-background-start.sh |
| 'Start' (the LT1 echo test) "greys out since c8770c7" | `link_test_start` (strings.xml:26), disabled when paired (LinkTestScreen.kt:170); note `link_test_echo_off_paired` (strings.xml:28, LinkTestScreen.kt:174-176) | lk1-background-run.sh B12; KE9, KE10 |
| "Pairing card below that row" | `pairing_title` "Pairing (development)" (strings.xml:47); list order title, notice, buttons, pairing card (`PAIRING_ITEM = 3`) | lk1-background-run.sh B11/B12 |
| 'Unpair the iPhone?' / 'Keep pairing' / 'Unpair' | strings.xml:58-62; PairingCard.kt `UnpairButton`, `UnpairConfirmation` | lk1-background-run.sh B11 RESTORE; UnpairConfirmationTest |
| "Pair an iPhone" | `pairing_start` (strings.xml:56); PairingCard.kt | lk1-pairing-human-run.sh, lk1-ios-reinstall-run.sh, lk1-auth-gate-run.sh, lk1-keystore-run.sh headers; D19 (1) |
| Cancel | `pairing_cancel` (strings.xml:57) | lk1-keystore-run.sh K3–K5 |
| `LK1 not started: no pairing: tap "Pair an iPhone" (no session without authentication)` | LinkTestController.kt:121 | EV-B02-AUTHGATE-1, EV-B02-KEYSTORE-1 logcat; lk1-background-start.sh; auth-gate and keystore reports |
| `LT1 echo not started: this phone is paired and the echo test has no authentication: use "Start LK1 session"` | LinkTestController.kt:122 | mutation KE6 |
| Dial pad permissions button and "Make it the default phone app" | `telephony_permissions_grant`, `telephony_role_request` (strings.xml:73-74); DialerActivity.kt:104, 108 | SIM-CONTROL-1.md lines 36-38 |
| **Refresh**, then read the rows by `uiautomator dump` while scrolling | `refresh` (strings.xml:8); DiagnosticsScreen.kt:75 | DIAG-001.md; EV-DIAG-001-android-1.json |
| Lab screen: Connect, Probe (H2), Self-test, Start, Stop, Refresh; QR on the lab app | LabActivity.kt (lab flavor) | LAB-001-procedure.md |

## 6. iPhone texts the instructions name (tooling map D)
| Quoted in instructions | Source | Relied on by |
|---|---|---|
| "session tab" / "LK1 session tab" | `tab.linksession` "LK1 session" (Localizable.strings:27); SimCompanionApp.swift tag 1 | lk1-background-run.sh B0, B11, B12; sim-control-run.sh; sim-control-preflight.sh; lk1-pairing-human-run.sh; SIM-CONTROL-1.md |
| "READY shown" / "wait for READY" | State row `linktest.phase` "State" showing the LinkState raw value (LinkSessionView.swift:70) | every B-state SETUP and RESTORE text |
| rejection back-off shown under the state | LinkSessionView.swift:71-73 (`rejectionNote`) | lk1-background-run.sh B12 RESTORE |
| "tap Stop on that tab (next to Start)", "tap Start on the session tab" | `linktest.start` / `linktest.stop` (strings:17-18); LinkSessionView.swift:47-50 | lk1-background-run.sh B11 SETUP and RESTORE |
| "Unpair in the Pairing section below them", 'Keep pairing', "red 'Unpair'" | `pairing.section`, `pairing.unpair`, `.confirm`, `.keep` (strings:35, 50, 53, 54); LinkSessionView.swift `UnpairButton` (destructive confirm, cancel-role keep) | lk1-background-run.sh B11 SETUP |
| "Scan the Android phone's pairing code", "(Pair, scan)" | `pairing.scan` (strings:43); scanner sheet in LinkSessionView.swift | lk1-pairing-human-run.sh, lk1-ios-reinstall-run.sh, lk1-g1-run.sh headers |
| "Allow test-event notifications (debug)" | verbatim, DEBUG only, LinkSessionView.swift:60 | lk1-background-run.sh header; lk1-background-start.sh; WS-B.md |
| "open Commands (development screen)" | the link is `commands.dev.open` "Command test (development)" (strings:58) | lk1-background-run.sh B7 (wording differs, section 10) |
| 'End the process (debug: …)' | verbatim "End the process (debug: stands for TN3115 'App crashed')", DEBUG only, CommandDevView.swift:52 | lk1-background-run.sh B7 SETUP and expectation |
| "Command test (development) > Refresh status" | strings:58, 65; CommandDevView.swift:27 | sim-control-run.sh C0; sim-control-preflight.sh N0; SIM-CONTROL-1.md C0, N0 |
| 'Send SMS once' | strings:69; CommandDevView.swift:32 | sim-control-run.sh S1; preflight N1; SIM-CONTROL-1.md S1, N1 |
| 'X1: send the newest operation again (same id)' | strings:75; CommandDevView.swift:39 (DEBUG) | sim-control-run.sh X1; preflight N2; SIM-CONTROL-1.md X1 |
| 'X2: send a stale SMS command' | strings:76; CommandDevView.swift:42 (DEBUG) | sim-control-run.sh X2; preflight N3; SIM-CONTROL-1.md X2 |
| 'Place call' | strings:70; CommandDevView.swift:33 | sim-control-run.sh C1, C2; preflight N4; SIM-CONTROL-1.md C1, C2, N4 |
| ANSWER, HOLD, UNHOLD, 'DTMF 1', END, REJECT | call row buttons `String(describing: SCv1_CallAction)` (lowercase answer, reject, end, hold, unhold) plus "DTMF 1" (CommandDevView.swift:126, 129) | sim-control-run.sh C1, C3; SIM-CONTROL-1.md C1–C3 (upper case, section 10) |
| "the iPhone's command screen counted a new message (sms_event)" | CommandDevView | sim-control-run.sh |
| 'Test event' notification | title "Test event %u", body "Debug link test (not a message or a call)" (SyntheticEventNotifier.swift:36-37) | lk1-background-run.sh; lk1-background-report.py NOTIFIED and summary regexes; kb-fa/02-done.md |
| Camera and Bluetooth permission prompts on a new install | project.yml usage strings; since U4 also `<lang>.lproj/InfoPlist.strings` in every build configuration (section 7) | lk1-ios-reinstall-run.sh (says only that the person allows them; quotes no prompt text) |
| LT1 tab Start, "Soak (40 runs)", Stop | LinkTestView.swift; strings:17-19 | lt1-soak-report.py (LT1 lines) |
| 'New test history (debug)', 'Dump test history to log (debug)' | verbatim, DEBUG only, LinkSessionView.swift (main's BAT-1, e0941ff) | lk1-battery-start.sh (history step, waits for `LK1 HIST new`), lk1-battery-readback.sh (dump), lk1-battery-report.py, BAT-1-design.md |
| "Reply from the Lock Screen without unlocking", "Reply without unlocking?", Turn On / Cancel; the notification's Reply; the "not sent" / "not confirmed" notices and the tapped-notice sheet | `messages.setting.lock_screen_reply*` (PhoneView.swift menu, D27), `messages.notification.reply` (NoticeActions.swift), `messages.reply.*` (LocalNotifier.swift), `messages.open_thread.*` (MessagesView.swift); main's NF-2 | WS-NF2.md section 12, NATIVE-FEEL.md; the NF-2 device test with the owner (kb-fa/04 row 19) |

## 7. Screen behaviour the runs depend on (tooling map E)
- **The gateway QR is read from a screenshot.** lk1-qronly-run.sh and lk1-pairing-qa-run.sh take
  `adb exec-out screencap -p` into a `mktemp -d` folder under the logs, run `qr-decode` (scripts/mac/qr-decode.swift:
  Vision `VNDetectBarcodesRequest`, QR only, on the whole screenshot, first payload starting with `SCPB:`), then delete
  it. A read counts only if decode rc=0, the text has 124 characters and starts with `SCPB:`. The screen is woken with
  KEYCODE_WAKEUP and never unlocked.
- **What the gateway draws for the QR** (PairingCard.kt): `QrImage` 280.dp, `FilterQuality.None`, black on white,
  ECC M, 4-module quiet zone; the accessibility label never contains the QR text (`pairing_qr_description`);
  `KeepScreenOn` while shown; auto-scroll to the pairing card when PENDING_LOCAL_CONSENT (LinkTestScreen.kt,
  `PAIRING_ITEM = 3`); while verifying the QR is replaced by `pairing_verifying_hint` (R1-after expects the QR gone after
  pairing); FLAG_SECURE unless `sc_pairing_allow_screenshot` was given (R0 expects three failed reads without it;
  EV-B02-QRONLY-1.json). Scripts read the QR only from `MainActivity`; the shell's QrCard is always FLAG_SECURE.
- **Gateway layout:** the button row (optional "Allow Bluetooth", Start, Start LK1 session, Stop) above the Pairing
  card; status and session cards and the Log below (LinkTestScreen.kt). SIM-CONTROL-1.md says the gateway's log shows
  `LK1 READY v1.1 … authenticated`.
- **iPhone layout:** notice, Start/Stop, Pairing section, the debug notification button, links (Phone, Messages,
  Command test), Status, peer report, Log (LinkSessionView.swift); the call-screen presenter is attached to this view.
- **Per-app language on Android** chosen in system settings also applies to the development screens: Persian is
  translated; other languages show English and ar mirrors the layout (the shell's languages are en, ar, fa and tr
  since owner decision D34). The "row with the two Start buttons, Pairing
  card below it" order still holds. The owner is asked to keep the system language or Persian for device runs (U13).
  Persian no longer changes the gateway's launcher label: it is "2Tell" in both languages since D36 (section 10).
- **iOS development screens in the new languages** show English: `scripts/l10n.py sync-dev` (U4) generates
  `Localizable.strings` for ar and tr (zh-Hans, id and ur until owner decision D34 removed them) as a one-line header ("development screens, English by design,
  generated; do not translate") followed by en's bytes, so no raw keys appear; `scripts/l10n.py sync-dev --check`
  (scripts/test-ui.sh) and `ShellCatalogTests` fail when a copy drifts. The en and fa files are not touched.
  The text stays English, but the app's language does not: before U4 the bundle had only en.lproj and fa.lproj, so an
  iPhone set to Arabic or Turkish ran the app in English, left to right. Now iOS picks the matching lproj, so with ar
  the development screens (LinkSessionView, CommandDevView, the phone and messages screens) run right to left with the
  layout mirrored, as Persian already did, and with tr numbers and dates on those screens can follow that language's
  formats. Since D34 an iPhone set to Chinese, Indonesian or Urdu runs the app in English again, left to right. The labels the scripts quote stay the same English text.
  As on Android, the owner is asked to keep the iPhone's language (system or per-app) at English or Persian for device
  runs (U13).
- **iOS permission prompts are localized in every build** (U4): iOS reads `<lang>.lproj/InfoPlist.strings` for the
  system Bluetooth and camera prompts whichever SwiftUI root is showing, and project.yml adds the whole
  `App/SimCompanion` folder to the target with no per-configuration exclusion, so the four `InfoPlist.strings` (and
  the shell's `Shell.strings` / `Shell.stringsdict`, read only by the shell, which only a DEBUG build can open) are
  bundled in Debug and Release alike. English is unchanged (`en.lproj/InfoPlist.strings` equals project.yml; checked by
  `scripts/check-l10n.py --ios`). An iPhone set to Persian, Arabic or Turkish now shows the
  machine-drafted texts (NEEDS NATIVE REVIEW, `docs/l10n/REVIEW.md`; fa accepted as is by the owner on 2026-12-07,
  D28, who checks it in use) in these two prompts on the development surface
  too, and a Release build declares four localizations (seven until owner decision D34). The microphone prompt and `CFBundleDisplayName` stay English.
  lk1-ios-reinstall-run.sh only asks the person to allow both prompts, and no run text, kb-fa note or procedure quotes
  their wording. Keeping the drafts out of Release (`EXCLUDED_SOURCE_FILE_NAMES[config=Release]` for the shell tables
  and the draft `InfoPlist.strings`) would edit project.yml, whose lines `tests/dev-ui-contract.json` pins (UC6 among
  them); it is left for U7, which touches project.yml for the shell dependency, and needs the owner's agreement.
  U7 added only the dependency. On 2026-12-07 (D28) the owner kept exactly the seven languages he listed for D17,
  bundled as they are now («نه فقط همون زبان هایی که قبلا بهت گفتم», "no, only the languages I told you before"), so
  the exclusion is not made: the drafts stay in Release, and project.yml keeps its pinned lines. Owner decision D34
  (2026-12-07) then narrowed the languages to English, Arabic, Persian and Turkish: the zh-Hans, id and ur lproj
  folders were deleted (XcodeGen derives the project's regions from the folders, so project.yml is unchanged). U7's
  `scripts/build-ios.sh` checks that the Debug app carries the four lproj folders, each with `Shell.strings`,
  `Shell.stringsdict` and `InfoPlist.strings` with both prompt texts, none of the three removed ones, and the English
  display name;
  `scripts/check-ios-release-compile.sh` compiles the Release configuration (simulator, unsigned, no archive) in CI.

## 8. Log lines emitted by UI actions or the UI lifecycle (tooling map F)
- **Gateway buttons and launch starts** (LinkTestController.kt): start lines at 279-282
  (`start: GATT server, LK1 session, Noise handshake (…)`, `start: GATT server, unauthenticated LT1 echo test`, …) parsed by
  lk1-background-report.py (GW_START, LK1_START, ECHO_START), lk1-background-start.sh, lk1-auth-gate-report.py,
  lk1-lifecycle-report.py; `stopped` (359) parsed as GW_STOPPED; `SYNTH refused: no LK1 session running` (341, 344)
  parsed as REFUSED; `LK1 not started: …` (121) parsed by lk1-background-start.sh, the auth-gate and keystore reports.
- **Pairing moves** on both apps (Pair, Cancel, Unpair): `LK1 pairing X -> Y (…)`, `LK1 pairing state …`,
  `LK1 pairing window …`. Used by lk1-pairing-human-run.sh, lk1-ios-reinstall-run.sh, lk1-g1-run.sh and the auth-gate,
  ios-reinstall, keystore, pairing-qa, qronly and pair reports. Pairing from the shell uses the same calls
  (`session.pair(with:)` on iOS, `PairingLauncher` with the same sequence as `MainActivity.beginPairing` on Android), so
  these lines stay the same.
- **iPhone Start/Stop:** `LK1 start: …` and `LK1 stopped` (LinkSessionModel.swift:374-378, 400), parsed by the
  ios-reinstall, pairing-qa and qronly reports and the background report self-test; `LK1 not started: …`
  (LinkSessionModel.swift:279, 313, 319), parsed by lk1-g1-run.sh and reports.
- **iPhone debug buttons:** `LK1 SYNTH notification authorization granted=…` (SyntheticEventNotifier.swift:17);
  `LK1 SYNTH notification posted/not posted …` (32, 42) parsed by lk1-background-report.py NOTIFIED;
  `LK1 process ended by the debug button (stands for TN3115 'App crashed')` (CommandDevView.swift:49); BAT-1's
  "New test history (debug)" leads to `LK1 HIST new prev=…` (SyntheticRunRecorder.swift), waited for by
  lk1-battery-start.sh, and "Dump test history to log (debug)" to the `LK1 HIST begin … end` lines (the Kit's
  SyntheticRunHistory) that lk1-battery-readback.sh merges.
- **UI lifecycle:** SimCompanionApp.swift on scenePhase `.active` writes `DIAG1 facts … trigger=app-active` and calls
  `CompanionLinkService.shared.sceneBecameActive()`, which leads to `LK1 app front state=… (became active)`
  (LinkSessionModel.swift:574) and `LK1 pending connect refreshed (asked by the app)` (LinkDriver). Parsed by
  lk1-background-report.py APP, APP_ACTIVE, REFRESHED and the front line; named by the B9 expectation; exercised by
  mutations PB8, PB19, PB26, PB30, PB32, PB33. This is why the one `.onChange` stays around both surfaces.
- `LK1 process start: app=…` (CompanionLinkService.swift:40), parsed as PROCESS.
- `LT1 SOAK begins` / `LT1 SOAK RESULT` (LinkTestModel), used by lt1-gateway-matrix.sh and lt1-soak-report.py.
- SIM control: iPhone `LK1 CMD …` lines from the CommandClient, fired by CommandDevView taps (sim-control-report.py).
- **The shell adds no line of its own** (no `LK1`, `LT1` or `DIAG1` text), and the sample phone's data and actions
  write nothing. The live link keeps running under the sample phone, so the lines above (the `app-active` DIAG1 line,
  "LK1 app front", the session's own lines and those of real calls and messages) go on being written in demo as on
  every surface (D17-UI-PLAN section 4, rule 6).

## 9. Docs and evidence that name the development UI (tooling map G)
- kb-fa: 02-done.md («Test event», Stop/Start in B4, the B7 debug button), 03-not-done.md (the echo-test mis-tap in
  B12), 04-owner-actions.md (SIM-CONTROL-0 taps), 08-mac-guide.md (paths). kb-fa quotes no English labels beyond
  "Test event" and Stop/Start.
- docs/lab: SIM-CONTROL-1.md (session tab, dial pad, command screen steps); LAB-001-procedure.md (lab screen Connect,
  QR on the lab app, unpair the `.dev` pairing in the iPhone app, force-stop `.dev`).
- tests/procedures/DIAG-001.md (open "2Tell", "SIM Companion (dev)" before D36; Refresh, rows).
- evidence: EV-B04-BG-2.json ('Start' next to 'Start LK1 session'), EV-B04-BG-1 and EV-B04-BG-2 `mac-bg-actions.txt`
  ('Test event'), EV-B02-IOSREINSTALL-2.json and EV-B02-PAIRHUMAN-1.json ('Pair an iPhone'), EV-B02-QRONLY-1.json
  (screenshot QR read, FLAG_SECURE), EV-DIAG-001-android-1.json (Refresh, uiautomator), evidence/README.md.
- docs/workstreams/WS-B.md (the debug buttons and "Start LK1 session").

## 10. Mismatches that already exist (recorded, not fixed here; tooling map H)
- `scripts/mac/lk1-background-run.sh` B7 says "open Commands (development screen)"; the link's label is "Command test
  (development)".
- `scripts/mac/sim-control-run.sh` (C1, C3) and `docs/lab/SIM-CONTROL-1.md` (C1–C3) write ANSWER, HOLD, UNHOLD, END and
  REJECT in upper case; the buttons show the lowercase enum names (answer, hold, …).
- `scripts/mac/lk1-pairing-human-run.sh` ("Codes match") and `scripts/mac/lk1-pairing-qa-run.sh` (autoconfirm, reject,
  "Codes differ", `sc_pairing_autoconfirm` / `sc_pairing_reject`) describe the revision-1 pairing UI and extras that the
  current apps no longer have (ADR-0007 rev 2, D19 (1)).
- The scripts quote only English labels. Both apps also ship Persian with identical key sets (iOS fa.lproj is
  line-aligned with en.lproj; Android values-fa has the same names), e.g. "شروع جلسه LK1", "جفت‌سازی بماند".
- Until D36 the gateway's `app_name` was localized in Persian ("SIM Companion (توسعه)", `values-fa/strings.xml:3`), so
  with Persian as the system or per-app language the launcher label was not the "SIM Companion (dev)" that
  `tests/procedures/DIAG-001.md` named. Since D36 both apps show "2Tell" in every language (the iPhone's display name is
  not localized; the gateway's Persian `app_name` is the same "2Tell").

## 11. Existing tests that must stay green and unedited (tooling map I)
- Android Robolectric: `ui/LinkTestButtonsTest`, `ui/UnpairConfirmationTest`, `MainActivityLaunchSettingsTest`,
  `MainActivityLaunchCommandsTest`, `MainActivityLinkExtrasTest`, `LaunchExtrasTest`, `link/LinkNotificationTextTest`,
  `link/LinkStartGateTest`, `link/LinkTestControllerStartTest`. CI runs
  `:app:testDevelopmentDebugUnitTest :app:assembleDevelopmentDebug :app:lintDevelopmentDebug`. There is no `lint.xml` yet (U5 adds one scoped to
  MissingTranslation on the development `values/strings.xml`).
- iOS: no XCTest or XCUITest target for `App/`; SwiftPM tests cover `Sources/` only.
- New tests added by the preview pin the launcher intent, both launch forms of section 3, `ShellActivity`'s ignored
  extras, non-export and task affinity (U6), and the surface choice (U2).

## 12. Mutation-smoke entries on UI files (tooling map J)
Each target text must occur exactly once in its file, or the run fails (scripts/mutation-smoke.sh).

| Ids | File | Suite |
|---|---|---|
| KE9, KE10 | LinkTestScreen.kt | gate_suite |
| KE11–KE19 | MainActivity.kt | gate_suite |
| PG14–PG16 | LaunchExtras.kt | privacy_suite |
| PG18, PG25, PG26 | LinkTestService.kt | privacy_suite |
| PG33 | LinkTestService.kt | gate_suite |
| PG19, PG27 | values/strings.xml | privacy_suite |
| PG20, PG28 | values-fa/strings.xml | privacy_suite |
| KE1–KE8 | LinkTestController.kt (the gate behind the buttons; KE6 the refusal text) | gate_suite |
| PB2–PB42 | scripts/mac/lk1-background-report.py (`--self-test`), incl. APP_ACTIVE, "LK1 app front", gateway stopped/start | report_suite |

No existing mutation targets iOS `App/` files. The preview adds `contract_suite` entries (U1, U7) so that a change to a
label, a debug literal, a structure anchor, a manifest id, the QR constants or the `scenePhase` hook fails the check.

Added by U1:

| Ids | File | Suite |
|---|---|---|
| UC1 | iOS en.lproj Localizable.strings ("Keep pairing") | contract_suite |
| UC2 | values/strings.xml ("Start LK1 session") | contract_suite |
| UC3 | CommandDevView.swift (`Button("DTMF 1")`) | contract_suite |
| UC4 | SimCompanionApp.swift (`trigger: "app-active"`) | contract_suite |
| UC5 | LinkTestScreen.kt (`PAIRING_ITEM = 3`) | contract_suite |
| UC6 | apps/ios/project.yml (display name) | contract_suite |
| UQ1, UQ2 | PairingCard.kt (quiet zone 4, ECC M), through `QrBitmapDecodeTest` | ui_suite |

Added by U7:

| Ids | File | Suite |
|---|---|---|
| UC7 | SimCompanionApp.swift (`.onChange(of: scenePhase, initial: true)` loses `initial: true`) | contract_suite |

## 13. How the contract is checked
- U1 (IMPLEMENTED): `scripts/check-dev-ui-contract.py` (`python3 -I`, exit 0/1/2, `--root`, `--self-test`,
  `--update-hash FILE --reason TEXT`) over `tests/dev-ui-contract.json`: every quoted label with its exact en/fa value; the verbatim Swift
  debug literals and the anchored log and refusal texts; the `SimCompanionApp.swift` anchors; project.yml and manifest
  ids; `PAIRING_ITEM` and the order anchors; the QR constants and launch keys; every mutation-smoke target text exactly
  once; sha256 of the files in section 2. It runs in `scripts/test-ui.sh` in the CI host job and in the container.
  - Check classes: `hash`, `label`, `literal`, `anchor`, `order`, `project`, `manifest`, `qr`, `launch_key`, `script`,
    `mutation_target`. Each failure prints `FAIL [class] …`.
  - `script` records the launch form of every `am start` and the `PKG=`/`ACT=` ids in each `scripts/mac/*.sh` (section
    3), and the set of `sc_*` tokens the scripts send (section 4). A new or changed form or key fails until it is
    reviewed and recorded in the JSON.
  - `manifest` also requires one LAUNCHER entry across the manifests the development variant merges (main, debug,
    development, developmentDebug), applied in that order with `tools:node="removeAll"` honoured: since the owner's
    handover (2026-12-08) it is the shell's alias `shell.ShellLauncher`, so a second launcher filter, or MainActivity's
    filter left in place, fails.
  - `mutation_target` skips the `contract_suite` entries: each of them changes its own target text, so counting it
    would catch every one of them regardless of the other classes. Their texts are pinned by the label, literal,
    anchor, order, project or hash classes instead, and the self-test applies each of them and requires one of those.
  - `--self-test` copies the covered files to a temporary folder, breaks one item of each class (and applies each
    `contract_suite` entry of the mutation smoke), and requires the check to fail on that class; it also checks the exit
    codes, `--update-hash` with and without `--reason`, and that its reader of the `MUTATIONS` array agrees with bash.
    Its `SimCompanionApp.swift` cases move the scenePhase hook into the development branch, move the DIAG1 write
    inside `#if DEBUG`, and present or layer a view over the development `TabView`; each must fail on `anchor` or
    `order`. Its log cases change the pairing move and window lines and `CMD status sims=`; each must fail on `anchor`.
  - `scripts/test-ui.sh` runs every check whatever the earlier ones returned, and exits 1 if any check failed, else 2
    if any had a usage error, else 0.
  - `apps/android/app/src/test/.../ui/QrBitmapDecodeTest.kt` (Robolectric, LEGACY graphics) reads the pixels of
    `qrBitmap()` back and decodes them with zxing's `QRCodeReader`: the same synthetic 124-character `SCPB:` text
    (pairing-v1.json vectors), ECC M, a quiet zone of at least 4 modules on every side, only pure black and white.
    The reader needs the bitmap scaled by whole factors (as the 280 dp image shows it); one pixel per module is too
    small for its finder-pattern search. `PairingCard.kt` is not changed.
- Before any merge to `main`: the full `scripts/mutation-smoke.sh` from a clean clone with ANDROID_HOME (446 existing
  entries plus the new ones).
- U15 (with the owner, after his device tests): DIAG-001 Refresh read and one short script (lk1-qronly R0/R1 or
  lk1-background-start) on the branch builds to show the development paths are unchanged. Observation only.
