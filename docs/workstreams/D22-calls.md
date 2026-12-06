# D22-calls: calls in the iPhone's own call screen and Phone app (D22 switches 1 and 2), and NF-1

- **Branch:** `claude/d22-calls`, from `main` 8abc2c1. `origin/main` b85d5bd was merged in at 91378e2 to settle a
  conflict in `docs/PRIVACY_DATA_MAP.md` (§7). **Rules:** `docs/workstreams/README.md`.
- **Task:** owner decision D22, calls part, as ADR-0010 Recommendation A and Amendment 1 (PROPOSED) describe. The
  coordinator added NF-1 (SC1-F7, `docs/product/NATIVE-FEEL.md`) to this branch during the task; it is reported in §3.
- **Session:** cloud container (Linux x86_64), 2026-12-06, Swift 6.4.3. The pinned Swift 6.3.3 ran only in the branch
  CI's host job, which passed (§4, command 9). No Mac, no phones, no SIM. Nothing was installed or run on a device.
- **Status words:**
  - **Pure parts:** `IntegrationSettings`, `CallKitPlanner`, the `StartCallIntent` parser and
    `CommandClient.callsKnown` are **IMPLEMENTED** and **AUTOMATED_TEST_VERIFIED on the host only** (Linux; tests and
    mutation entries in §4).
  - **App glue:** **IMPLEMENTED** and **BUILD_VERIFIED by the branch CI's iOS simulator build** (run 47707214659 on
    91378e2, Xcode 26.6, Debug unsigned; §4). It has never been run. That covers CallController, PhoneCenter,
    LocalNotifier, PhoneView, InCallView, CallIntentRoute, the hook in SimCompanionApp, the strings and project.yml.
  - **Here, on Linux:** each changed App file was only checked for syntax with `swiftc -parse`.
  - **Nothing is DEVICE_VERIFIED.**
  - **Review of 619477c:** its findings are fixed after that commit; §8 lists the fixes, the new tests and mutation
    entries, and their commands and results. §1 to §7 describe the branch at 619477c, except where §8 says otherwise.
    At f871176 the pure parts are AUTOMATED_TEST_VERIFIED on the host (Linux) and the App glue is BUILD_VERIFIED by
    CI run 47712805202 (simulator build); still never run, nothing DEVICE_VERIFIED.
  - **Before switch 1 is offered to anyone:** ADR-0010 requires that device tests T1 to T6 and T13 to T16 pass.

## 1. What was built

| Item | Where | Status |
|---|---|---|
| **`IntegrationSettings`**: <br>• switch 1, the system call screen (`sc_d22_system_call_screen_v1`); <br>• switch 2, the Phone app's Recents (`sc_d22_phone_recents_v1`); <br>• setup answered (`sc_d22_setup_answered_v1`). <br>The rules: <br>• All are off by default. <br>• Switch 2 is in effect only while switch 1 is on. <br>• Turning switch 1 off also turns switch 2 off. <br>• A value that is not a Bool reads as off. <br>• A skipped setup counts as answered, with both switches off. <br>• The pre-RC1 key `callsInPhoneRecents` is removed at launch and never read, so it never counts as consent. <br>• `KeyValueStore` can be injected: `UserDefaults` in the App, `MemoryKeyValueStore` in tests. | `apps/ios/Sources/SimCompanionPhone/IntegrationSettings.swift` | IMPLEMENTED, AUTOMATED_TEST_VERIFIED |
| **`CallKitPlanner`**, rewritten for D22. Each rule, with its tests, is in §2. | `apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift` | IMPLEMENTED, AUTOMATED_TEST_VERIFIED |
| **`CommandClient.callsKnown`**: false from READY, and from a lost session, until that session's `call_snapshot` arrives. This lets the planner treat an empty call list after a reconnect as "not known yet", not as "the call ended". | `apps/ios/Sources/SimCompanionCommands/CommandClient.swift` | IMPLEMENTED, AUTOMATED_TEST_VERIFIED |
| **`StartCallIntent.parse`**, for a call started from the Phone app (`INStartCallIntent`): <br>• A dialable number becomes `.dial`, and only while both switches are on. <br>• An emergency number becomes `.emergency(url: "tel:…")`, whatever the switches say. <br>• Anything else is ignored, with a log reason that never contains the number: no number, a service code, letters, an e-mail handle, or a different activity type. | `apps/ios/Sources/SimCompanionPhone/StartCallIntent.swift` | IMPLEMENTED, AUTOMATED_TEST_VERIFIED |
| **`CallController`** (App): <br>• `init(recents:)`, and `applyRecentsSetting` for switch 2. <br>• Incoming calls are reported with the capabilities (`supportsHolding` and `supportsDTMF` from `supported_actions`; video and grouping off). <br>• Refusal lines: `CALLKIT incoming refused domain=… code=… kind=…` and `CALLKIT transaction refused action=… domain=… code=… lost_provider=…`. <br>• The call audio is prepared at the answer only when there is a media route. <br>• `startOutgoing` no longer sets `contactIdentifier`. <br>• NF-1 parts: §3. | `apps/ios/App/SimCompanion/Calls/CallController.swift` | IMPLEMENTED, BUILD_VERIFIED (CI simulator) |
| **`PhoneCenter`** (App): <br>• It owns the `IntegrationSettings` (legacy value removed first) and the planner policy. <br>• `systemCallScreen` and `callsInPhoneRecents` read and write the new keys. <br>• The media route is `sc_lab_media`: a DEBUG launch argument read from `UserDefaults`, false in Release. <br>• It posts and removes the call notices. <br>• A tap on a notice opens the call screen. <br>• A dial goes through CallKit only with a media route; otherwise it is placed directly. <br>• It holds the call from the Phone app: confirm or cancel, then `call_dial` on the chosen SIM. <br>• NF-1 parts: §3. | `apps/ios/App/SimCompanion/Calls/PhoneCenter.swift` | IMPLEMENTED, BUILD_VERIFIED (CI simulator) |
| **Call notices** (`LocalNotifier.postCall` / `removeCall`): <br>• Kinds: incoming; answered on the Android phone; connected on the Android phone. <br>• Normal interruption level (`.active`), thread `calls`, sound only for an incoming call. <br>• The user info holds only the call_ref in hex. <br>• The ids are `call-<kind>-<call_ref prefix>`. <br>• Removed when the call stops ringing or ends. <br>• The honest-limit kinds are posted only while the app is not in front. <br>• A tap posts `CallNoticeTap`, which opens the call screen. | `apps/ios/App/SimCompanion/Messages/LocalNotifier.swift` | IMPLEMENTED, BUILD_VERIFIED (CI simulator) |
| **Development toggles** in PhoneView's menu: <br>• switch 1 (new; it reads "Not available" under NF-1 (e)); <br>• switch 2 (existing, now disabled while switch 1 is off). | `apps/ios/App/SimCompanion/Calls/PhoneView.swift` | IMPLEMENTED, BUILD_VERIFIED (CI simulator) |
| **Calls from the Phone app**: <br>• `.onContinueUserActivity(INStartCallIntent)` placed after the `scenePhase` hook. <br>• `CallIntentRoute` reads `activity.interaction?.intent` and runs the parser. <br>• An emergency number goes to `UIApplication.open(tel:)`. <br>• A confirmation dialog names each Android SIM ("Call with …") and has a Cancel. | `SimCompanionApp.swift`, `Calls/CallIntentRoute.swift` (new), `Calls/InCallView.swift` (`CallScreenPresenter`) | IMPLEMENTED, BUILD_VERIFIED (CI simulator) |
| **Strings**: 9 new `calls.` keys in en and fa (186 keys each). | `App/SimCompanion/{en,fa}.lproj/Localizable.strings` | IMPLEMENTED (parity checked, §4) |
| **`project.yml`**: `NSUserActivityTypes: [INStartCallIntent]` and `SRResearchDataGeneration: false`. `UIBackgroundModes` stays exactly `[audio, bluetooth-central]`, with no `voip`. | `apps/ios/project.yml` | IMPLEMENTED, BUILD_VERIFIED (CI: `build-ios.sh` printed `OK: Info.plist UIBackgroundModes = audio, bluetooth-central`) |
| **PRIVACY_DATA_MAP** rows, Unpair text and RC1 note: <br>• C3: the new keys, the legacy key removed, `sc_lab_media`. <br>• C14: the call notices. <br>• C16: <br>&nbsp;&nbsp;– whether device backups include call history is UNKNOWN; <br>&nbsp;&nbsp;– no call is mirrored; <br>&nbsp;&nbsp;– entries can show in Spotlight; <br>&nbsp;&nbsp;– Recents entries outlive Unpair; <br>&nbsp;&nbsp;– refusal log lines carry error codes. <br>• C18: the NF-1 codes. | `docs/PRIVACY_DATA_MAP.md` | DOCUMENTED |

**Not changed:**
- `Audio/**`, `SimCompanionMedia/**`, `Shell/**`, the link, pairing, secure session and transports, Android, and
  `packages/**`.
- `docs/STATE.md`, `BACKLOG.md`, `TEST_RESULTS.md` and `CLAUDE.md` were not edited. The merge of main (§7) brings in
  main's own versions of them.

## 2. D22 rules → code → tests

All the tests named below are in `apps/ios/Tests/SimCompanionPhoneTests/`. They use only fictional numbers of the
form `+1555010xxxx`.

| Rule (ADR-0010 A, Amendment 1) | Tests |
|---|---|
| Default off; with switch 1 off there is no CallKit. A ringing call is a notice, removed when it stops ringing, and the app's screen answers it. | `theDefaultPolicyIsOff`, `switchOffUsesNoCallKitAndRingsAsANoticeRemovedWhenItStopsRinging`, `theIncomingNoticeSurvivesAShortDropAndGoesAtTheGracesEnd`, `theIncomingNoticeWaitsForTheSnapshotAfterAReconnect`, `noticeIdentifiersCarryTheKindAndARefPrefixOnly` |
| Switch 1 on reports incoming calls only, once, with their capabilities. A withheld number gets no handle. A change of the switch applies only to calls that start ringing afterwards. | `aRingingIncomingCallIsReportedOnceWithItsCapabilities`, `aWithheldNumberIsReportedWithoutAHandle`, `theSwitchAppliesToCallsThatStartRingingAfterTheChange` |
| An answer ends the CallKit call by a report (`answeredElsewhere`), never by a `CXEndCallAction`. An answer on the iPhone sends only the answer, and posts the honest-limit notice. | `anAnswerOnTheIPhoneEndsTheCallKitCallByAReportAndPostsTheHonestLimit`, `anAnswerOnTheAndroidPhoneEndsTheRingWithAnsweredElsewhere`, `withTheRealClientAnAnswerHereSendsOnlyTheAnswer` |
| A decline on the iPhone sends a reject, and is not reported back. | `aDeclineOnTheIPhoneRejects`, `aDeclineThatWasSentIsNotReportedBack`, `aDeclineWhileTheLinkIsDownStopsTheRingHereOnly` |
| End reasons. | `endReasonsOfARingingCallFollowTether`, `endReasonsOfAnAnsweredCallFollowTether` |
| A call started or answered on the Android phone is never mirrored. | `callsStartedOrAnsweredOnTheAndroidPhoneAreNeverMirrored` |
| A ringing call keeps its UUID through a short reconnect (`ringReconnectGraceMs` = 10 s); the planner waits for the snapshot. Every other CallKit call ends when the session is lost. | `aRingingCallKeepsItsUUIDThroughAShortReconnect`, `aCallThatEndedDuringTheDropEndsOnceTheSnapshotSaysSo`, `aCallAnsweredOnTheAndroidPhoneDuringTheDropEndsWithAnsweredElsewhere`, `aSnapshotThatNeverComesEndsTheKeptCallAtTheGracesEnd`, `aRingingCallEndsWhenTheLinkStaysDownPastTheGrace`, `everyOtherCallKitCallEndsAtTheLossAndIsNotShownAgain`, `aCallKitResetRingsARingingCallAgainAndKeepsDialsWithoutCallKit`; `callsAreKnownOnlyOnceTheSessionsSnapshotArrived` (CommandClientTests) |
| Capabilities and actions follow `supported_actions`. | `capabilitiesFollowTheGatewaysSupportedActions`, `aCallKeptInCallKitIsToldWhenTheOfferChanges`, `userActionsBecomeCommandsOnlyWhenOffered`, `holdFromTheGatewayIsMirroredOnACallKeptInCallKit` |
| Amendment 1, the media route: <br>• A call answered here, or dialled in the app, keeps CallKit while its audio runs. <br>• It falls back if the audio does not start within `mediaStartWaitMs` (8 s), fails or stops. <br>• A dial uses CallKit only with a media route. | `aCallAnsweredHereStaysWhileItsAudioRunsAndFallsBackWhenItStops`, `audioThatNeverStartsFallsBackToTheRingOnlyBehaviour`, `audioThatFailsToStartFallsBackAtOnce`, `audioAlreadyRunningKeepsTheAnsweredCall`, `dialsGoThroughCallKitOnlyWithAMediaRoute`, `aDialWithoutCallKitIsTrackedForTheCallScreenOnly`, `aDialWithoutCallKitThatFailsIsReportedToTheApp`, `outgoingCallThroughCallKitBindsReportsProgressAndWaitsForItsAudio`, `anOutgoingCallThroughCallKitEndsWhenTheFarEndHangsUp`, `aDialThroughCallKitWithoutACallEndsInCallKit`, `endingBeforeTheCallHasARefSendsTheEndOnceBound` |
| The settings rules (§1). | `IntegrationSettingsTests`, 9 tests |
| Calls from the Phone app, including the emergency hand-off. | `StartCallIntentTests`, 7 tests: `aNumberBecomesADialRequestWhileBothSwitchesAreOn` (Persian digits included), `withTheSwitchesOffTheAppOnlyOpens`, `anEmergencyNumberGoesToThisIPhoneWhateverTheSwitchesSay`, `otherActivitiesAreNotCalls`, `noNumberOrNoDialableNumberIsIgnored`, `ignoredReasonsAreLogWordsWithoutANumber`, `theActivityTypeIsTheIntentsClassName` |

## 3. NF-1 (SC1-F7): CallKit refusals explained and survived

This was added on the coordinator's request. It is in separate commits:
- e767742: the pure plan, its tests and the mutation entries SF1–SF10.
- 177d0e0: the App glue.

Part (a) relies on the refusal log lines that came with the D22 glue in b72798f.

Status:
- The planner part is IMPLEMENTED and AUTOMATED_TEST_VERIFIED on the host.
- The App part is IMPLEMENTED and BUILD_VERIFIED by the CI simulator build; it has never been run.
- Nothing is DEVICE_VERIFIED.

| Scope | What was done | Where | Tests / mutations |
|---|---|---|---|
| **(a) Error codes in the log** | Every CALLKIT line for a refused report or transaction carries `domain=<NSError domain> code=<n>`, plus the refusal kind or the action kind: `CALLKIT incoming refused domain=… code=… kind=block_list\|do_not_disturb\|missing_voip_background_mode\|other` and `CALLKIT transaction refused action=answer\|end\|held\|dtmf\|start\|held_mirror domain=… code=… lost_provider=…`. No number, name or digit is logged: the planner passes only UUIDs and kinds. | `CallController.describe`, `reportIncoming` completion, `request(_:kind:…)` | not host-testable (CallKit). Read on the device (NF-1 device test). |
| **(b) A refused tap goes to the gateway, once** | `PhoneCenter.act` asks `planner.screenAction`. The tap goes through CallKit only while CallKit holds the call; otherwise it is sent directly. <br>When CallKit refuses that transaction, `onActionRefused` → `planner.screenActionRefused` hands the call_ref over exactly once. The command is then `CallKitPlanner.directRequest`: decline of a ringing call → `reject`, otherwise `end`; DTMF only for exactly one key in `0-9*#`. <br>A tap that CallKit performs and then removes is not sent again. The refusal is shown, never swallowed: <br>• a log line with its code, and `PHONE call action sent directly after a CallKit refusal`; <br>• `lastIssue` is set when the direct command, or the tap CallKit performed, cannot be done (`actionNotOffered` / `notConnected` / `invalidDigit`). | `CallKitPlanner.screenAction`, `screenActionRefused`, `isScreenTap`, `directRequest`; `PhoneCenter.act`, `sendDirect`, `screenActionRefused`, `perform` | `aTapGoesThroughCallKitOnlyWhileCallKitHoldsTheCall`, `aTapCallKitRefusedIsSentDirectlyOnce`, `aRefusedTapIsStillSentWhenCallKitLetTheCallGoMeanwhile`, `directRequestsAreOneCommandPerTap`, `withTheRealClientEachTapSendsExactlyOneCommand` (answer, hold, DTMF, end with the real `CommandClient`: four commands for four taps). SF6–SF10 |
| **(c) A refused report falls back to the notice** | `reportRefused(uuid, refusal)` releases that call's CallKit entry. If the call is still ringing, it posts the switch-off path's incoming notice for that call only; the notice is removed when the call stops ringing or ends. Two exceptions: <br>• `filteredByBlockList` (the person's own block list): nothing rings. <br>• `filteredByDoNotDisturb`: the notice is posted, and Focus applies to it like any notification. | `CallKitPlanner.reportRefused`; `CallController.refusal`; `PhoneCenter.reportRefused` | `aRefusedReportBecomesTheIncomingNoticeForThatCall`, `aReportRefusedByThePersonsBlockListRingsNowhere`, `aRefusedReportOfACallThatStoppedRingingPostsNothing`. SF1, SF2 |
| **(d) The icon on the call screen** | `iconTemplateImageData`: a SIM-card outline drawn in code, 40×40 pt. It is a placeholder until the brand (D01). | `CallController.configuration(recents:)`, `iconTemplate` | not host-testable; check on the device (T1). |
| **(e) A missing VoIP mode** | When a report or a transaction fails with `CXErrorDomain` / `CXError.Code.missingVoIPBackgroundMode`: <br>• `markCallKitUnavailable` and `reportRefused` set `callKitUnavailable` (in memory, for this process). <br>• `ringsInCallKit` and `dialsThroughCallKit` turn false, so the following calls ring as notices and dials go direct. <br>• Switch 1 shows "iPhone call screen: Not available" and is disabled; the person's stored choice is unchanged. <br>No `voip` mode is added: `project.yml` keeps exactly `audio`, `bluetooth-central`, and the `build-ios.sh` check is unchanged. | `CallKitPlanner.ringsInCallKit`, `dialsThroughCallKit`, `markCallKitUnavailable`; `PhoneCenter.systemCallScreenAvailable`; `PhoneView` | `aMissingVoIPModeMakesCallKitUnavailableForTheCallsThatFollow`. SF3–SF5 |

NF-1 deviation:
- **Notification level.** NATIVE-FEEL.md asks for the incoming notice to be **Time Sensitive**. The D22 task asked for
  normal level, and Time Sensitive needs the `com.apple.developer.usernotifications.time-sensitive` capability in
  signing. The notice is therefore posted at normal level (`.active`).
- **Owner action.** Moving to Time Sensitive is a one-line change plus the capability; that is an owner or signing
  decision (open question 2, §6).

NF-1 device test, with the owner, as NATIVE-FEEL.md lists it (not run): a consenting line, the app in front and then
in the background.
- Three incoming calls, with the logged error codes.
- Answer, hold, DTMF and end from the app's screen, each reaching the gateway once.
- The ring latency.
- A5's ringtone questions.

## 4. Commands and real results

All commands below were run in this container. Results are copied from their output.

**1. `cd apps/ios && swift build`, on 91378e2, Swift 6.4.3.** It printed:

```
Build complete! (1.62 secs)
```

**2. `cd apps/ios && swift test`, on 91378e2.** The command exited with 0 and took `real 0m23.730s`. It printed:

```
✔ Test run with 269 tests in 25 suites passed after 13.522 seconds.
✔ Test run with 200 tests in 18 suites passed after 2.058 seconds.
✔ Test run with 23 tests in 5 suites passed after 3.004 seconds.
✔ Test run with 11 tests in 1 suite passed after 0.008 seconds.
✔ Test run with 27 tests in 1 suite passed after 0.123 seconds.
```

**3. `swift test --filter <suite>`, on 91378e2.** Each run exited with 0.

| Suite | Result |
|---|---|
| `CallKitPlannerTests` | `Test run with 48 tests in 1 suite passed` |
| `IntegrationSettingsTests` | `Test run with 9 tests in 1 suite passed` |
| `StartCallIntentTests` | `Test run with 7 tests in 1 suite passed` |
| `CommandClientTests` | `Test run with 27 tests in 1 suite passed` |

**4. `scripts/test-protocol.sh`, on 177d0e0** (the same `apps/ios` and `packages` as 91378e2). It took `real 4m44.617s`
and exited with 0.
- Vector freshness: OK (framing 39, envelope 114 cases and 120 steps, negotiation 25, pairing, catalogue 231, SF1 mappers).
- Kotlin `:protocol` and `:core` passed.
- Swift: OK, with the same five `Test run … passed` lines as command 2 (269, 200, 23, 11, 27).
- Differential, as printed:
  ```
  differential: 4041 checks, 0 failures; byte-identical encodings across producers (informational): 334/334
  ```

**5. The App syntax check.** This only checks syntax: no type checking and no Apple frameworks, so it is no evidence
of a build. Command, on 91378e2:

```
/root/swift-6.4.3/usr/bin/swiftc -parse <file>
```

It returned `parse ok` for all 7 files:
- `Calls/CallController.swift`
- `Calls/PhoneCenter.swift`
- `Calls/PhoneView.swift`
- `Calls/InCallView.swift`
- `Calls/CallIntentRoute.swift`
- `Messages/LocalNotifier.swift`
- `SimCompanionApp.swift`

**6. String parity, en and fa.** A scratch script compared the keys and the format specifiers per key, and parsed
every line. It printed:

```
keys en=186 fa=186 OK
```

**7. The mutation targets.** On 91378e2, `bash -n scripts/mutation-smoke.sh` passed. A scratch script then counted
each target of S44–S46, SD1–SD24 and SF1–SF10 in its file, after bash unescaping. It printed:

```
checked 37 ok
```

Every target occurs exactly once.

**8. The mutation subset.** This ran in a clean clone at 177d0e0, not in the worktree.
- The script was `scripts/mutation-smoke.sh` itself, made into a copy whose `MUTATIONS` array holds only the 37
  entries of this branch, S44–S46, SD1–SD24 and SF1–SF10, by a scratch `make_subset.py`. The copy's baseline runs only
  `swift_suite`, the one suite these entries use; everything else is the script's own code.
- Command: `bash mutation-subset.sh --json mutation-subset.json`. It exited with 0 and took `real 18m51.637s`.
- It printed:
  ```
  == Baseline (unmutated worktree at 177d0e0075aa)
     swift_suite: pass
  S44 (swift_suite): caught=true reverted=true
  … (the same for each entry) …
  SF10 (swift_suite): caught=true reverted=true
  main working tree unchanged: true
  ```
- The JSON (`simcompanion-mutation-smoke` v1, commit 177d0e0075aa87859c46a1b5f921d47a768a5e5e) shows 37 of 37
  entries applied, caught and reverted, and none survived.
- The merge at 91378e2 changed none of the mutated files. The entries' targets were checked again there
  (command 7).

**9. The branch CI on push.** Run 47707214659 ran on 91378e2. It was read with `gh run view 47707214659 --json
headSha,conclusion,jobs` and `gh run view --job 146264428301 --log`.
- The conclusion was `success`, with all three jobs `success`:
  - iOS xcframework, Swift tests on macOS, simulator build;
  - host tests;
  - Android debug build, unit tests, lint.
- In the iOS job, all steps passed. That covers XcodeGen, the Swift package tests on macOS
  (`✔ Test run with 530 tests in 50 suites passed after 15.112 seconds.`) and `iOS simulator build (Debug,
  unsigned)` on `Xcode 26.6 Build version 17F113` (the script warns that it differs from the pinned 27.2).
- The build printed:
  ```
  ** BUILD SUCCEEDED **
  OK: Info.plist UIBackgroundModes = audio, bluetooth-central; NSMicrophoneUsageDescription present
  ```
- The job printed three warnings, none in the changed files: two in `COpus` C sources, and one from
  `appintentsmetadataprocessor` ("No AppIntents.framework dependency found").

**Not run here:**
- the full `scripts/mutation-smoke.sh`: only the subset of command 8 was run;
- the Kotlin and Android builds beyond `test-protocol.sh`: this branch does not touch Android;
- `scripts/build-ios.sh`, Xcode and XcodeGen, locally: they need a Mac (the CI ran them, command 9);
- every device test.

## 5. What Linux could not check, and what the Mac and the phones must check

**Linux could not compile the App glue.** The branch CI did (command 9): the simulator build succeeded on Xcode 26.6,
and the Info.plist background-mode check passed.

**Still open on the Mac:**
- The build on the pinned Xcode 27.2, and a signed device build.
- The built Info.plist holds `NSUserActivityTypes` = `[INStartCallIntent]` and `SRResearchDataGeneration` = NO. This
  was not checked: `build-ios.sh` checks only the background modes and the microphone string.
- The icon template renders as intended (`UIGraphicsImageRenderer` in a static initializer; seen only on a device,
  T1).

**On the phones, with the owner** (ADR-0010 "Device tests before a switch is offered"):
- T1–T8 and T13–T16 for switches 1 and 2. T9–T12 are about contacts and belong to the other branch.
- The NF-1 device test (§3).
- The switch-off path:
  - an incoming call shows as a notice;
  - the notice goes away when the caller hangs up (T13);
  - a tap on it opens the call screen.
- From Recents: the `INStartCallIntent` path, the confirmation naming the SIM, and an emergency number opening the
  iPhone's own Phone app.
- None of this has been run.

## 6. Deviations and open questions

**Deviations:**
1. **The media route is a DEBUG launch argument.** `sc_lab_media`, read from `UserDefaults`, is false in Release.
   Engine state is followed through the MEDIA log lines of the existing media coordinator, because `Audio/**` and
   `SimCompanionMedia/**` could not be touched. When the media workstream exposes a real "audio running" signal,
   `PhoneCenter.mediaLine` should be replaced by it.
2. **Emergency numbers go to `tel:` whatever the switches say**, so a tap on one is never left without a way to call.
   The emergency list in `CallIntentRoute.isEmergency` is a copy of the UI branch's `EmergencyNumbers` (not on main).
   It should be replaced by that type once the shell lands.
3. **An answer on the Android phone also ends the CallKit call when there is a media route.** The planner cannot hear
   that call's audio on the iPhone.
4. **Answer and decline while the link is down.** An answer fails. A decline is fulfilled locally (the ring stops
   here only) and nothing is sent.
5. **`CommandClient.callsKnown`** (SimCompanionCommands) was added. It was needed to keep a ringing call through a
   reconnect without reading the empty list before the snapshot as "ended".
6. **The legacy key is removed once `PhoneCenter` runs with protected data available** (since the review, §8; at
   619477c it was removed when `PhoneCenter` was created, possibly before the first unlock). In debug builds
   `PhoneCenter` starts at process start, through the link service. A Release build has no PhoneCenter today, and so
   nothing that reads the key.
7. **The parser lives in SimCompanionPhone**, not SimCompanionShell: the shell is not on main.
8. **The confirmation sheet lives in `CallScreenPresenter`.** The shell's `ShellCallPresenter` needs the same
   modifier when the UI branch lands.
9. **The `CXProvider` is still created at process start with switch 1 off.** No call is reported then. Creating it
   lazily, when switch 1 turns on, is possible but touches more of `PhoneCenter`.
10. **`callKitUnavailable` is kept in memory only.** It is learnt again in each process, on the first refusal.
11. **The notification level is normal, not Time Sensitive** (§3).
12. **The refusal is shown** through:
    - the log line with its code, plus the direct send;
    - `lastIssue`, only when the tap then cannot be done. A tap that succeeds through the direct path shows no extra
      message.
13. **A race on the lab path only.** Between `startOutgoing` and the `perform` of `CXStartCallAction`, `followScreen`
    may briefly not find the dial. This existed before the change.

**Open questions:**
1. Should switch 1 create the `CXProvider` lazily (deviation 9)?
2. Should the incoming notice be Time Sensitive (needs the capability), or stay at normal level?
3. Should `callKitUnavailable` be remembered across launches, for example until the next app update?

## 7. Merge notes for the coordinator

**The DEV-UI contract on `claude/ws-u-ui-ios`.** These files are hashed there and changed here, so their hashes must
be updated at the merge:
- `PhoneView.swift`, `InCallView.swift`, and the en and fa `Localizable.strings`;
- `SimCompanionApp.swift` is anchored: the `scenePhase` hook stays first, and `.onContinueUserActivity` follows it;
- `project.yml` gains two Info keys.

**`claude/d22-contacts`.** It touches the same files: the PRIVACY_DATA_MAP C3 row, `PhoneCenter.swift` and
`project.yml`. Expect small textual conflicts.

**`origin/main` b85d5bd was merged in at 91378e2.** Its SIM-CONTROL-1 record changed the status cells of
PRIVACY_DATA_MAP C13, C14, C16 and C18, which this branch also changed. The resolution:
- C13 is taken from main.
- C14, C16 and C18 keep the D22 and NF-1 text and take main's device facts. The D22 and NF-1 parts are marked as never
  device-run.
- `mutation-smoke.sh` merged without a conflict: PZ4–PZ20 come from main, and SD and SF from here.

**Commits** (oldest first):

| Commit | What |
|---|---|
| ad411b3 | `callsKnown` |
| a4daa9b | switches and the planner |
| f956a75 | the intent parser |
| e212b42 | mutation entries SD1–SD24 |
| e767742 | NF-1 planner |
| b72798f | D22 App glue and PRIVACY_DATA_MAP |
| 177d0e0 | NF-1 App glue |
| 91378e2 | merge of main |
| 619477c | this record |
| 8d3b231 … f871176 | the review fixes (§8) |

## 8. Review of 619477c: findings and fixes

An independent review of 619477c found no blocker, 3 MAJOR and 5 MINOR findings, 4 nits and a test gap. Each is fixed
on this branch as below. Nothing went to main and nothing ran on a device.

| Finding | Fix | Pinned by |
|---|---|---|
| **MAJOR 1.** The switches were read once at process start, which can be before the first unlock (EV-B04-BG-3 B9): both then read as off for the whole process, and `removeLegacyValues()` wrote UserDefaults before the unlock. | `SwitchFollower` (SimCompanionPhone) reads the switches again and reports a change: at start, at every `commandsChanged`, on `protectedDataDidBecomeAvailable`, and when the person changes one. `PhoneCenter` applies a change to the planner's policy and to Recents. The legacy value is removed only once `isProtectedDataAvailable` is true. The planner and CallKit start at the privacy default (off). | `theSwitchesAreReadAgainAndTheLegacyValueWaitsForProtectedData`; SR4, SR5 |
| **MAJOR 2.** The reconnect grace ended a ringing CallKit call or the incoming notice only from a later `sessionLost`, driven by the 1 s tick, which stops when iOS suspends the app. | `sessionLost(nowMs:canWait:)`: the grace runs only while the app is not in the background. A loss in the background ends every CallKit call and removes every call notice at once, and so does the app going to the background during the grace (`didEnterBackgroundNotification` runs `commandsChanged`). **No `beginBackgroundTask`:** iOS may end that task early or refuse it, so the stale ring could still stay; ending at once is always correct and simpler. The cost: a short drop while the app is in the background ends the CallKit ring, and the call is shown again from the snapshot after the reconnect (as main did for every call). | `aLossInTheBackgroundEndsTheRingAndTheNoticeAtOnce`; SR6 |
| **MAJOR 3.** The Recents call-back very likely never dialled: the dialog's binding cleared `phoneAppCall` before the button's action. | `confirmationDialog(…, presenting: phone.phoneAppCall)`; the number goes into the action, `confirmPhoneAppCall(_ number:sim:)`. | Not host-testable (SwiftUI). Built by CI only; never run. |
| **MINOR 4.** A call declined on the iPhone but answered on Android stayed a CallKit call (`hasCalls`, `needsClock`, taps routed to CallKit). | `perform` releases the call once a user end with a call_ref is fulfilled. | `aFulfilledDeclineLetsTheCallGoEvenIfTheAndroidPhoneAnswersIt`; SR7 |
| **MINOR 5.** A tap was lost when CallKit performed it after the planner let the call go. | `userAction` keeps the tap when the entry is missing; `perform` then sends its command directly. | `aTapCallKitPerformsAfterThePlanLetTheCallGoIsSentDirectly`; SR8 |
| **MINOR 6.** A refused tap's command used the status at refusal time (a Decline refused after an answer on Android sent `end`). | `screenTap` computes the command at tap time and stores it with the tap. | `aRefusedDeclineStillRejectsWhenTheAndroidPhoneAnsweredMeanwhile`; SR9 |
| **MINOR 7.** A failed CallKit answer kept a planner entry iOS may have dropped. | The entry is released, the call is reported ended (`failed`), and the incoming notice is posted while it rings, or once the call is known again (`noticeOwed`, at most 16). The App applies these steps after CallKit has the action's result. | `aFailedAnswerLetsTheCallGoAndRingsAsTheNotice`, `aRefusedReportWhileTheLinkIsDownRingsAsTheNoticeOnceTheCallIsKnown`; SR10, SR11 |
| **MINOR 8.** Call notices outlived the process. | At start and when the session's call snapshot arrives, `LocalNotifier.removeStaleCalls` removes the delivered `call-` notices the plan does not hold (`CallNoticeKind.staleIdentifiers`, `postedNoticeIdentifiers`). SMS and missed-call notices stay. | `staleCallNoticesAreTheOnesThePlanDoesNotHold`; SR12 |
| **Nit.** `cancelDialling` on a CallKit dial was not recorded as a tap. | `cancelDial()` records it; a refused end of a dial is sent directly once bound, else the dial ends as failed. | `cancellingACallKitDialIsATapLikeTheOthers`; SR14 |
| **Nit.** The ringing check in the refused report was not pinned (the review cited PhoneCenter.swift:482; the check was at CallKitPlanner.swift:482). | Pinned. | `aRefusedReportPostsTheNoticeOnlyWhileTheCallRings`; SR1 (M1) |
| **Nit.** A refused report could flash a notice for a call just answered directly. | No notice for a call whose answer was sent (`answerSent`, at most 16). | `aRefusedReportPostsNoNoticeForACallAnsweredMeanwhile`; SR13 |
| **Nit.** `isEmergency` accepts ASCII digits only. | Documented: it receives `PhoneFormat.dialString` output, where Persian and Arabic-Indic digits are already ASCII; the gateway refuses emergency numbers as well. | `anEmergencyNumberInPersianOrArabicIndicDigitsReachesTheRuleAsASCII` |
| **Tests.** The App glue was untested, and `withTheRealClientEachTapSendsExactlyOneCommand` re-implemented the chain. | The decisions moved into `CallKitPlanner`: `screenTap`, `screenTapRefused`, `cancelDial` (`TapOutcome`), `perform` (`ActionOutcome`, including the issue shown for a tap), `CallKitErrorCodes` (for `CallController.refusal`), `CallNoticeKind.postsWhileAppInFront` (for `postCallNotice`). The App only executes. The test now drives the real chain with the real `CommandClient`. | `withTheRealClientEachTapSendsExactlyOneCommand`, `aTapThatCannotBeDoneIsShown`, `refusalsAreReadFromTheirOwnDomainOnly`, `onlyTheRingIsPostedWhileTheAppIsInFront`; SR15, SR16, SR17 |
| **Surviving mutants M4, M6.** | Pinned. | `aRefusedReportWhileTheLinkIsDownRingsAsTheNoticeOnceTheCallIsKnown` (SR2, M4); `aDialCancelledBeforeItConnectedEndsAsFailed` (SR3, M6) |

**Names that changed since §3 (b).** `screenAction` became `screenTap`, `screenActionRefused` became
`screenTapRefused`, and `PhoneCenter.sendDirect` is gone: the planner sends through the closure it is given. The rule
in §3 (b) is unchanged, except that the command is now fixed at the tap (MINOR 6).

**App side, not host-testable.** `PhoneCenter` holds the client's change reports while a planner call sends
(`withHeldChanges`, as `placeDial` does): `CommandClient.onChange` runs `commandsChanged` synchronously, which would
otherwise enter the planner during its own mutation. The App files were checked here with `swiftc -parse` only; the
branch CI compiled them (below).

**Limits.**
- MAJOR 1 relies on UserDefaults returning the stored values once protected data is available in the same process.
  This is not checked on a device.
- MAJOR 2: whether a Bluetooth loss in the background reaches `commandsChanged` before iOS suspends the app is
  device behaviour (EV-B04-BG-3). If it does not, the CallKit ring ends when the app next runs.
- MAJOR 3, the observers, `withHeldChanges` and `removeStaleCalls` are App code: built, never run.

**Commits** (oldest first, after 619477c):

| Commit | What |
|---|---|
| 8d3b231 | MAJOR 1, pure part: `SwitchFollower` |
| 488205a | MAJOR 2 and MINOR 4–8, pure parts, the nits, and the tap chain moved into the planner |
| 2ca642c | The App glue for all of these, MAJOR 3, and PRIVACY_DATA_MAP C3 and C14 |
| ff38a4e | The `isEmergency` nit |
| f871176 | Mutation entries SR1–SR17; SF6 and SF8 retargeted to the new tap code |
| (next) | this record |

The App target builds only from 2ca642c on, because 488205a changes the planner API that the App uses.

### Commands and real results for the review fixes

All commands were run in this container, except the CI (command 6). Results are copied from their output.

**1. Pre-check of the new and retargeted mutation entries, on the working tree before the commits** (a scratch copy of
`apps/ios`; each mutant built, then `swift test --filter 'CallKitPlannerTests|IntegrationSettingsTests'`). It took
`real 5m17.146s`. All 19 entries (SF6, SF8, SR1–SR17) built and were caught. For each, at least one named test
failed. For example:
```
SR6 caught 2 aLossInTheBackgroundEndsTheRingAndTheNoticeAtOnce() failed after 0.018 se…
SR8 caught 2 aTapCallKitPerformsAfterThePlanLetTheCallGoIsSentDirectly() failed after …
SR17 caught 2 aTapThatCannotBeDoneIsShown() failed after 0.019 seconds with 2 issues.…
```

**2. `swift test --filter 'CallKitPlannerTests|IntegrationSettingsTests|StartCallIntentTests'`, same tree.** It exited
with 0:
```
✔ Test run with 80 tests in 3 suites passed after 0.014 seconds.
```
That is 62 planner tests (48 before), 10 settings tests (9 before) and 8 intent tests (7 before).

**3. `cd apps/ios && swift test`, same tree, Swift 6.4.3.** It exited with 0 and took `real 0m23.729s`:
```
✔ Test run with 269 tests in 25 suites passed after 12.869 seconds.
✔ Test run with 216 tests in 18 suites passed after 2.000 seconds.
✔ Test run with 23 tests in 5 suites passed after 3.162 seconds.
✔ Test run with 11 tests in 1 suite passed after 0.008 seconds.
✔ Test run with 27 tests in 1 suite passed after 0.118 seconds.
```

**4. `swiftc -parse` on the changed App files** (`PhoneCenter.swift`, `CallController.swift`, `InCallView.swift`,
`CallIntentRoute.swift`, `LocalNotifier.swift`): `parse ok` for each. This is a syntax check only.

**5. `scripts/test-protocol.sh`, on f871176.** It exited with 0 and took `real 2m34.844s`.
- Vector freshness: OK (framing 39, envelope 114 cases and 120 steps, negotiation 25, pairing, catalogue 231, SF1
  mappers, Swift generated code).
- Kotlin `:protocol` and `:core` passed.
- Swift: the same five `Test run … passed` lines as command 3 (269, 216, 23, 11, 27).
- Differential, as printed:
  ```
  differential: 4041 checks, 0 failures; byte-identical encodings across producers (informational): 334/334
  ```

**6. The branch CI on push: run 47712805202 on f871176.** Read with `gh run view 47712805202 --json
headSha,conclusion,jobs` and `gh run view --job 146282175106 --log`.
- The conclusion was `success`, with all three jobs `success` (iOS; host tests; Android).
- In the iOS job:
  - Swift package tests on macOS: `✔ Test run with 546 tests in 50 suites passed after 12.035 seconds.`
  - `iOS simulator build (Debug, unsigned)` on `Xcode 26.6 Build version 17F113` (the script warns that it differs
    from the pinned 27.2) printed:
    ```
    ** BUILD SUCCEEDED **
    OK: Info.plist UIBackgroundModes = audio, bluetooth-central; NSMicrophoneUsageDescription present
    ```
  - The three warnings were the same as at 91378e2, none in a changed file: two in `COpus` C sources and one from
    `appintentsmetadataprocessor`.
- So the App glue of the review is **BUILD_VERIFIED** (CI simulator build), never run.

**7. Mutation entries from a clean clone of f871176.** `git clone` of the branch into a scratch directory, `git
checkout f871176`. A copy of the clone's `scripts/mutation-smoke.sh` was made whose `MUTATIONS` array holds only S44–S46,
SD1–SD24, SF1–SF10 and SR1–SR17 (54 entries), and whose baseline runs only `swift_suite` (the one suite these entries
use); everything else is the script's own code. Command: `bash mutation-subset-rv.sh --json mutation-subset-rv.json`,
run in the clone. It exited with 0 and took `real 32m8.418s`. It printed:
```
== Baseline (unmutated worktree at f87117631144)
   swift_suite: pass
   S44 (swift_suite): caught=true reverted=true
   …
   SR17 (swift_suite): caught=true reverted=true
main working tree unchanged: true
```
- 54 `caught=true reverted=true` lines.
- The JSON (`simcompanion-mutation-smoke` v1, commit f8711763114477e5559c5dc86031db588418aa8a) shows 54 of 54 entries
  applied, caught and reverted, and none survived.
- That includes SR1–SR3, the reviewer's surviving mutants M1, M4 and M6.

**Not run here:** the full `scripts/mutation-smoke.sh` (only the subset of command 7), Xcode locally, and every device
test.
