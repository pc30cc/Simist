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
- **`zsh scripts/mac/zsh-self-test.zsh`** covered the older run scripts only; since the review fixes (§6) it has one
  case for `lk1-battery-readback.sh` (its first copy), nothing for its later steps.
- **The full mutation smoke** was not run (see §3).
- `docs/TEST_PLAN`, `CLAUDE.md` commands, STATE, BACKLOG and TEST_RESULTS are left to the coordinator.

## 6. Review fixes

Commits 286aa11 (report), dd51239 (read-back and its zsh self-test case), 4fea6e8 (gateway), 20c20e3 (iPhone Kit),
80aeae6 (mutation entries), f6bd253 (docs: PRIVACY_DATA_MAP G20, G32, T5; this section) and the commit that adds the
CI row below. Same session: Linux
container, 2026-12-07, no Mac, no phone, no adb. Not touched: the timed series, permissions, protocol, keys, timers,
link rules. Records stay typed, fixtures synthetic. Each fix has a test or self-test case. The case fails without the
fix: shown by planting the mutation in the last column (each one caught, see the commands below).

| Finding | Fix | Test | Mutation |
|---|---|---|---|
| 1. The merge ignored `queued`/`lost` | `merge_dumps` reads `queued` and `lost` from the begin line of the dump it takes. If either is above 0, the status is `incomplete`, with a reason naming both. The merged file carries both, and C2 fails on them in the merged-file path too | self-test "dump queued/lost": queued only and lost only, through the merge and through `main` plus the report (C2 false, the detail names queued/lost) | PH11, PH12 |
| 2. The read-back's `copy()` trusted `adb exec-out` (stderr merged in, exit 0) | `copy()` keeps a file only when its first byte is `{`. Otherwise it prints the first line (printable characters only, terminal only), deletes the file and logs `copy …: no history`. An R1 without a history logs `BLOCKED: no gateway history on <pkg>` and exits 3. An R2 without one is logged, and the report's C3 fails. The series copy gets the same check. Return codes now come from `${pipestatus}` (sha256, ring) | `zsh-self-test.zsh`: a stub adb (`SC_ADB`) gives three run-as/cat error texts and then nothing. Each case exits 3, keeps no R1 file and logs both lines. A real record is kept, with its byte count. The old `copy()` fails 5 of these checks | PH22 |
| 3. Gateway `cap` records were not used | Events after the `cap` record get the verdict `history capped (… cap came before this event: not judged)` and `history_capped`. A missing fire after a hard cap gets the same verdict. C3 fails with `the gateway history was capped (<level> cap at i=N): the events after it are not judged`. C5 skips ring lines after a hard cap | self-test "gateway cap" (soft and hard) | PH13, PH14 |
| 4. The ring copy held whole `SCLinkTest` lines | New mode `lk1-battery-report.py --ring-filter` (stdin to stdout). It keeps only the four SYNTH forms C5 reads (queued, acked, not acked, not sent) and cuts each line after its form, so a reason text is dropped. The read-back pipes `logcat -d -v epoch -s SCLinkTest:I` through it. C8 fails on a ring line the filter would not keep unchanged. PRIVACY_DATA_MAP T5 says exactly this, and lists what C8 scans | self-test "ring filter" (subprocess, the expected cut lines); an unfiltered ring line fails C8 | PH15, PH16 |
| 5a. The `onLogLine` catch had no test | `DebugSyntheticRun` gains an internal constructor (store and background runner injected). Test: a throwing store never throws into the logging caller, and the `Log.w` line is written | `DebugSyntheticRunTest.aThrowingHistoryNeverThrowsIntoTheLoggingCaller` | KH19 |
| 5b. `onLaunch` could throw into `MainActivity` | `try`/`catch (RuntimeException)` around the new history. It writes `Log.w … "SYNTH history: no new history (<class>)"` and never rethrows | `DebugSyntheticRunTest.aThrowingNewHistoryNeverThrowsIntoTheLaunch` | KH20 |
| 5c. The iPhone missing-file case had no test | `MemorySyntheticRunStore(creatable:)`: without a file, `open()` gives (0, 0) and `append` fails. Test: 1 recv and 66 `pd` before the file can be made, so 64 records wait and 3 are lost. Once the file can be made, the next record flushes all: 65 lines, with `gap{lost:3}` at i=64 | `beforeTheFirstUnlockWithoutAFileRecordsWaitAndAreFlushedWithTheirGap` | SH8 |
| Nit: all inputs missing | The report exits 3 `BLOCKED` when there is no R1, no R2 and no iPhone line, and writes no file | self-test "BLOCKED exits" | PH19 |
| Nit: `--merge-ios-dump` without its input | Exits 3 `BLOCKED` when LOG_DIR or the capture is missing | self-test "BLOCKED exits" | PH20 |
| Nit: a schema-invalid record crashed the report | A record that does not validate fails C1 and is left out of the analysis. A queued send must carry `seq`, `gw_t` and `session_ms`, and an acked ack `after_ms`. The delivered file's types are checked, and a broken file fails C2 | self-test "schema-invalid records" (gw send without `res`, iPhone recv with `pct` as a string, queued send without `session_ms`, broken delivered file) | PH18, PH21 |
| Nit: a torn iPhone dump line asked for dumps forever | A numbered payload that is not one `{…}` record counts as torn. When an index is still torn after 3 dumps (the read-back's tries), the status is `torn` and the merge exits 1. Fewer dumps give `incomplete` (exit 4), and a later whole copy gives `complete` | self-test "torn record" (×1, ×3, cut+cut+whole, and the exits through `main`) | PH17 |
| Nit: a failed rotation reset the current file | Kotlin `RunHistory.rotate()` returns null on a store failure and keeps the count, bytes and caps. `GatewayRunRecorder.newHistory()` then writes no `begin` and logs `SYNTH history new failed (the file was not rotated)`. Swift `newHistory` is the same: `guard store.rotate() else { failed(); return previous }` | `RunHistoryTest.aFailedRotateKeepsTheCurrentFileItsIndexAndItsCaps`, `GatewayRunRecorderTest.aNewHistoryThatCannotRotateWritesNoBeginAndSaysSo`, Swift `aNewHistoryThatCannotRotateKeepsTheCurrentFileAndItsIndex` | KH21, SH9 |
| Nit: G32 lacked `boot_w` | G32: `proc (version code, boot_w: …)` | (doc) | none |
| Nit: `grep -c` on a missing S2 log | `ends=$(grep -c … 2>/dev/null)`, then `(( ${ends:-0} >= try ))`. Before, zsh stopped with `bad math expression: operand expected at '>= try '` (checked by hand) | none (a later step of the read-back; the zsh self-test covers only its first copy) | none |

Commands, on code commit 80aeae6 (the docs commit changes no code), in this container:

| # | Command | Result |
|---|---|---|
| R1 | `ANDROID_HOME=/root/android-sdk GRADLE_OPTS=-Dorg.gradle.workers.max=2 scripts/test-protocol.sh` | exit 0 (185 s). Vectors up to date. The media gate is unchanged from main: `GATE: FAIL (13 bounds): U7 is not started`, `matches the pinned output`. Kotlin (from the XML): `:protocol` 774, `:core` 109, `:synthrun` 26 tests (24 before), 0 failures. Swift: 284/26, 251/24, 76/11, **32 tests in 2 suites** (30 before), 27/1, all passed. `differential: 4101 checks, 0 failures`; the selftests say `detected` |
| R2 | `cd apps/android && ANDROID_HOME=/root/android-sdk GRADLE_OPTS=-Dorg.gradle.workers.max=2 ./gradlew --no-daemon -q :synthrun:test :app:testDevelopmentDebugUnitTest :app:testLabDebugUnitTest` | exit 0 (126 s). From the XML: `:synthrun` 26, developmentDebug 456 (454 before), labDebug 474 (472 before); 0 failures, 0 errors, 0 skipped |
| R3 | `ANDROID_HOME=/root/android-sdk GRADLE_OPTS=-Dorg.gradle.workers.max=2 scripts/check-lab-isolation.sh` | exit 0: `LAB ISOLATION: OK (no lab/helper/app_process/hidden-API symbols and no INTERNET in: developmentDebug developmentRelease; INTERNET in labDebug)` |
| R4 | `ANDROID_HOME=/root/android-sdk GRADLE_OPTS=-Dorg.gradle.workers.max=2 scripts/mac/check-release-clean.sh` | exit 0: `RELEASE CLEAN: OK (no BAT-1 tooling in the release build: developmentRelease APK; debug APK holds it)` |
| R5 | `python3 -I scripts/mac/lk1-battery-report.py --self-test` | exit 0: `self-test: OK (67 checks: …, dump queued/lost, torn record, gateway cap, ring filter, schema-invalid records, BLOCKED exits; synthetic lines only)` |
| R6 | `zsh -n scripts/mac/lk1-battery-readback.sh`, `zsh -n scripts/mac/zsh-self-test.zsh`, and `zsh -n` on every zsh script in `scripts/mac` (24); `bash -n scripts/mutation-smoke.sh` | exit 0 each, no output |
| R7 | `zsh scripts/mac/zsh-self-test.zsh` | exit 0: `zsh self-test: OK (…; lk1-battery-readback.sh's first copy: run-as errors or nothing BLOCKED (exit 3) and not kept, a record kept; synthetic lines only)` |
| R8 | Parse of every MUTATIONS entry (`eval` of the array; `grep -cF` per target) | `entries: 874`, `repeated ids: none`, `bad: 0`. Each of the 17 new ids appears once, and each target is found exactly once |
| R9 | The 17 new entries from a fresh clone of 80aeae6 (a copy of `mutation-smoke.sh` keeping only these entries and the baselines of their five suites, as in §3; `TMPDIR` in the scratchpad) | exit 0 (396 s). The baseline passes for synthrun, battery_app, swift, battery_report and zsh. KH19, KH20, KH21, SH8, SH9, PH11–PH22: each `caught=true reverted=true`. `main working tree unchanged: true` |
| R10 | CI on the branch: `gh run list --branch claude/bat1-histories`, `gh run watch 47764183405 --exit-status` | Run **47764183405** on f6bd253 (the push of 286aa11 to f6bd253): **success**, all three jobs (host tests; Android debug build, unit tests, lint; iOS xcframework, Swift tests on macOS, simulator build). From its log: `self-test: OK (67 checks: …`; the `zsh self-test: OK (…` line, which includes the read-back's first-copy case; `RELEASE CLEAN: OK (…)`; Swift `Test run with 670 tests in 64 suites passed` on Linux and on macOS; `** BUILD SUCCEEDED **` for both simulator builds (Debug, unsigned) |

Not run: anything on a phone or the Mac; the full mutation smoke; the read-back's later steps (R2 copy, dump wait,
sha256, ring) with a stub adb.
