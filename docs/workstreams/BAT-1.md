# BAT-1: the battery run's debug histories, read-back and report (no timed series)

- **Branch:** `claude/bat1-histories`, from `origin/main` 92a4451. **Rules:** `docs/workstreams/README.md`.
- **Task:** the parts of `docs/lab/BAT-1-design.md` that do not depend on the owner's question Q1: the two debug-only
  histories (§4), the read-back after replug (§5) with the clocks and brackets the report needs (§6), the report
  (§7), the privacy rows, a short ADR-0009 note and the mutation entries for the new code.
- **Not in this branch: the timed series (§3.1–§3.3). Not implemented: waits for owner Q1** (design §13). No
  `SeriesAlarmReceiver`, no `AlarmManager`, no `SCHEDULE_EXACT_ALARM` or any other new permission, no arm extra, no
  `lk1-battery-start.sh`. The apps write no series record; the report reads series records from the fixture only.
- **Session:** cloud container (Linux x86_64), 2026-12-07. No Mac, no phones: nothing was installed, nothing ran on a
  device, no adb or devicectl was used. The iPhone app glue was compiled only by CI (Xcode, simulator, Debug).
- **Status words:**
  - Gateway history (`:synthrun`, `src/debug`, the tap in `LinkTestController.log()`): **IMPLEMENTED**,
    **AUTOMATED_TEST_VERIFIED on the host** (JUnit 5 and Robolectric), debug builds only.
  - iPhone history, Kit part (`SimCompanionCore/SyntheticRunHistory.swift`): **IMPLEMENTED**,
    **AUTOMATED_TEST_VERIFIED on the host** (swift-testing on Linux).
  - iPhone app glue (`SyntheticRunRecorder`, the `note()` hook, the notifier, the buttons): **IMPLEMENTED**,
    **BUILD_VERIFIED by CI's iOS simulator build** (Debug, unsigned); never run. The Release configuration of the
    iPhone app was not compiled anywhere (no Mac here; CI builds Debug only).
  - Read-back script: **IMPLEMENTED**; only its argument checks and its BLOCKED path ran (no gateway here).
  - Report: **IMPLEMENTED**, its `--self-test` passes on synthetic lines; never run on real copies.
  - Release-clean check: **IMPLEMENTED**, passes on this tree (developmentRelease APK); runs in CI.
  - **Nothing is DEVICE_VERIFIED.** No result here is device evidence or evidence for any gate.

## 1. What was built

| Item | Where | Status |
|---|---|---|
| Shared keep/drop fixture (design §4.1): rows `<side>\t<keep\|drop>\t<line>\t<record or ->`, gateway and iPhone, including both late-timer forms, the b9 subscribe time, the check code (drop), CMD lines (drop), `error: …` (drop) | `tests/fixtures/battery-history/lines.tsv` | IMPLEMENTED; read by Kotlin, Swift and Python tests |
| Records fixture (new): the records an app writes itself (`proc`, `begin`, `pw`, `pd`, `gap`, `cap`) and the series records (`proc{why:"alarm"}`, `arm`, `fire`, `next`, `end`, `stale`, `guard`, `power`, `send` refused) | `tests/fixtures/battery-history/records.tsv` | IMPLEMENTED; Kotlin and Swift check keys and key order of the written rows; the report's schema check reads all |
| FNV-1a 64 golden vector for the dump digest | `tests/fixtures/battery-history/digest-golden.txt` | IMPLEMENTED; Swift test and report self-test |
| `:synthrun` (pure JVM, `debugImplementation` only): `GatewayLineTap` (the §4.2 whitelist), `RunHistory` / `JsonLine` / `FileHistoryStore` (typed records, fixed key order, words checked by the encoder, caps 18 000 / 20 000 records or 2 MiB, 400 B per record, one previous generation, torn last line ended and counted), `GatewayRunRecorder` (`proc` before the first record, `pw` after each `send` with a seq, read on the history's own thread; `begin` at a new history), `PowerFacts` | `apps/android/synthrun/` | IMPLEMENTED, AUTOMATED_TEST_VERIFIED |
| Gateway seams in main: `SyntheticRun` / `SyntheticRunHost` / `LinkSnapshot`; `LinkTestController.syntheticRun` (null in release) fed from `log()`; `MainActivity` passes each launch to it once | `AA/src/main/.../gateway/link/SyntheticRun.kt`, `LinkTestController.kt`, `MainActivity.kt` | IMPLEMENTED, AUTOMATED_TEST_VERIFIED (LinkTestControllerTapTest, MainActivityLaunchCommandsTest) |
| Gateway debug build: `DebugSyntheticRun` (file in `noBackupFilesDir`, Android clocks, power port: Doze, screen, saver, plug, charging, %, bucket, exemption, background restriction, `Debug.isDebuggerConnected()`), the extra `sc_synthetic_history_new`; release factory returns null | `AA/src/debug/.../synthrun/`, `AA/src/release/.../synthrun/SyntheticRunFactory.kt`, `AA/build.gradle.kts` | IMPLEMENTED, AUTOMATED_TEST_VERIFIED (DebugSyntheticRunTest) |
| iPhone Kit (`#if DEBUG`): record types and encoder, `SyntheticRunLineTap` (the §4.3 whitelist and the shared link rows), `SyntheticRunHistory` (caps, the queue of 64 before the first unlock and `gap{lost}`, write failures counted, numbered dump and digest, rotation), `FileSyntheticRunStore` (Application Support, `.completeUntilFirstUserAuthentication`, excluded from backup), `SyntheticIntake` (note before post, I1), `SyntheticNotificationId`, `Fnv1a64` | `apps/ios/Sources/SimCompanionCore/SyntheticRunHistory.swift`, `apps/ios/Package.swift` | IMPLEMENTED, AUTOMATED_TEST_VERIFIED (19 tests) |
| iPhone app (`#if DEBUG`): `SyntheticRunRecorder` (Darwin clocks, protected-data observers, context reads incl. `P_TRACED`, `newHistory`, `dump` at 50 lines/s); `note()` tap; `syntheticEvent` through `SyntheticIntake`; notifier: new id, settings line, delivered list; "New test history (debug)", "Dump test history to log (debug)" and the status line | `apps/ios/App/SimCompanion/Link/` | IMPLEMENTED, BUILD_VERIFIED (CI simulator, Debug) |
| Read-back after replug (§5): R1 copy, S2 capture, end bracket, iPhone dump (≤ 3 tries, merged and checked by count and digest), R2 copy and the phone's `sha256sum`, series state if present (absent: noted as Q1), ring `-v epoch`, report | `scripts/mac/lk1-battery-readback.sh` (zsh) | IMPLEMENTED; argument checks and BLOCKED path only |
| Report (§7) with `--self-test` and `--merge-ios-dump` | `scripts/mac/lk1-battery-report.py` | IMPLEMENTED; self-test OK (47 checks) |
| Release-clean check (§9.5) | `scripts/mac/check-release-clean.sh` (bash 3.2) | IMPLEMENTED; OK on this tree; CI Android job |
| CI: report self-test and script syntax (host job); release-clean check (Android job) | `.github/workflows/ci.yml`, `docs/CI.md` | IMPLEMENTED; CI result in §4 |
| `:synthrun:test` in `scripts/test-protocol.sh` | `scripts/test-protocol.sh` | IMPLEMENTED |
| Mutation suites `synthrun_suite`, `battery_app_suite`, `battery_report_suite`; entries KH8–KH11, KH13, KH17, KH18, SH1–SH7, PH1–PH10 | `scripts/mutation-smoke.sh` | IMPLEMENTED; each caught from a fresh clone (§3) |
| Privacy rows G32, C24, T5 (new); G20, G21, C15, C18 (updated); both storage inventories | `docs/PRIVACY_DATA_MAP.md` | DOCUMENTED |
| ADR-0009 note (histories implemented, series not); design status note | `docs/adr/ADR-0009-companion-background-link.md`, `docs/lab/BAT-1-design.md` | DOCUMENTED |

**Not changed:** either `LinkDriver`, the transports, `constants.json`, the proto, LINK.md, the Keychain and Keystore
code, `CompanionLinkService`, `lk1-background-report.py`, `capture-lt1.sh`. No timer, link rule, protocol field or
key protection changed: the histories observe. `docs/STATE.md`, `BACKLOG.md`, `TEST_RESULTS.md` and `CLAUDE.md` were
not edited.

## 2. Decisions where the design left a choice, and deviations

1. **Privacy ids G32, C24, T5** (design: G26, C23, T5). D22 took G26 and C23 on main; `origin/claude/android-signin`
   uses G27–G31 (checked with `git show <branch>:docs/PRIVACY_DATA_MAP.md` over every `origin/` branch: only that
   branch uses any of G27–G35, C24–C26, T5–T6).
2. **Gateway debug wiring without Q1.** §12 step 5 put `debugImplementation(project(":synthrun"))` and
   `DebugSyntheticRun` after Q1 because they carried the receiver and the permission. Here they carry the history
   only, which observes, so they are in.
3. **A new gateway history without an arm:** `--ez sc_synthetic_history_new true` (debug builds only, once per
   launch, logged `SYNTH history new prev=N`); its first record is `begin{why:"adb", phase, state, ready_n, auth}`.
4. **`pw` after each tapped `send` with a seq** (design: at each `fire`), read on the history's own single thread,
   never the link thread. A refusal without a seq and an ack get none.
5. **`arm`'s link facts are flat fields** (`phase`, `state`, `ready_n`, `auth`): the encoder has no nested objects.
6. **`check-release-clean.sh` in bash 3.2** (design: zsh), so the CI Android job on Linux runs it; also takes
   `--ios-binary PATH` for a Release iPhone executable on the Mac (not run here).
7. **`SimCompanionCore` depends on `SimCompanionProtocol`**: the iPhone tap's state words come from
   `LinkState.allCases`, as the gateway's come from `:protocol`.
8. **`SyntheticEventNotifier`'s methods are `#if DEBUG`** inside the class (the model holds the property in every
   build; a release build keeps the class with `onLog` only). Every caller of the methods is under `#if DEBUG`.
9. **The dump** sleeps 20 ms between lines (50 lines/s) and is guarded against a second tap while one runs.
10. **Report details:** a dump is complete when it has `end` and n numbered lines; several partial dumps are merged
    by index (conflicts and digest mismatches exit 1, incomplete exits 4); the delivered list comes from the last
    dump whose delivered lines are complete. C8 (privacy scan) runs last over both histories and the report itself,
    except the report's `inputs` part (file digests) and the owner's typed answers; a hex run counts only with a
    letter in it (decimal clocks and digests are not ids). Gap classes are named for 60, 300, 900, 1800, 3600 and
    7200 s (`1m` … `120m`); any other gap is shown in seconds.
11. **Mutation ids KH17 and KH18 are new** (the controller no longer feeding the history; a new history at every
    launch); KH1–KH7, KH12 and KH14–KH16 plant bugs in the series and are not added.

## 3. Mutation entries, from a fresh clone

Fresh clone of the branch head (126f690) in the scratchpad (`git clone --branch claude/bat1-histories`), a copy of
`scripts/mutation-smoke.sh` in it (untracked) keeping only the KH/SH/PH entries and the baseline of their four suites;
`TMPDIR` set to the scratchpad so its temporary worktree went there; `ANDROID_HOME=/root/android-sdk`,
`GRADLE_OPTS=-Dorg.gradle.workers.max=2`. The script applies one entry at a time, requires its target exactly once,
runs the suite, reverts with `git checkout` and checks the worktree is clean.

Command (in the clone): `TMPDIR=<scratchpad>/bat1-tmp ANDROID_HOME=/root/android-sdk
GRADLE_OPTS=-Dorg.gradle.workers.max=2 scripts/mutation-smoke-bat1.sh --json <scratchpad>/bat1-mut-result.json`.
Output, whole (the scratchpad path shortened to `<scratchpad>`):

```
== Baseline (unmutated worktree at 126f6901271a)
   swift_suite: pass
   synthrun_suite: pass
   battery_app_suite: pass
   battery_report_suite: pass
   KH8 (synthrun_suite): caught=true reverted=true
   KH9 (synthrun_suite): caught=true reverted=true
   KH10 (synthrun_suite): caught=true reverted=true
   KH11 (synthrun_suite): caught=true reverted=true
   KH13 (synthrun_suite): caught=true reverted=true
   KH17 (battery_app_suite): caught=true reverted=true
   KH18 (battery_app_suite): caught=true reverted=true
   SH1 (swift_suite): caught=true reverted=true
   SH2 (swift_suite): caught=true reverted=true
   SH3 (swift_suite): caught=true reverted=true
   SH4 (swift_suite): caught=true reverted=true
   SH5 (swift_suite): caught=true reverted=true
   SH6 (swift_suite): caught=true reverted=true
   SH7 (swift_suite): caught=true reverted=true
   PH1 (battery_report_suite): caught=true reverted=true
   PH2 (battery_report_suite): caught=true reverted=true
   PH3 (battery_report_suite): caught=true reverted=true
   PH4 (battery_report_suite): caught=true reverted=true
   PH5 (battery_report_suite): caught=true reverted=true
   PH6 (battery_report_suite): caught=true reverted=true
   PH7 (battery_report_suite): caught=true reverted=true
   PH8 (battery_report_suite): caught=true reverted=true
   PH9 (battery_report_suite): caught=true reverted=true
   PH10 (battery_report_suite): caught=true reverted=true
main working tree unchanged: true
result: <scratchpad>/bat1-mut-result.json
exit=0
```

| Id | Planted bug | Suite (test that names it in the design, or the new one) |
|---|---|---|
| KH8 | the gateway tap lets every `LK1 ` line in | synthrun (`neitherTheCheckCodeNorCommandLinesEverEnterTheHistory`) |
| KH9 | F12's `limit fired` form dropped | synthrun (`bothLateTimerFormsAreKept`) |
| KH10 | a refusal's text kept in `why` | synthrun (`noFreeTextEverReachesARecord`) |
| KH11 | link records ignore the soft cap | synthrun (`linkRecordsStopAtTheirCapAndSeriesRecordsGoOn`) |
| KH13 | `pw.dbg` always false | synthrun (`thePowerRecordCarriesDozePlugAndDebugger`) |
| KH17 (new) | `log()` no longer feeds the history | battery_app (`logPassesEachLineToTheRunOnce`) |
| KH18 (new) | a new history at every launch | battery_app (`theNewHistoryExtraStartsANewFileOnlyWhenAsked`) |
| SH1 | the iPhone tap lets every `LK1 ` line in | swift (`noCommandPhoneOrCheckCodeLineEntersTheHistory`) |
| SH2 | records always queued | swift (`aReceiptIsAppendedAtOnceWhenTheStoreIsWritable`) |
| SH3 | queue overflow without a `gap` | swift (`beforeTheFirstUnlockRecordsWaitAndAGapCountsWhatWasLost`) |
| SH4 | digest without `\n` | swift (`theDigestMatchesTheGoldenVector`) |
| SH5 | dump numbered from 1 | swift (`aDumpNumbersEveryRecordOnceFromZero`) |
| SH6 | `post` before `note` (`defer { note(line) }`) | swift (`aReceiptIsNotedBeforeItsNotificationIsAsked`) |
| SH7 | notification id without `gw_session_ms` | swift (`notificationIdCarriesSeqAndSessionMs`) |
| PH1 | match by seq only | battery_report (collision case) |
| PH2 | C7 never fails | battery_report (planted clock error) |
| PH3 | bracket = union of intervals | battery_report (bracket case) |
| PH4 | the line's month and day dropped | battery_report (midnight case) |
| PH5 | acked without `recv` judged "not received" | battery_report (I1 case) |
| PH6 | C8 hex rule ≥ 32 | battery_report (planted id) |
| PH7 | Doze observed without idle records | battery_report (`not_exercised` case) |
| PH8 | R1-prefix check removed | battery_report (prefix case) |
| PH9 | C10 ignores `dbg` | battery_report (debugger case) |
| PH10 | `exchange_spanned_gateway_sleep` never set | battery_report (exchange case) |

A caught entry shows that the suite fails for that bug; it does not prove the code correct.

Every target occurs exactly once on the branch: a parse of all MUTATIONS entries of `scripts/mutation-smoke.sh`
(`eval` of the array, `grep -cF` per target) gave `entries: 857`, `repeated ids: none`, `bad: 0`. The full smoke
(857 entries) was not run here: a full run was going on in another clone on the same machine.

## 4. Commands and results

All on code commit 126f690 (the later commits change docs only), in this container, 2026-12-07. Each exit code is
the command's own. Gradle counts come from the result XML (old result folders removed first).

| # | Command | Result |
|---|---|---|
| 1 | `scripts/test-protocol.sh` | exit 0 (265 s). Vectors up to date; `GATE: FAIL (13 bounds): U7 is not started` and `matches the pinned output` (the media gate, unchanged from main); Kotlin from the XML: `:protocol` 774, `:core` 109, `:synthrun` 24 tests, 0 failures, 0 errors; Swift: `Test run with 284 tests in 26 suites passed`, 251/24, 76/11, **30 tests in 2 suites** (SimCompanionCoreTests: 11 before + 19 `SyntheticRunHistoryTests`), 27/1; `differential: 4101 checks, 0 failures`; selftests `detected` |
| 2 | `cd apps/android && ANDROID_HOME=/root/android-sdk GRADLE_OPTS=-Dorg.gradle.workers.max=2 ./gradlew --no-daemon -q :app:testDevelopmentDebugUnitTest :app:testLabDebugUnitTest` | exit 0 (189 s). developmentDebug 454 tests, labDebug 472 tests, 0 failures, 0 errors, 0 skipped (main at TR #214: 440 and 458). Includes `DebugSyntheticRunTest`, `LinkTestControllerTapTest`, `MainActivityLaunchCommandsTest` (with `sc_synthetic_history_new`) |
| 3 | `ANDROID_HOME=/root/android-sdk scripts/check-lab-isolation.sh` | exit 0: `LAB ISOLATION: OK (no lab/helper/app_process/hidden-API symbols and no INTERNET in: developmentDebug developmentRelease; INTERNET in labDebug)` |
| 4 | `ANDROID_HOME=/root/android-sdk GRADLE_OPTS=-Dorg.gradle.workers.max=2 scripts/mac/check-release-clean.sh` | exit 0: `RELEASE CLEAN: OK (no BAT-1 tooling in the release build: developmentRelease APK; debug APK holds it)`; `iPhone Release binary: not checked (give --ios-binary PATH on the Mac)` |
| 5 | `scripts/mac/check-release-clean.sh --bogus`; the same without `ANDROID_HOME` | exit 2 (usage); exit 3 `BLOCKED: Android SDK not found (set ANDROID_HOME or sdk.dir).` |
| 6 | `python3 -I scripts/mac/lk1-battery-report.py --self-test` | exit 0: `self-test: OK (47 checks: schema and both fixtures, digest golden vector, dump merge, base run, brackets, seq collision, clock error, midnight, outcome_missing, I1, R1 prefix, sha256, hex id, plug, debugger, no Doze, exchange sleep, wall step, iPhone reboot, few bracket events, no arm; synthetic lines only)` |
| 7 | `zsh -n scripts/mac/lk1-battery-readback.sh`; `bash -n` on `check-release-clean.sh`, `mutation-smoke.sh`, `test-protocol.sh` | exit 0 each, no output |
| 8 | `zsh scripts/mac/lk1-battery-readback.sh` with no argument, `bogus`, `20261207-120000 0`; then `SC_LOG_DIR=<scratchpad> SC_ADB=/bin/false … 20261207-120000` | exit 2, 2, 2 (usage lines); exit 3 `BLOCKED: no gateway on adb` (nothing reached a phone) |
| 9 | `zsh scripts/mac/zsh-self-test.zsh` | exit 0 (13 s): `zsh self-test: OK (…)`. No run script it covers was changed |
| 10 | Parse of every MUTATIONS entry (`eval` of the array; `grep -cF` per target) | `entries: 857`, `repeated ids: none`, `bad: 0` |
| 11 | The 24 new mutation entries from a fresh clone | all `caught=true reverted=true`, `main working tree unchanged: true`, exit 0 (§3) |
| 12 | `python3 -I -c "import yaml; yaml.safe_load(open('.github/workflows/ci.yml')); print('yaml ok')"` | `yaml ok` |
| 13 | CI on the branch | `gh run list --branch claude/bat1-histories`: run **47753790949** on 80e409d (push of 81e27be, 126f690 and 80e409d): **success**, all three jobs (host tests; Android debug build, unit tests, lint; iOS xcframework, Swift tests on macOS, simulator build). Its log shows the new steps: `self-test: OK (47 checks: …` (host job), `RELEASE CLEAN: OK (no BAT-1 tooling in the release build: developmentRelease APK; …` (Android job); Swift `Test run with 668 tests in 64 suites passed` on Linux and on macOS; `** BUILD SUCCEEDED **` for the simulator builds (Debug, unsigned; also the Contact Provider build) |

Earlier on the branch: CI run 47749660535 on e0941ff (the gateway and iPhone wiring): success, all three jobs, so the
iPhone app glue compiled in Xcode (simulator, Debug).

Not run: `:app:lintDevelopmentDebug` locally (CI ran it in row 13); the full mutation smoke; anything on a Mac or a
phone.

## 5. Not done, not run, gaps

- **The timed series (§3.1–§3.3): not implemented, waits for owner Q1.** With it: `SeriesPlan`, `SyntheticSeries`,
  `SeriesAlarmReceiver`, the debug manifest, the exact-alarm permission, the arm extra and state file, `sendOne` /
  `sendOneSyntheticEvent` and their tests (`SeriesAlarmReceiverTest`, `MainActivitySeriesExtrasTest`, the
  `SyntheticEventSenderTest` cases), `lk1-battery-start.sh`, the MESSAGES §10a note, mutation entries KH1–KH7, KH12,
  KH14–KH16. Until then a battery run has no wake-timed events; the read-back notes the missing series state.
- **Nothing ran on a phone or the Mac:** no install, no adb, no devicectl, no Mac build. The read-back script and the
  report have never seen real copies. The 50 lines/s dump through the live relay, the protected-data observers, the
  `P_TRACED` read, the file protection and backup exclusion on a device, the gateway's power reads on Android 17 and
  the `run-as` copy are all untested on a device.
- **iPhone Release configuration not compiled** (CI builds Debug only; no Mac here). `check-release-clean.sh
  --ios-binary PATH` is the check for it on the Mac.
- **`zsh scripts/mac/zsh-self-test.zsh`** covers the older run scripts only; it has no case for
  `lk1-battery-readback.sh`.
- **The full mutation smoke** was not run (see §3).
- `docs/TEST_PLAN`, `CLAUDE.md` commands, STATE, BACKLOG and TEST_RESULTS are left to the coordinator.
