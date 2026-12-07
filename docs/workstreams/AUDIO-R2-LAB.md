# AUDIO-R2-LAB — audio r2 units U2 (lab bridge), U8 (LAB-001 media step, G2-MEDIA procedure) and U5 (gateway timing)

- **Branch:** `claude/audio-r2-lab`, from `main` 2531fc5. The other units of the reviewed plan are elsewhere: U1, U3,
  U4, U6 and U7 on `claude/audio-r2-ios`; U5 on `claude/audio-r2-u5`, from `main` 6e5f6df (its own section at the
  end).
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
| U2-7 | Mutants, each applied once in a fresh clone of 8859363 under the session scratchpad (never this working tree), by a scratch driver that reads the committed `MUTATIONS` array, runs the entry's suite (the `media_suite` and `lab_suite` commands of `mutation-smoke.sh`), requires it to fail, reverts and checks the revert | baselines `media_suite` and `lab_suite` **pass**; **LM1, KM5, KM6 caught**; K49, K50, K51 (existing media mutants, re-run because U2 edits their file) still caught; every revert clean |
| U2-8 | Negative control of the isolation check, in a fresh clone of 8859363 (scratchpad): `INTERNET` added to the **main** manifest (development and lab), then `ANDROID_HOME=/root/android-sdk scripts/check-lab-isolation.sh` | **exit 1** (caught): `FAIL [developmentDebug]: declares android.permission.INTERNET (only the lab flavor may, for its loopback socket)`, the same line for `[developmentRelease]`, `positive control labDebug: declares android.permission.INTERNET (loopback to the helper)`, `LAB ISOLATION: FAIL`. The clone was then discarded; this working tree was never edited for it. |

## U8 — LAB-001 media step and the G2-MEDIA procedure and run tooling

**Status:**
- `scripts/mac/lab-001-report.py`: IMPLEMENTED and AUTOMATED_TEST_VERIFIED by its own `--self-test`, on synthetic
  lines only.
- `scripts/mac/lab-001-run.sh` and `scripts/mac/lab-helper-start.sh`: IMPLEMENTED.
  - Their syntax is checked (`bash -n`) with this host's GNU bash 5.2.21; the Mac's `/bin/bash` 3.2 is not available
    here. A scan for bash 4 constructs found none outside comments.
  - They were dry-run against stub tools in the scratchpad: synthetic stand-ins for `adb`, `idevicesyslog`,
    `idevice_id`, `ideviceinfo` and `sleep`. This exercises the scripts' logic only and is evidence of nothing on a
    phone.
- `docs/lab/G2-MEDIA-procedure.md` and the LAB-001 procedure: DOCUMENTED.
- **Not run on a phone or on the Mac. G2-MEDIA is BLOCKED.**

### What changed
| Piece | Where | Change |
|---|---|---|
| Report | `scripts/mac/lab-001-report.py` | `--words N [--lists K] [--lang en\|fa]`: N different words from a built-in list (113 English, 96 Persian), K lists with no word in two of them, `random.SystemRandom`. `--scrub` / `--capture ios\|android`: line-by-line filters, flushed, that replace number-like tokens with `<n>` (7+ digits of any script, up to two of ` ().-/` between them, optional `+`; times, ISO dates, run stamps and 40-hex commits are kept). `--capture` keeps only the run's own lines (`CAPTURE_KEEP`). The media report (`LOG_DIR STAMP` with a `media-run-STAMP.log`): per case the people's verdict, checked against its own record (a case without a verdict FAILS; a PASS with under 4 of 5 words, a muted word heard, a step left out other than the headset, a control that did not act, or a call under 10 minutes FAILS; missing cases are NOT_RUN and the run INCOMPLETE); the phones' lines in the case window as counters (line kinds with count and first time, numeric fields' first/last/max, route port types, error lines); the setup record; the G2-MEDIA criteria; a privacy count of number-like tokens left in the three files. Output passes the scrubber; large values print as `<n>`. It never says more than "G2-MEDIA candidate for the lab configuration only", and only for a `g2media` run meeting every criterion. The H2–H5 table: H2 UNKNOWN without a snapshot (it said FAIL), the idle value is information only, H4 judged on line C's recorded answer only, H5 from the serving-helper checks. `--self-test` on synthetic lines. |
| Run script | `scripts/mac/lab-001-run.sh` | Mac `/bin/bash` 3.2 compatible. **Modes `media` and `g2media`** (G2-MEDIA-procedure.md): precondition stops (exit 3: no python3, adb, USB Android device, libimobiledevice or iPhone; exit 4: lab app missing, serving helper not running, H2–H4 not recorded PASS, builds not of one commit, B not paired with the lab app, lab screen not CONNECTED, B's microphone not granted, and for `g2media` no line C, locations not separated, no isolation method or a data path on; exit 2: bad mode or word-list language); force-stops the `.dev` app; logs builds (no serial, no device name), A's clock difference, the setup answers; captures the phones' lines through `--capture` in their own process groups (stopped on exit); prints the tester's sheets once and B's lists per case (terminal only); records counts, yes/no answers, recovery times, M9's measured minutes and battery/temperature, notes and verdicts; warns when a case captured no new line. **H run:** records line C's H4 answer (`h4-far-end.txt`); H5 checks the serving helper with `pgrep -f` (running / not running only) and keeps its `SC.lab` lines since the disturbance; order screen lock, Wi-Fi off, process kill, reboot; asks for a restarted helper when it is not running before a case. Every log line passes `--scrub`; paths (which can hold the Mac account's name) go to the terminal only. |
| Helper start | `scripts/mac/lab-helper-start.sh` | `mapfile` replaced (bash 3.2); `ANDROID_SERIAL` honoured (the old message promised it); the serial is never printed (the printed `am start` line has no `-s`); the token comment corrected (printed to the terminal only, also on the helper's command line on A); the token is minted with `od` and checked (with `xxd` absent it was silently empty); the helper's lifetime after USB or debugging ends marked UNKNOWN until H5 (it is started with `setsid`); a running / not running line. |
| Procedure | `docs/lab/G2-MEDIA-procedure.md` (new) | The plan's `labProcedureUpdate`: scope (M-run vs G2-MEDIA run), what a pass would and would not mean, devices and people, preconditions, owner actions, word lists, cases M0–M10, what is logged and never logged, pass and fail (nothing loosened from spec §19 or GATES.md), evidence. |
| LAB-001 | `docs/lab/LAB-001-procedure.md` | The media step rewritten (points to the procedure; U2's fixes; people speaking random words instead of the synthetic phrase and detectors); H2's idle expectation fixed (record as measured); H4 and H5 as the run now does them; the helper's lifetime UNKNOWN until H5 (the "adbd's process group" claim was wrong: `setsid`); evidence list. |
| LAB-001 | `docs/lab/LAB-001-debugging-assisted-call-audio.md` | The H1 contradiction: "not run before D04" → run under D04 and passed. |
| Gates | `docs/GATES.md` | One bullet under G2: what a lab pass would and would not mean. G2-MEDIA stays BLOCKED. |
| Privacy map | `docs/PRIVACY_DATA_MAP.md` | T1 (the media capture and its filter/scrubber; `SC.lab`), T2 and RT2 (no serial any more; what remains), the `MEDIA1` note. |
| CI | `.github/workflows/ci.yml` | A step runs the report's `--self-test` and `bash -n` on both scripts. |
| Mutants | `scripts/mutation-smoke.sh` | New `lab_report_suite` (the report's `--self-test`), in the baseline loop; PM3 appended at the end. |

### Commands and real results (Linux cloud container, 2026-12-06)
| # | Command | Result |
|---|---|---|
| U8-1 | `bash -n scripts/mac/lab-001-run.sh && bash -n scripts/mac/lab-helper-start.sh` | OK (GNU bash 5.2.21). A `grep` for `mapfile`, `readarray`, `declare -A`, case-changing expansions, `\|&`, `&>>`, `;;&`, `coproc`, `wait -n`, `local -n`: none outside comments. |
| U8-2 | `python3 -I scripts/mac/lab-001-report.py --self-test` | `lab-001-report self-test: OK`, exit 0. It covers: every case of a `g2media` and a `media` run parsed with its window counters; a missing verdict FAILS (case and run, exit 1); contradicted PASSes FAIL; missing cases INCOMPLETE; missing setup is never G2-MEDIA; synthetic numbers (7 forms, Persian digits included) never reach the report, the capture filters or the H table; protected times, dates, stamps and commits survive; the capture filters keep exactly the run's lines; the word lists hold only built-in words, distinct, in disjoint lists. |
| U8-3 | `python3 -I scripts/mac/lab-001-report.py --words 5` | `pocket pumpkin fountain zebra sunset`, exit 0. `--words 5 --lists 2 --lang fa`: two lines of 5 words; `--words 0`: exit 2. |
| U8-4 | `bash -n scripts/mutation-smoke.sh`; `grep -cF 'return "FAIL", ["no verdict recorded"]' scripts/mac/lab-001-report.py` | syntax OK; **1** |
| U8-5 | PM3 applied once in a fresh clone of 671e9b1 (scratchpad), then the `lab_report_suite` command | baseline **pass**; **PM3 caught** (`SELF-TEST FAIL: missing verdict passed`, exit 1); revert clean |
| U8-6 | Dry run `lab-001-run.sh media` with stub tools first on `PATH`, `LAB_LOGDIR` in the scratchpad, scripted answers. The stubs print synthetic lines: a device-naming relay header, another app's lines, an SMS line and a synthetic phone-like number. `sleep` is stubbed. | exit 0, no answer misread. Files: run log 102 lines, iPhone 18, gateway 27. None holds the header, the other app, the SMS lines, the stub serial or UDID, or the number. The report (exit 1): M0, M1, M3–M8 and M2 PASS. **M9 FAIL "call shorter than 10 minutes"**: with `sleep` stubbed the call lasted 0 minutes, so the 10-minute rule held. Privacy: 0 number-like tokens in all three files. Class: "LAB-001 feasibility record only". |
| U8-7 | Dry run `lab-001-run.sh g2media` the same way | exit 0. The report parses all 17 cases: M9.out and M9.in FAIL (the same reason), the rest PASS. Every G2 criterion holds except "every case passed in both calls", so the class is "feasibility record only". Headsets: tested in M5. |
| U8-8 | Precondition stops against the stubs | no iPhone → **3**; serving helper not running → **4**; H2–H4 not PASS → **4**; `g2media` with B's data on → **4**; `g2media` with no line C → **4**; lab screen not CONNECTED in M0 → **4**; input ends → **4**; unknown mode → **2**; `LAB_WORDS_LANG=xx` → **2**. The H run → 0: it writes `h4-far-end.txt` and the `h5-*` files, and the report table judges H4 on line C's answer. |
| U8-9 | `lab-helper-start.sh` against the stubs | exit 0, no serial printed. With `ANDROID_SERIAL` naming no USB device → **3**. Found and fixed: without `xxd` the token was silently empty; it is now minted with `od` and checked. |
| U8-10 | `python3 -I -c 'import yaml; yaml.safe_load(open(".github/workflows/ci.yml"))'` | parses |

### Owner actions the G2-MEDIA procedure needs (plain words; full list in `docs/lab/G2-MEDIA-procedure.md`)
1. **Before anything else, finish LAB-001 H2–H4 on phone A with a SIM.** The media runs ask for it and stop without it.
2. **Find a consenting tester for line C.** They hold a separate phone line; it may be the owner's third SIM. The
   tester says aloud at the start of each call that they agree.
3. **Choose three rooms that cannot hear each other.**
   - Phone A alone behind a closed door, face down on something soft, microphones covered.
   - The owner with the iPhone in a second room.
   - The tester in a third room or another building.
4. **Turn off the internet paths for the whole run.**
   - Phone A: mobile data and Wi-Fi off; calls and SMS stay on.
   - iPhone: Wi-Fi and mobile data off; Bluetooth stays on.
   - Both phones are connected to the Mac by cable.
5. **Prepare the apps.**
   - Install the lab app on A and the iPhone debug build, both built from the same commit.
   - On the iPhone, remove the pairing with the `.dev` app and pair with the lab app's QR.
   - Allow the iPhone app to use the microphone.
6. **Turn on USB debugging on A yourself.** Then run `lab-helper-start.sh` and tap Connect in the lab screen.
7. **Run `lab-001-run.sh g2media`** (or `media` for a feasibility run only) and answer its questions.
   - Copy each tester sheet it prints onto its own paper, and give the sheets to the tester before they leave.
8. **Make the calls and cause each disturbance yourself.** In every case, read the shown list aloud and type how many
   of the 5 words each side heard. Disturbances: mute, speaker, headset, lock for 60 s, a timer, Bluetooth off for
   10 s, a keypad key, hold, hang-up.
9. **At the end:**
   - turn USB debugging off on A;
   - stop the helper or reboot A;
   - turn the data paths back on;
   - pair the iPhone with the `.dev` app again.

### Records for the coordinator (not written here: STATE, BACKLOG and TEST_RESULTS are the coordinator's)
- **TEST_RESULTS:** the commands and results above (U2-1 … U2-8, U8-1 … U8-10). All are host results. None is device
  evidence and none is G2 evidence.
- **STATE:** U2 and U8 are IMPLEMENTED and host-tested on `claude/audio-r2-lab`. G2-MEDIA stays BLOCKED. The next
  device steps:
  1. LAB-001 H2–H4 with a SIM in A;
  2. the M-run;
  3. the G2-MEDIA run with line C.

  All three need the owner.
- **BACKLOG, DEFER items from the plan:**
  - B38: a second self-test pass with A's microphone muted. It needs mic-mute plumbing in the lab app; H4 and M4 use
    acoustic isolation and the iPhone mute instead.
  - Lab-only adoptions that wait for H2–H4 data: UplinkBuffer, policy_mix and inject route checks, path open gates and
    restart, automatic fallback and "blocked" memory, voice-call volume hold and Telecom mic mute, vendor
    setParameters keys, diagnostics snapshots, the 10 s hold over a link loss, and turning audio.uplink off.
  - A media loopback/echo latency mode, which needs its own consented procedure.
- **BACKLOG, new open points:**
  - Run both scripts once under the Mac's `/bin/bash` 3.2. Only `bash -n` with bash 5.2 and a static scan ran here.
  - `evidence/lab-001/<stamp>/` is still in the working tree and not ignored (PRIVACY_DATA_MAP RT2, partly addressed).
  - The case windows rely on the three clocks agreeing. The run logs A's difference; the iPhone's is not measured.

### Deviations from the plan, with reasons
- **The capture filter is in Python, not awk** (`lab-001-report.py --capture`). This host's awk (mawk) buffers its
  input, so a capture stopped at the end of a short run wrote nothing. In Python the filter streams line by line on
  any Mac and is covered by the self-test. It is still the media mode's own filter: `capture-lt1.sh` is not used.
- **H5 uses `pgrep -f` with the helper's class pattern, not `pidof`.** `pidof app_process` cannot tell the serving
  helper from any other `app_process`. Only running / not running is printed. The H5 order changed so that the kill
  comes after Wi-Fi off.
- **Word lists:**
  - Added `--lists K` (lists with no shared word) and `--lang fa` (a Persian list, for Persian-speaking testers).
  - The tester's sheets are printed once, at the start, because the procedure has the tester take them on paper
    before going to C. B's lists are shown per case, and M4's two lists are drawn when M4 starts.
- **Case ids and order:**
  - The G2-MEDIA run uses `M3.out` … `M9.in`.
  - The M-run does M1 and M3–M8 in the outgoing call, then M2 and M9 in the incoming call.
- **More lines captured than the plan names:** the iPhone's `LK1 CMD` and `LK1 state` lines, and the gateway's
  `SC-CMD`, `SC-TEL` and four `SCLinkTest` line kinds. They are needed for M9's control delays and M6/M8's link and
  call state. All are allowlisted log lines, and all are scrubbed.
- **The report checks each PASS against its own counts and answers.** This is stricter than the plan, never looser.
- **Changes outside U8's file list:**
  - `.github/workflows/ci.yml`: the self-test and `bash -n`.
  - `docs/PRIVACY_DATA_MAP.md`: T1, T2, RT2 and the `MEDIA1` note.
- **The run asks and measures more than the plan names:**
  - the H2–H4, same-commit and pairing preconditions;
  - A's clock difference;
  - M9's minutes and battery/temperature, read by the script;
  - recovery seconds per M5 step.
- **Not edited:** `docs/STATE.md`, `docs/BACKLOG.md`, `docs/TEST_RESULTS.md`, `CLAUDE.md`. The plan lists them; the
  task forbids it. Their content is in the section above.

## Review fixes (independent review of e8056ce, 2026-12-06)

The review found no blocker, one MAJOR and two NITs. All three are fixed on this branch. **Status:** IMPLEMENTED and
host-tested: self-test, Gradle, the isolation check, mutants and stub dry runs. Nothing was run on a phone or the Mac.
G2-MEDIA stays BLOCKED.

The branch first merged origin/main 0a71c76 (8506b02). Two files conflicted, and both sides were kept:
- `.github/workflows/ci.yml`: the header comment now names main's keyed line tag check and the LAB-001 self-test.
- `docs/PRIVACY_DATA_MAP.md`:
  - kept from main: the SIM-CONTROL-1 scope bullet, G19, and T2's keyed line tag;
  - kept from this branch: the "No IP egress" bullet, G20 (`SC.lab`) and T1;
  - T2 also says the run no longer writes the adb serial.

The e8056ce push ran CI run 47710566957: success, 9 min 35 s.

### What changed
| Finding | Fix | Commit |
|---|---|---|
| **MAJOR:** the report could say "G2-MEDIA candidate" without the log facts the procedure asks of M6, M8 and M9, and a missing phone log was skipped | See "The MAJOR fix in detail" below. | 133fbdc |
| **NIT:** the H run stored the injection track's routed device as "type:productName" (a Bluetooth headset's name is the owner's) | The helper (`labhelper/.../CallAudio.kt`) now writes `routedType` (an `AudioDeviceInfo` type, -1 for none), and `routedTo()` is gone. `lab-001-report.py --helper-json` rewrites an older helper's `"routed": "type:name"` as `"routedType": type` and scrubs number-like tokens; `lab-001-run.sh` passes the probe and selftest output through it. The H table never read `routed`, and no evidence template holds it. `LAB-001-procedure.md` updated. Mutation entry PM12. | 1aa1a7d |
| **NIT:** `LabBridgeHolder` said it was cleared when its bridge closes, but only the lab screen cleared it | `HelperBridge.close()` now clears the holder after the failure callback, only if the holder still holds that bridge. Observers hear the change, so the media glue stops offering MEDIA for that bridge. The holder's comment now says who clears it. One new `HelperBridgeTest` test. Mutation entry LM2. | 2800e80 |
| Not done, as asked | The INTERNET check in `check-lab-isolation.sh` is unchanged. Per the coordinator, it may become an exact permission list per variant at merge time if ADR-0013 is accepted. | — |

### The MAJOR fix in detail (133fbdc)
- **Phone logs:** in a `g2media` run, a missing or empty phone log (no line of the capture format) makes the run
  INCOMPLETE. The report shows `phone_logs`, and a new criterion `phone_logs_present`.
- **`log_facts` per case:** read from the phones' lines in each case window.
  - **M6:** no MEDIA end or port failure; the link never leaves READY on either phone; both phones log media counters
    throughout (at least 2 lines, no gap over 15 s).
  - **M8:** the gateway logs the loss, then a new MEDIA offer, then the channel bound again; no port failure.
  - **M9:** no MEDIA end or port failure before the hang-up. An end within 3 s before the first call-end line, or
    after it, counts as asked for.
  - **M9 counters:** at least max(12, seconds/10) counter lines per phone. Jitter depth at most 12 frames and target
    at most 10 (the protocol's maximum target plus its drift slack). Neither may grow by more than 2 frames from the
    median of the first third of the lines to the last third. Losses, and the gateway's channel drops, at most 1 %.
- **The label:** if these facts do not hold, the report withholds it and says "needs log review". The facts never
  change a case's status or the result.
- **Tests:** one self-test run per fact. The jitter limits are checked against `constants.json`. Mutation entries
  PM4–PM11.
- **Docs:** `G2-MEDIA-procedure.md` says what the report reads.

### Commands and real results (Linux cloud container, 2026-12-06)
| # | Command | Result |
|---|---|---|
| R-1 | `python3 -I scripts/mac/lab-001-report.py --self-test` | `lab-001-report self-test: OK`, at each review commit and in a clean clone of 2800e80 |
| R-2 | `bash -n` on `lab-001-run.sh`, `lab-helper-start.sh`, `mutation-smoke.sh` | OK, in a clean clone of 2800e80 |
| R-3 | The Gradle set of U2-1, on a tree with the same content as 2800e80 | **BUILD SUCCESSFUL** in 1 min 30 s, 0 failures: labhelper 23; lab variant 35 (HelperBridgeTest 4); development 21 |
| R-4 | `ANDROID_HOME=/root/android-sdk scripts/check-lab-isolation.sh` | **exit 0** in 184 s: `positive control labDebug: declares android.permission.INTERNET (loopback to the helper)`, `LAB ISOLATION: OK (… no INTERNET in: developmentDebug developmentRelease; INTERNET in labDebug)` |
| R-5 | Mutants, each applied once in a fresh scratch clone of 2800e80 with the suites of `mutation-smoke.sh` (never this working tree) | Baselines `lab_report_suite` and `lab_suite` **pass**. **PM4–PM12 and LM2 caught**, PM3 and LM1 still caught, every revert clean, driver exit 0 |
| R-6 | `grep -rn productName apps/android/labhelper/src apps/android/app/src` | no match |
| R-7 | H-run dry run against the stub tools. The stub helper's selftest names a routed device ("18:Owner Synthpods Pro") and an error holds a synthetic number. | exit 0. `h3h4-selftest.json` holds `"routedType": 18` and `<n>`. No file holds the name, the number or the stub serial. All three JSON files parse; the H table reads them. |
| R-8 | `g2media` dry run against the stub tools | exit 0; report exit 1 (M9.out/M9.in FAIL: `sleep` is stubbed, so 0 minutes). `phone_logs` both present; M6.out/M6.in log facts hold. M8 shows "gateway: no link loss logged"; M9 shows "9 media counter lines, fewer than 12" (the stubs simulate neither). Class: feasibility record. |
| R-9 | CI on the branch: the push of 4ef92b8 (the review fixes and this record up to R-8) | GitHub Actions run **47715270617**, **success** (2026-12-06 23:17–23:26 UTC). All three jobs passed, including the steps "LAB-001 report (--self-test …) and the lab run scripts' syntax", "LAB-001 lab module tests and build" and "LAB-001 isolation check". The commit that adds this row changes only docs, so CI's `paths-ignore` gives it no run of its own. |

### Notes
- **Compatibility with `claude/audio-r2-ios` (a23a3c9):** the patterns match line prefixes, so they also fit the iOS
  branch's lines.
  - The iPhone lines `LK1 MEDIA channel bound/closed` and `LK1 MEDIA call up=` are unchanged there.
  - The `depth=`/`target=` fields stay in the first segment of `MEDIA1 stats rx`.
  - There, the gateway's `MEDIA channel ended …` and `media stopped …` lines gain a ` | <queue counters>` suffix.
- **The thresholds are the report's rules for withholding the label, not spec §19 criteria:** the 15 s gap, 3 s clock
  slack, max(12, seconds/10) lines and 1 % losses. Crossing one only sends the run to a person's log review. Nothing
  in spec §19 or GATES.md is loosened.
- **Deviations from the review's wording:**
  - A missing or empty phone log gives INCOMPLETE (the review allowed FAIL or INCOMPLETE): it is missing evidence,
    not a failed case.
  - M8 also requires the channel to be bound again after the new offer, with no port failure.
  - M6 also requires both phones' media counters throughout the case, as evidence that MEDIA kept flowing while B
    was locked.
- For the coordinator's TEST_RESULTS: R-1 … R-9 above, all host or CI results. None is device or G2 evidence.


## U5 — gateway timing for the lab media path (audio-priority encoding, Concentus warm-up, capture backlog guard, timing figures)

- **Branch:** `claude/audio-r2-u5`, from `main` 6e5f6df (U1, U2, U3, U4, U6 and U8 merged). While this unit was being
  done, main moved to 51b3f91, a coordinator commit that changes only `docs/STATE.md`, `docs/BACKLOG.md` and
  `docs/kb-fa/04-owner-actions.md`; the branch was kept on 6e5f6df as asked (MERGE_CHECK).
- **Status:**
  - `FrameTiming`, `MediaWarmup`, `CaptureBacklogGuard`, the pump's timing figures and the controller's warm-up request:
    **IMPLEMENTED** and **AUTOMATED_TEST_VERIFIED on the host only** (JVM and Robolectric tests below).
  - The lab helper's drain on open, its guard in the downlink thread, the AudioRecord timestamp backlog and the bridge
    reader's thread priority: **IMPLEMENTED**, **BUILD_VERIFIED** (lab debug APK). The parts that touch AudioRecord and
    `Process.setThreadPriority` run only on a phone; the priority is checked under Robolectric only.
  - **Nothing here is DEVICE_VERIFIED. Nothing here is G2-MEDIA evidence; G2-MEDIA stays BLOCKED.** No phone and no Mac
    were used.
- **Protocol impact:** none. `constants.json`, FRAMING.md, the jitter buffer, the vectors and all Swift code are
  unchanged.
- Not edited (the coordinator moves these records): `docs/STATE.md`, `docs/BACKLOG.md`, `docs/TEST_RESULTS.md`,
  `CLAUDE.md`.

### Commits
| Commit | What |
|---|---|
| baa3dc5 | core media: `FrameTiming` and the once-per-process Concentus warm-up, with their tests |
| 756c897 | gateway media: the pump's timing figures, the send-queue segment and the controller's warm-up request, with their tests |
| 0d1aba7 | lab: `CaptureBacklogGuard`, the drain on open and the guard in the helper's downlink, the urgent-audio bridge reader, THIRD_PARTY_NOTICES |
| cdecc0c | PRIVACY_DATA_MAP G20 and G22 |
| d920f84 | `scripts/mutation-smoke.sh`: LM3-LM7, KM7, KM13-KM20; `media_suite` also runs `GatewayMediaPumpTest` |
| 4b5011f | `HelperBridgeTest`: the U2 review test waits for the observers, not only the cleared holder (a race; test only) |
| (this record) | this section and the title and branch line above (docs only) |

### What changed
| Piece | Where | Change |
|---|---|---|
| Urgent-audio reader | `app/src/lab/.../lab/HelperBridge.kt` | The `lab-helper-rx` thread sets `THREAD_PRIORITY_URGENT_AUDIO` before it reads anything. It carries every downlink frame through `LabMediaPort` into the pump, which runs the Concentus encode on it. A refused priority is logged with the exception class only. Design only after 2tell-old's `HelperBridge.kt` line 109 (no code taken). The START answer's log line and a new "helper downlink stopped" line carry the helper's guard counts as `snake_key=number`. |
| Capture backlog guard | `labhelper/.../helper/CaptureBacklogGuard.kt` (new, pure, adapted) | The minimum backlog over 50 reads (one second of 20 ms reads). Above one frame (320 samples at 16 kHz) it asks for a drain to half a frame (160) with non-blocking reads; the drain is `minimum − half a frame`. A negative (unknown) estimate neither counts in the window nor lowers its minimum, so a burst followed by an empty window never trims. Also the pure `drain(max, read)` (at most 1024 per read, stops at the first empty read) and `backlog(...)` (timestamp frame position plus the time since it, less the samples read). Counts in ms: `line()` for the stop line, `toJson()` for the INFO frames. |
| Capture backlog and drain | `labhelper/.../helper/CallAudio.kt` | `Capture.backlogFrames()` from `AudioRecord.getTimestamp(TIMEBASE_MONOTONIC)` (−1 without a timestamp) and `Capture.drain(max)` with `READ_NON_BLOCKING`; every read, blocking or drained, counts in the samples read. |
| Helper downlink | `labhelper/.../helper/HelperMain.kt` | When capture opens, up to 1 s of stale capture is drained before the first frame. The downlink thread feeds each read's backlog to the guard and drains what it asks. The START INFO carries `backlogGuard` (the open drain); at the end of the downlink the helper logs `downlink stopped \| backlog_guard …` and, while the same connection lasts, sends a `downlinkStopped` INFO with the counts. |
| Codec warm-up | `core/.../media/MediaWarmup.kt` (new, our own) | Once per instance (the app uses `MediaWarmup.process`, the process's one instance): 300 Concentus encode and decode frames of a generated sweep (100 Hz to 4 kHz, about −12 dBFS; no call audio), handed to an injected `Executor` and never run on the calling thread. One log line of counts and milliseconds; a failure logs the exception class only. |
| Warm-up request | `app/src/main/.../media/CallMediaController.kt` | The first RINGING_IN, DIALING, CONNECTING or ACTIVE call seen while `ports.current()` is non-null asks for the warm-up once, before that call's MEDIA offer. The default is `MediaWarmup.process` on `MediaWarmupThread`: a new daemon thread at `THREAD_PRIORITY_BACKGROUND`, never the link Handler. Without a port nothing is asked, so a development build never warms up. The pump's channel now also reports the attempt's send-queue counters (`countsLine()`). |
| Frame timing | `core/.../media/FrameTiming.kt` (new, our own) | Mean \|gap − 20 ms\|, worst gap, gaps over 50 ms from injected arrival times; the same figures and log keys as Swift's `FrameTiming` (U4), so both phones report the same spacing the same way. |
| Pump stats | `app/src/main/.../media/GatewayMediaPump.kt`, `CallAudioPort.kt` | The stats line (every 250 frames and at the stop) gains `encode_us_avg` and `encode_us_max` (an injected `nanoTime` around the encoder call), a `capture` segment (FrameTiming on the pump's clock, and `zero_s`: seconds of downlink, 50 frames each, in which every frame was all zeros) and a `sendq` segment (the U1 counters, from `MediaRecordChannel.countsLine()`, a new default method that returns null). `tx.sent` and `tx.channel_drops` stay in the first segment, so `lab-001-report.py`'s counter facts read the same keys. The stale "Not wired to a transport or to a call" comment is replaced, and so is `CallAudioPort`'s "Implemented later". |
| Notices | `THIRD_PARTY_NOTICES` | The `CaptureBacklogGuard.kt` entry in the lab helper section, with its 2tell-old lines; the bridge priority as design only; MediaWarmup, FrameTiming and the stats as new. |
| Privacy map | `docs/PRIVACY_DATA_MAP.md` | G22: the open drain and the trim discard samples in memory; only counts are logged. G20: what GatewayMediaPumpTest now checks, and the warm-up line. |
| Mutants | `scripts/mutation-smoke.sh` | LM3-LM7 (`lab_suite`), KM7, KM13, KM14 (`core_media_suite`), KM15-KM20 (`media_suite`); `media_suite` now also runs `GatewayMediaPumpTest`. |

A downlink line now reads like this (synthetic values from `GatewayMediaPumpTest`; the rx segment shortened):
`media pump: stopped | tx stream=DOWNLINK sent=150 encode_fail=0 bad_frames=0 next_seq=150 channel_drops=0 encode_us_avg=1026 encode_us_max=5000 | capture arrivals=150 gap_dev_ms=0.3 gap_worst_ms=60 gaps_over_50ms=1 zero_s=1 | rx stream=UPLINK recv=0 … | sendq sent=0 dropped_late=0 dropped_overflow=145 waits=0 carried_disc=0 refused=0 max_backlog=0 queued=5`

### Tests added
- `CaptureBacklogGuardTest` (labhelper, 7): no trim while the window minimum is ≤ one frame (three windows whose
  minimum is exactly 320, in three orders); a trim of exactly minimum − half a frame (800 − 160 = 640) at the 50th read,
  with the minimum first and a higher 50th read; a burst followed by an empty window, and a burst at the very end of a
  window, do not trim; a negative estimate is ignored (it neither ends nor lowers the window); the drain discards
  exactly what was asked (1024 + 476) and stops at the first empty read or error code; the backlog from a timestamp;
  the counts are numbers only.
- `FrameTimingTest` (core, 5): no gap before the second arrival; the Swift test's spacing (gaps 20, 20, 15, 25, 77, 3,
  20: mean 12.0, worst 77, one over 50); a 60 ms gap counted once (mean 8.0); 5 and 35 ms gaps both deviate by 15;
  exactly 50 is not over; a clock going back is a zero gap.
- `MediaWarmupTest` (core, 6): one task handed to the injected executor and nothing run on the calling thread; later
  requests (another executor included) add nothing; eight concurrent callers give one task; a failure logs the class
  only; `MediaWarmup.process` has 300 frames; the real round trip encodes and decodes all 300 sweep frames; the sweep
  is deterministic, rises in frequency and peaks at 7000-8000.
- `CallMediaControllerTest` (+3, 2 extended): the warm-up is asked once, at the first ringing call with a port, before
  its offer, never while there is no port and not for later calls; a call first seen ACTIVE (or DIALING, CONNECTING) is
  warmed up before its offer; the real development provider never warms up whatever the call states, with or without a
  session (`theDevelopmentProviderNeverWarmsUp`); the pump's channel carries the send-queue counters.
- `GatewayMediaPumpTest` (+2): 150 frames with an injected encode clock and arrival times give `encode_us_avg=1026`,
  `encode_us_max=5000`, `gap_dev_ms=0.3 gap_worst_ms=60 gaps_over_50ms=1 zero_s=1` and the send queue's own line; every
  new field in the periodic and stop lines is a number (regex); a channel without counters adds no `sendq` segment.
- `HelperBridgeTest` (lab, Robolectric, +1): a DOWN frame reaches `onDownlink` on `lab-helper-rx` at
  `THREAD_PRIORITY_URGENT_AUDIO`; the connecting thread keeps priority 0.

### Deviations from the plan, and where the tree had moved on
1. **Mutation ids.** The plan's LM2 was taken by the U2 review (a closed bridge stays the port), so the guard entry
   (the instant backlog instead of the window minimum) is **LM3**. KM7 was free and is the warm-up entry (the warm-up
   runs on the calling thread). KM8-KM11 stay reserved for U7 and KM12 is U1's, so the other new media entries are
   KM13-KM20; the other lab entries are LM4-LM7.
2. **Call states.** The tree's `CallState` has no RINGING: an incoming call rings as `RINGING_IN`. Its `CONNECTING`
   (between DIALING or an answer and ACTIVE) also asks for the warm-up, since it is a call coming up too and only makes
   the request earlier.
3. **FrameTiming mirrors Swift.** U4 had already added `FrameTiming` to SimCompanionMedia. The Kotlin class is our own
   code with the same figures, the same one-decimal format and the same log keys, so the two phones' lines compare
   directly.
4. **Where the send-queue counters come from.** The U1 queue belongs to the controller's attempt, not to the pump.
   `MediaRecordChannel` gained `countsLine()` (default null) and the controller's channel returns the queue's line,
   so the pump's stats line carries it without knowing the queue.
5. **`zero_s` counts seconds of audio, not of the clock:** each block of 50 downlink frames (1 s of audio) in which
   every frame was all zeros counts once. It does not depend on when the frames arrive (that is the `capture` spacing).
6. **The guard's counts in the INFO frames:** the START INFO carries `backlogGuard` (the drain on open; the other counts
   are still 0 then), and the end of the downlink sends a `downlinkStopped` INFO with all counts. The helper also logs
   them in its stop line, and the bridge logs both INFOs as `SC.lab` lines.
7. **Header form.** The new file names the 2tell-old paths and lines it was read from
   (`android/helper/src/main/java/app/twotell/helper/...`), as U3's iOS files do, with the same "Adapted from Tether
   1.3.3 (MIT, d1f97d3; same code as 2tell-old b5998b5)" prefix as the lab helper's other files. THIRD_PARTY_NOTICES
   says so in the lab section.
8. **Also changed, beyond the plan's list:**
   - `media_suite` now also runs `GatewayMediaPumpTest`, so the pump's figures have mutants in the suite that already
     covers the controller.
   - `CallAudioPort`'s comment "Implemented later by the lab helper bridge" was stale too (LabMediaPort implements it)
     and was fixed with the pump's.
   - PRIVACY_DATA_MAP G20 and G22 (what the new lines carry, and that trimmed samples are dropped in memory).
   - A race in the U2 review's `HelperBridgeTest.theHolderForgetsABridgeWhoseHelperWentAwayButKeepsANewerOne`. The
     holder is cleared on the reader thread just before its observers are told, and the test read the count between
     the two. It failed once that way in a loaded mutation run (expected 1, was 0). The test now waits for both.
     Production code is unchanged.
9. **Base.** The branch is on 6e5f6df as asked; main is now 51b3f91 (docs only). `git merge-tree --write-tree HEAD
   51b3f91` merges cleanly.

### Commands and real results (Linux cloud container, 2026-12-07)
| # | Command | Result |
|---|---|---|
| U5-1 | `(cd apps/android && ANDROID_HOME=/root/android-sdk GRADLE_OPTS=-Dorg.gradle.workers.max=2 ./gradlew --no-daemon :core:test :labhelper:test :app:testDevelopmentDebugUnitTest :app:testLabDebugUnitTest :app:assembleLabDebug :app:assembleDevelopmentDebug :app:lintDevelopmentDebug)` at d920f84, after removing the old `build/test-results` folders | **BUILD SUCCESSFUL** in 4 min 22 s, exit 0. JUnit XML: core 106, labhelper 30, development 422, lab 437 tests; **0 failures, 0 errors, 0 skipped**. New and changed classes: FrameTimingTest 5, MediaWarmupTest 6, CaptureBacklogGuardTest 7, CallMediaControllerTest 19 (in both variants), GatewayMediaPumpTest 9 (both), HelperBridgeTest 5. Lint (developmentDebug): 0 errors, 8 warnings, none in a file of this unit. Both APKs built. The first attempt stopped after 1 min 49 s with "Gradle build daemon has been stopped: stop command received", which another session's Gradle sent; it was run again unchanged |
| U5-2 | The same command at 4b5011f (the code head; adds only the HelperBridgeTest race fix), old result folders removed | **BUILD SUCCESSFUL** in 1 min 18 s, exit 0. The four test tasks ran again and wrote fresh XML; compilation, the APKs and the lint analysis were up to date (4b5011f changes only a unit test). JUnit XML: core 106, labhelper 30, development 422, lab 437 tests; **0 failures, 0 errors, 0 skipped** (FrameTimingTest 5, MediaWarmupTest 6, CaptureBacklogGuardTest 7, CallMediaControllerTest 19 and GatewayMediaPumpTest 9 in both variants, HelperBridgeTest 5). Lint (developmentDebug): 0 errors, 8 warnings, in `AndroidManifest.xml`, `LinkTestController.kt`, `build.gradle.kts` and `strings.xml`, none of them a file of this unit |
| U5-3 | `ANDROID_HOME=/root/android-sdk scripts/check-lab-isolation.sh` at d920f84 | **exit 0** in about 4 min: `building developmentDebug developmentRelease labDebug ...`, `scanning developmentDebug`, `scanning developmentRelease`, `positive control labDebug: declares android.permission.INTERNET (loopback to the helper)`, `LAB ISOLATION: OK (no lab/helper/app_process/hidden-API symbols and no INTERNET in: developmentDebug developmentRelease; INTERNET in labDebug)`. 4b5011f changes only a lab unit test, which no APK carries |
| U5-4 | `bash -n scripts/mutation-smoke.sh`; every entry loaded with bash's own unescaping and its target counted with `grep -cF` | exit 0; 690 entries, no id repeated, every target found exactly once |
| U5-5 | `scripts/test-protocol.sh` at d920f84 | **exit 0**. Every vector file up to date (media-v1.json and trace-check-r1-r2.txt included); "GATE: FAIL (13 bounds): U7 is not started" and "matches the pinned output"; Kotlin `:protocol`, `:core` passed; Swift generated code up to date and 270 + 251 + 76 + 11 + 27 tests passed; differential 4101 checks, 0 failures, byte-identical 339/339, the three selftests detected |
| U5-6 | `git merge-tree --write-tree HEAD 51b3f91` | clean (no conflict) |
| U5-7 | Mutants (below) | 22 entries: the 14 new ones and the 8 older entries whose file or suite this unit changed (K49, K50, K51, KM3, KM5, KM6, KM12 and LM2). **22 caught, 22 reverted cleanly**; driver exit 0. Unmutated first: `media_suite` 28 tests in 55 s, `lab_suite` 73 tests in 46 s, `core_media_suite` 94 tests in 38 s, all passing. An earlier run of the 14 new entries at d920f84 also caught all 14 |

### Mutants
Each entry was applied once with the script's own exact-once replacement (the `FROM`/`TO` Python line of
`mutation-smoke.sh`). Each ran with the script's own suite function, in a fresh clone of the code head under
`/tmp/claude-0/s/911974856728/scratchpad/u5-mut` (never this working tree), and was then reverted. The clone was clean
after every revert. The driver (`/tmp/claude-0/s/911974856728/scratchpad/u5/run_mutants.sh`) also reads the failed test
names from the JUnit XML.

| Id | Suite | Planted bug | Result: failing tests |
|---|---|---|---|
| K49 | `media_suite` | the offer limit per call removed | caught, reverted: CallMediaControllerTest.aDeclinedOfferIsRetriedOnceThenNotAgain |
| K50 | `media_suite` | a dropped attempt no longer releases its channel | caught, reverted: CallMediaControllerTest: aPortFailureReleasesTheChannelAndUsesTheOneRetry, theCallEndingStopsThePumpAndReleasesTheChannel, theMediaEndsOnlyWithTheLastConnectedCall |
| K51 | `media_suite` | uplink records no longer reach the pump | caught, reverted: CallMediaControllerTest.theBoundChannelStartsThePumpAndRoutesRecordsBothWays |
| KM3 | `media_suite` | downlink records bypass the send queue | caught, reverted: CallMediaControllerTest: aDroppedDiscontinuityReachesTheChannelOnTheNextRecord, aStalledLinkDropsStaleFramesInsteadOfClosingTheChannel, downlinkFramesWaitingForTheLinkAreBounded |
| KM5 | `media_suite` | a port that appears after ACTIVE is not evaluated | caught, reverted: CallMediaControllerTest.aPortThatAppearsAfterActiveGivesExactlyOneOffer |
| KM6 | `media_suite` | a port failure keeps the channel | caught, reverted: CallMediaControllerTest.aPortFailureReleasesTheChannelAndUsesTheOneRetry |
| KM12 | `media_suite` | the carried DISCONTINUITY flag is set in the caller's array | caught, reverted: CallMediaControllerTest.aDroppedDiscontinuityReachesTheChannelOnTheNextRecord |
| LM2 | `lab_suite` | a closed bridge clears the holder unconditionally | caught, reverted: HelperBridgeTest.theHolderForgetsABridgeWhoseHelperWentAwayButKeepsANewerOne |
| LM3 | `lab_suite` | **the guard uses the instant backlog instead of the window minimum** | caught, reverted: CaptureBacklogGuardTest: aBurstFollowedByAnEmptyWindowDoesNotTrim, aStandingBacklogIsTrimmedToHalfAFrameAtTheFiftiethRead, noTrimWhileTheWindowMinimumIsAtMostOneFrame, theCountsAreNumbersOnly |
| LM4 | `lab_suite` | a negative (unknown) backlog counts in the window | caught, reverted: CaptureBacklogGuardTest: aNegativeBacklogEstimateIsIgnored, theCountsAreNumbersOnly |
| LM5 | `lab_suite` | the drain reads a whole buffer, more than asked | caught, reverted: CaptureBacklogGuardTest.theDrainReadsOnlyWhatIsBufferedAndNeverMoreThanAsked |
| LM6 | `lab_suite` | the backlog ignores the time since the timestamp | caught, reverted: CaptureBacklogGuardTest.theBacklogComesFromTheTimestampAndTheSamplesRead |
| LM7 | `lab_suite` | the reader thread keeps the default priority | caught, reverted: HelperBridgeTest.theReaderThreadDeliversDownlinkAtUrgentAudioPriority (expected `(lab-helper-rx, -19)`, was `(lab-helper-rx, 0)` in the d920f84 run) |
| KM7 | `core_media_suite` | **the warm-up runs on the calling thread** | caught, reverted: MediaWarmupTest: aFailedWarmUpLogsTheClassOnly, concurrentRequestsHandOverOneTask, runsOnceOnTheInjectedExecutorNeverOnTheCallingThread |
| KM13 | `core_media_suite` | every request hands over a task (not once) | caught, reverted: MediaWarmupTest: concurrentRequestsHandOverOneTask, runsOnceOnTheInjectedExecutorNeverOnTheCallingThread |
| KM14 | `core_media_suite` | the signed gap error instead of its absolute value | caught, reverted: FrameTimingTest: exactlyFiftyIsNotOverAndAClockGoingBackIsAZeroGap, shortAndLongGapsBothDeviate, syntheticSpacingWithOneHoldUp |
| KM15 | `media_suite` | the warm-up asked without a port | caught, reverted: CallMediaControllerTest: theDevelopmentProviderNeverOffers, theDevelopmentProviderNeverWarmsUp, theWarmUpIsAskedOnceAtTheFirstRingingCallWithAPort |
| KM16 | `media_suite` | only ACTIVE asks for the warm-up | caught, reverted: CallMediaControllerTest: aCallFirstSeenActiveWithAPortIsWarmedUpBeforeItsOffer, theWarmUpIsAskedOnceAtTheFirstRingingCallWithAPort |
| KM17 | `media_suite` | a second with any zero frame counts as a zero second | caught, reverted: GatewayMediaPumpTest.theStatsLineCarriesEncodeTimeCaptureSpacingZeroSecondsAndTheSendQueue |
| KM18 | `media_suite` | the encode maximum is the last encode time | caught, reverted: GatewayMediaPumpTest.theStatsLineCarriesEncodeTimeCaptureSpacingZeroSecondsAndTheSendQueue |
| KM19 | `media_suite` | the controller's channel reports no send-queue counters | caught, reverted: CallMediaControllerTest.downlinkFramesWaitingForTheLinkAreBounded |
| KM20 | `media_suite` | capture arrivals not timed | caught, reverted: GatewayMediaPumpTest: aChannelWithoutCountersAddsNoSendQueueSegment, theStatsLineCarriesEncodeTimeCaptureSpacingZeroSecondsAndTheSendQueue |

For LM3-LM6 the labhelper tests (30) failed first, so Gradle stopped before the app's lab tests; the other
`lab_suite` entries ran all 73. The test names are those of this run (fresh clone of 4b5011f). The earlier run at
d920f84 had one extra failure under LM7: the U2 review test's race (deviation 8), fixed in 4b5011f; under LM7 at
4b5011f only the priority test fails.

`scripts/mutation-smoke.sh` as a whole was not run (it also needs the Swift suites; the entries above are the ones
this unit adds, or whose file or suite it changes).

### CI
Run 47728559764 (the push of 4b5011f, 2026-12-07T01:21:59Z, 9 min 19 s): **success**.
- Android debug build, unit tests, lint: success in 5 min 47 s (job 146332385460).
- iOS xcframework, Swift tests on macOS, simulator build: success in 8 min 30 s (job 146332385743).
- host tests (protocol, Kotlin, Swift Linux, differential, secure session): success in 9 min 16 s (job 146332385778).

No re-run was needed (no Maven Central 429). The commit of this record changes only `docs/`, which the workflow's
`paths-ignore` skips, so the code head's run is the branch's CI result.

### Not run, and why
- Nothing ran on a phone or a Mac: the task is host work only. So none of these were measured:
  - the encode time on phone A;
  - whether the reader thread gets URGENT_AUDIO;
  - the AudioRecord timestamps on the capture paths;
  - the warm-up's effect.
- `scripts/mutation-smoke.sh` as a whole (see above). `scripts/media-cross-test.sh` was not run: the Opus profile, the
  codec and the vectors are unchanged.
- No Swift was changed, so no `swift test` beyond `scripts/test-protocol.sh`.

### Device-only questions (for the coordinator with the owner; LAB-001 H2-H4 first)
1. Does the lab app's `lab-helper-rx` thread get `THREAD_PRIORITY_URGENT_AUDIO` on phone A? There should be no
   `rx thread priority not set` line. What are `encode_us_avg` and `encode_us_max` with the gateway in the background,
   against the 20 ms frame?
2. Does the capture path give AudioRecord timestamps? `backlog_guard … unknown=` should stay near 0 for the helper's
   `intercept`, `voice_downlink` and `telephony_rx` paths. If it does not, the guard never trims there.
3. How much stale capture is drained at open (`open_drained_ms`)? How often does the guard trim, and how much
   (`trims`, `trimmed_ms`) in a 10-minute call? Does a trim cut far-end words? The M-run's word counts would show it.
4. The downlink spacing at the pump (`capture … gap_dev_ms`, `gap_worst_ms`, `gaps_over_50ms`): does the helper deliver
   in 20 ms steps, or in bursts?
5. `zero_s` in a real call. A capture path that returns only zeros (the LAB-001 H3 question) should show
   `zero_s` close to the call's length.
6. The warm-up: how many ms do 300 frames take on phone A (`LK1 media: codec warm-up done … ms=`)? Is it done before
   the first ACTIVE frames, and do the first seconds' `encode_us_max` values drop compared with a run without it?
7. The send-queue counters in the pump's line (`sendq …`) during the M5 disturbances and the M8 link loss.

### Records for the coordinator
- **TEST_RESULTS:** U5-1 … U5-7 and the CI run above. All are host or CI results; none is device or G2 evidence.
- **STATE:** U5 is IMPLEMENTED and host-tested on `claude/audio-r2-u5`. G2-MEDIA stays BLOCKED. The device questions
  above join the M-run (they read lines the M-run already captures: `SC.media` and `SC.lab`).
- **BACKLOG:** none new beyond the device questions. The U2 review test's race is fixed here.

## U5 review round 1 (independent review of 80e4792, 2026-12-07)

The review found no blocker and no major. All twelve findings are fixed on this branch (four of them NITs).
**Status:** IMPLEMENTED and host-tested (JVM and Robolectric). Nothing ran on a phone or the Mac. Nothing here is
DEVICE_VERIFIED, and G2-MEDIA stays BLOCKED. **Protocol impact:** none. `constants.json`, the jitter buffer and all
Swift code are unchanged.

The branch first merged origin/main a750b78 as ae8db60, a normal merge commit with no conflict. Main brought docs only:
`docs/STATE.md`, `docs/BACKLOG.md`, `docs/TEST_RESULTS.md` and `docs/kb-fa/04-owner-actions.md`.

The reviewer's planted bugs P1-P12 were the reviewer's own scratch changes, never in this branch. Each survived every
test at 80e4792. The ones named in the request are re-applied below and now fail a test.

### Commits
| Commit | What |
|---|---|
| ae8db60 | Merge origin/main (a750b78) |
| 8043061 | labhelper: the measure-only guard with stale and implausible estimates unknown, `CaptureReader`, `HelperMain.downlinkLoop`, START numbers, the urgent-audio downlink thread, their tests, THIRD_PARTY_NOTICES (findings 1, 3, 9, 10, 12) |
| 47cb9d0 | `HelperBridge` and `LabActivity`: the trim switch, `start_seq`, the downlinkStopped INFO kept out of `lastInfo`, the numbers-only test, PRIVACY_DATA_MAP (findings 1, 8, 9) |
| 5962366 | `MediaWarmup` catches Throwable and resets on a refused task; the controller's warm-up order; `MediaWarmupThreadTest` (findings 2, 5, 6) |
| e1a3185 | `GatewayMediaPump` per-interval timing, `FrameTiming.next()`, the zero_s test, `lab-001-report.py` self-test (findings 4, 11) |
| b97fd14 | `scripts/mutation-smoke.sh`: LM8-LM19 and KM21-KM31; LM6, KM15, KM17 and KM20 follow their changed lines; `media_suite` also runs `MediaWarmupThreadTest` |
| (this record) | this section (docs only) |

### Findings, fixes, tests and mutation entries
| # | Finding | Fix | Commit | Tests | Mutation entries |
|---|---|---|---|---|---|
| 1 | **Guard design risk:** the timestamp gives the frame position at the microphone, so "captured minus read" also counts frames that cannot be drained yet | **Unknown estimates:** `CaptureBacklogGuard.backlog(...)` returns unknown (−1) for a timestamp more than 1 s old or more than 1 s in the future, a zero timestamp or clock, a negative position, a difference outside the Int range, and an estimate above two buffers (`2 × bufferSizeInFrames`). An unknown read counts in `unknown` and never in the window. **No overflow:** the age is at most 1 s before it is multiplied by the rate, the frame difference is range-checked, and the buffer limit is computed in Long. **Counts:** `trimRequests` and `trim_asked_ms` count what the guard asked for; `trims` and `trimmed_ms` count only drains that removed more than 0 samples. **Measure only by default:** the guard drains only when the START config has `trimBacklog: true`. The bridge sends `false` unless the lab screen is launched with `--ez sc_lab_trim_backlog true`. **Mode logged:** `trimming=0` or `1` heads the guard counts, in the START answer, the helper's stop line and the downlinkStopped INFO, so in the bridge's two `SC.lab` lines too | 8043061, 47cb9d0 | `CaptureBacklogGuardTest`: `measuringOnlyIsTheDefaultAndCountsWhatItWouldTrim`, `onlyADrainThatRemovedSomethingCountsAsATrim`, `aStaleZeroOrImplausibleTimestampIsUnknown` (a 7-day age, `Long.MAX_VALUE` positions, two buffers and one more frame). `DownlinkLoopTest` (a fake capture on a sample clock whose timestamp is the microphone position): `aFixedInputDelayIsRequestedButNothingIsTrimmed` (800 samples of input delay: with trimming on, 3 requests and 3 drains that remove nothing, so 0 trims; measuring only, 3 requests and no drain at all), `aRealBacklogIsDrainedAndTheEstimateFollows` (trimming on, a slow send: 2 requests and 2 trims of 640 and 800 samples; the second is right only because the drained samples count in the read position), `noTimestampOrAnImplausibleOneIsUnknown`. `HelperBridgeTest`: the START config says `trimBacklog: false` by default, and `aBridgeAskedToTrimSaysSoInItsStart` | LM8 (the guard drains whatever the mode), LM9 (trimming by default), LM10 (an empty drain counts as a trim), LM11 (no age limit), LM12 (no buffer limit), LM19 (the bridge never asks to trim); LM6 follows the new line |
| 2 | `MediaWarmupThread` and the controller's default warm-up untested | Unchanged behaviour, now tested: `MediaWarmupThread` runs each task on a new daemon thread named `media-warmup` at `THREAD_PRIORITY_BACKGROUND`. The thread name is the constant `MediaWarmupThread.NAME` | 5962366 | `MediaWarmupThreadTest` (Robolectric, both variants): `aTaskRunsOnItsOwnDaemonThreadAtBackgroundPriorityNeverOnTheCaller`, and `theControllersDefaultWarmUpRunsTheRealOneOnThatThread` (the controller's default `warmUp`, on a ringing call with a port, logs `media: codec warm-up done encoded=300 decoded=300 ms=…` from `media-warmup` at background priority) | KM21 (the reviewer's execute-inline plant: `execute` runs the task on the caller), KM22 (no background priority) |
| 3 | Helper wiring untested: the read position could miss drained samples (P2) and the backlog could be measured before the blocking read (P3) | The read position lives in `CaptureReader`, a pure wrapper over the AudioRecord calls (blocking read, non-blocking read, timestamp, clock); `CallAudio.openCapture` builds it. The loop is `HelperMain.downlinkLoop`: read, then that read's backlog on the same line, then the guard, the drain and the send. `downlink()` calls it | 8043061 | `DownlinkLoopTest`: `everySampleReadOrDrainedCountsInTheReadPosition` (P2), `eachReadsBacklogIsMeasuredRightAfterItsRead` (P3: with a 300-sample delay and a 40-sample send cost there is no request, and the calls go read, backlog, send), `theLoopEndsOnAFailedReadOrSend` | LM13 (P2), LM14 (P3) |
| 4 | zero_s resets untested (P1, P1b) | Unchanged behaviour, now tested. The two resets are on their own lines | e1a3185 | `GatewayMediaPumpTest.allZeroSecondsAreCountedWhereverTheyFall`: 250 frames; seconds 1 and 3 all zero, second 2 all zero but one frame. The periodic lines' zero_s are 0, 1, 0, 1, 0 and the stop line has `zero_s=2` | KM27 (P1: the zero-frame count is not reset), KM28 (P1b: the frame count is not reset); KM17 follows the new line |
| 5 | Warm-up order: request the warm-up in `portsChanged` before `evaluate`, and never start it while a media attempt is current | The controller asks for the warm-up (`warmUpIfWanted()`) at each call state change and at the start of `evaluate()`, so `portsChanged` asks before it offers. It remembers the live calls whose latest state is RINGING_IN, DIALING, CONNECTING or ACTIVE, so a port that appears while a call rings warms up then. It never starts the warm-up while a media attempt is current | 5962366 | `CallMediaControllerTest`: `aPortThatAppearsAfterActiveWarmsUpBeforeItsOffer`, `aRingingCallIsWarmedUpWhenThePortAppears` (both orders of port and call state; the earlier tests cover the port first), `theWarmUpNeverStartsWhileACallsMediaRuns` | KM23 (no request before the offer), KM24 (no check for a current attempt); KM15 follows the new line |
| 6 | `MediaWarmup` failures: an Error would escape the task; a refused `execute` left `requested` set | The task catches Throwable and logs the class only. **Decision: reset.** If `executor.execute` throws, `requested` is set back to false, so a later request may try again; the class is logged (`media: codec warm-up not started (Class)`) and the request returns false | 5962366 | `MediaWarmupTest`: `anErrorInTheWarmUpIsLoggedByClassAndGoesNoFurther`, `aRefusedTaskIsLoggedAndALaterRequestMayTryAgain` | KM25 (catch Exception), KM26 (no reset) |
| 7 | Warm-up code in the development APK | **The coordinator's reading, applied:** `MediaWarmup` stays in `core` and the request in `app/src/main`. No isolation patterns were added to `check-lab-isolation.sh`. The warm-up needs a lab port, so a development build carries the code but never runs it. `theDevelopmentProviderNeverWarmsUp` uses the real development provider (`FlavorCallAudioPorts`, asserted null), over every call state with and without a session | — (no change) | `theDevelopmentProviderNeverWarmsUp` (unchanged) | KM15 (the warm-up asked without a port) catches it |
| 8 | The bridge's numbers-only filter untested (P10) | Unchanged behaviour, now tested | 47cb9d0 | `HelperBridgeTest.theGuardCountsAreLoggedAsNumbersOnlyWithTheirStart` (Robolectric `ShadowLog`): a START answer and two downlinkStopped INFOs whose guard objects also hold a string, a nested object, an array, a null and a fraction. Only the numbers are logged, as whole numbers | LM16 (P10, first half: every key present is logged); the full P10 is re-applied below |
| 9 | NIT: a stale downlinkStopped INFO from an earlier START could be read as the answer to a newer START (it was stored in `lastInfo`), and the helper checked the connection outside its lock | Each START has a sequence number (`startSeq`), sent in its START answer and its downlinkStopped INFO. The bridge logs it as `start_seq` in both lines (−1 when missing) and never stores a downlinkStopped INFO in `lastInfo`. The helper sends that INFO under its lock, so the connection cannot change between the check and the send | 8043061, 47cb9d0 | `theGuardCountsAreLoggedAsNumbersOnlyWithTheirStart` (`start_seq=3` on the START line; `start_seq=-1` for a stopped INFO whose number is a string, `start_seq=2` for the other; `lastInfo` still the START answer) | LM17 (the stopped INFO kept as `lastInfo`), LM18 (`start_seq` always −1) |
| 10 | NIT: notices cite too narrow a range of 2tell-old `CallAudio.kt` | The CaptureBacklogGuard entry (THIRD_PARTY_NOTICES and the file's header) cites lines 149-151 and 155-170, and names `CaptureReader` and the downlink loop | 8043061 | — | — |
| 11 | NIT: periodic lines carried whole-call timing figures | Periodic stats lines carry the encode and capture figures of their own interval (since the previous line); the stop line carries the whole call's. The counters (`sent`, `channel_drops`, rx, sendq) stay cumulative. `FrameTiming.next()` starts an interval that measures from the last arrival, so the gap across an interval boundary is counted. `lab-001-report.py` reads only the cumulative counters; its self-test line is now the U5 format, with a new check that `numbers()` reads them | e1a3185 | `GatewayMediaPumpTest.theStatsLineCarriesEncodeTimeCaptureSpacingZeroSecondsAndTheSendQueue` (the three periodic lines checked exactly: the 60 ms gap only in the second interval); `FrameTimingTest.theNextIntervalStartsEmptyAndMeasuresFromTheLastArrival`; `lab-001-report.py --self-test` | KM29 (the interval never restarts), KM30 (the stop line uses the interval), KM31 (`next()` forgets the last arrival); KM20 follows the new line |
| 12 | NIT: the helper's capture thread ran at default priority | The `lab-downlink` thread is started by `HelperMain.startAudioThread`, which sets `THREAD_PRIORITY_URGENT_AUDIO` first (a refusal is logged with its class). THIRD_PARTY_NOTICES lists it as design only, after 2tell-old `HelperMain.kt` lines 511 and 1047-1050 | 8043061 | `HelperAudioThreadTest.theHelpersDownlinkThreadRunsAtUrgentAudioPriority` (Robolectric, lab variant; like LM7's test: name, priority −19, daemon; the caller stays at 0) | LM15 (no urgent priority) |

For the M-run the lab screen is started as before. The guard then only measures (`trimming=0`). Its
`trim_requests` and `trim_asked_ms` show what it would have trimmed. A run that tries the trim adds
`--ez sc_lab_trim_backlog true` to the lab screen's `am start`.

### Commands and real results (Linux cloud container, 2026-12-07)
| # | Command | Result |
|---|---|---|
| R1-1 | `(cd apps/android && ANDROID_HOME=/root/android-sdk ./gradlew --no-daemon :core:test :labhelper:test :app:testDevelopmentDebugUnitTest :app:testLabDebugUnitTest :app:assembleLabDebug :app:assembleDevelopmentDebug :app:lintDevelopmentDebug)` at b97fd14, after removing the old `build/test-results` folders | **BUILD SUCCESSFUL** in 2 min 51 s, exit 0. JUnit XML: core 109, labhelper 39, development 428, lab 446 tests; **0 failures, 0 errors, 0 skipped**. New and changed classes: FrameTimingTest 6, MediaWarmupTest 8, CaptureBacklogGuardTest 10, DownlinkLoopTest 6, CallMediaControllerTest 22, GatewayMediaPumpTest 10 and MediaWarmupThreadTest 2 (each in both variants), HelperBridgeTest 7, HelperAudioThreadTest 1. Lint (developmentDebug, SARIF): 0 errors, 8 warnings, in `build.gradle.kts` (3), `AndroidManifest.xml` (3), `strings.xml` and `LinkTestController.kt`, none of them a file of this unit. Both debug APKs built |
| R1-2 | `ANDROID_HOME=/root/android-sdk scripts/check-lab-isolation.sh` at b97fd14 | **exit 0** in 120 s: `scanning developmentDebug`, `scanning developmentRelease`, `positive control labDebug: declares android.permission.INTERNET (loopback to the helper)`, `LAB ISOLATION: OK (no lab/helper/app_process/hidden-API symbols and no INTERNET in: developmentDebug developmentRelease; INTERNET in labDebug)` |
| R1-3 | `scripts/test-protocol.sh` at b97fd14 | **exit 0** in 245 s. Every vector file up to date (media-v1.json and trace-check-r1-r2.txt included); "GATE: FAIL (13 bounds): U7 is not started" and "matches the pinned output"; Kotlin `:protocol`, `:core` passed; Swift generated code up to date and 270 + 251 + 76 + 11 + 27 tests passed; differential 4101 checks, 0 failures, byte-identical 339/339, the three selftests detected. The script's `apps/ios/.build` and `build/` were deleted afterwards |
| R1-4 | `python3 -I scripts/mac/lab-001-report.py --self-test` | `lab-001-report self-test: OK`, exit 0 |
| R1-5 | `bash -n scripts/mutation-smoke.sh`; every entry loaded with bash's own unescaping and its target counted with `grep -cF` | exit 0; 713 entries, no id repeated, every target found exactly once (the 27 below included) |
| R1-6 | The 27 new or changed entries, in a fresh clone of b97fd14 (below) | Unmutated first: `lab_suite` 91 tests in 69 s, `media_suite` 34 tests in 44 s, `core_media_suite` 97 tests in 14 s, all passing. **27 caught, 27 reverted cleanly**, driver exit 0 |
| R1-7 | The reviewer's P10 as planted (both halves at once), in the same clone | **caught**, reverted cleanly; driver exit 0 |
| R1-8 | The 18 older entries whose file this round changed (K49, K50, K51, KM3, KM5, KM6, KM12, KM7, KM13, KM14, KM16, KM18, KM19, LM2, LM3, LM4, LM5, LM7), in the same clone after R1-7 | Unmutated first: `media_suite` 34, `lab_suite` 91 and `core_media_suite` 97 tests, all passing. **18 caught, 18 reverted cleanly**, driver exit 0. The failing tests include this round's new ones: LM3 also fails `DownlinkLoopTest.aRealBacklogIsDrainedAndTheEstimateFollows`; LM5 fails `DownlinkLoopTest.everySampleReadOrDrainedCountsInTheReadPosition`; KM5 fails the two warm-up-order tests; KM16 fails `MediaWarmupThreadTest.theControllersDefaultWarmUpRunsTheRealOneOnThatThread` |
| R1-9 | CI on the branch | GitHub Actions run **47739226276**, the push of b97fd14 (2026-12-07 02:59-03:06 UTC, 7 min 19 s): **success**. Android debug build, unit tests, lint: success in 5 min 39 s (job 146366337973). iOS xcframework, Swift tests on macOS, simulator build: success in 6 min 15 s (job 146366337689). Host tests (protocol, Kotlin, Swift Linux, differential, secure session): success in 7 min 17 s (job 146366337918). No re-run was needed (no Maven Central 429). The commit of this record changes only `docs/`, which the workflow's `paths-ignore` skips, so the code head's run is the branch's CI result |

### Mutants and the reviewer's plants
Each entry was applied once with the script's own exact-once replacement and run with the script's own suite function,
in a fresh clone of b97fd14 under `/tmp/claude-0/s/911974856728/scratchpad/u5-mut` (never this working tree). Each was
then reverted, and the clone was clean after every revert. The failed test names come from the JUnit XML. In a
`lab_suite` run with "of 39", the labhelper tests failed first, so Gradle stopped before the app's lab tests.

The reviewer's plants P1, P1b, P2, P3 and the execute-inline plant are the entries KM27, KM28, LM13, LM14 and KM21: the
same change on today's lines. P10 was applied as the reviewer planted it, both halves at once (`o.has(it)` and
`o.opt(k)`; LM16 is its first half alone).

| Id | Suite | Planted bug | Result: failing tests |
|---|---|---|---|
| LM6 | `lab_suite` | the backlog ignores the time since the timestamp (changed line) | caught, reverted (1 of 39 failed): CaptureBacklogGuardTest.theBacklogComesFromTheTimestampAndTheSamplesRead |
| KM15 | `media_suite` | the warm-up asked without a port (changed line) | caught, reverted (6 of 34 failed): CallMediaControllerTest: aPortThatAppearsAfterActiveWarmsUpBeforeItsOffer, aRingingCallIsWarmedUpWhenThePortAppears, theDevelopmentProviderNeverOffers, theDevelopmentProviderNeverWarmsUp, theWarmUpIsAskedOnceAtTheFirstRingingCallWithAPort, theWarmUpNeverStartsWhileACallsMediaRuns |
| KM17 | `media_suite` | a second with any zero frame counts as a zero second (changed line) | caught, reverted (2 of 34 failed): GatewayMediaPumpTest: allZeroSecondsAreCountedWhereverTheyFall, theStatsLineCarriesEncodeTimeCaptureSpacingZeroSecondsAndTheSendQueue |
| KM20 | `media_suite` | capture arrivals not timed (changed line) | caught, reverted (2 of 34 failed): GatewayMediaPumpTest: aChannelWithoutCountersAddsNoSendQueueSegment, theStatsLineCarriesEncodeTimeCaptureSpacingZeroSecondsAndTheSendQueue |
| LM8 | `lab_suite` | the guard drains whatever the mode (measure only lost) | caught, reverted (2 of 39 failed): CaptureBacklogGuardTest.measuringOnlyIsTheDefaultAndCountsWhatItWouldTrim; DownlinkLoopTest.aFixedInputDelayIsRequestedButNothingIsTrimmed |
| LM9 | `lab_suite` | trimming is the default | caught, reverted (1 of 39 failed): CaptureBacklogGuardTest.measuringOnlyIsTheDefaultAndCountsWhatItWouldTrim |
| LM10 | `lab_suite` | a drain that removed nothing counts as a trim | caught, reverted (2 of 39 failed): CaptureBacklogGuardTest.onlyADrainThatRemovedSomethingCountsAsATrim; DownlinkLoopTest.aFixedInputDelayIsRequestedButNothingIsTrimmed |
| LM11 | `lab_suite` | no age limit on the timestamp | caught, reverted (1 of 39 failed): CaptureBacklogGuardTest.aStaleZeroOrImplausibleTimestampIsUnknown |
| LM12 | `lab_suite` | no limit of two buffers on the estimate | caught, reverted (1 of 39 failed): CaptureBacklogGuardTest.aStaleZeroOrImplausibleTimestampIsUnknown |
| LM13 | `lab_suite` | **P2:** drained samples not counted in the read position | caught, reverted (2 of 39 failed): DownlinkLoopTest: aRealBacklogIsDrainedAndTheEstimateFollows, everySampleReadOrDrainedCountsInTheReadPosition |
| LM14 | `lab_suite` | **P3:** the backlog measured before the blocking read | caught, reverted (4 of 39 failed): DownlinkLoopTest: aFixedInputDelayIsRequestedButNothingIsTrimmed, aRealBacklogIsDrainedAndTheEstimateFollows, eachReadsBacklogIsMeasuredRightAfterItsRead, theLoopEndsOnAFailedReadOrSend |
| LM15 | `lab_suite` | the downlink thread keeps the default priority | caught, reverted (1 of 91 failed): HelperAudioThreadTest.theHelpersDownlinkThreadRunsAtUrgentAudioPriority |
| LM16 | `lab_suite` | **P10, first half:** every guard key present is logged | caught, reverted (1 of 91 failed): HelperBridgeTest.theGuardCountsAreLoggedAsNumbersOnlyWithTheirStart |
| LM17 | `lab_suite` | a downlinkStopped INFO is kept as `lastInfo` | caught, reverted (1 of 91 failed): HelperBridgeTest.theGuardCountsAreLoggedAsNumbersOnlyWithTheirStart |
| LM18 | `lab_suite` | `start_seq` always -1 | caught, reverted (1 of 91 failed): HelperBridgeTest.theGuardCountsAreLoggedAsNumbersOnlyWithTheirStart |
| LM19 | `lab_suite` | the bridge never asks to trim | caught, reverted (1 of 91 failed): HelperBridgeTest.aBridgeAskedToTrimSaysSoInItsStart |
| KM21 | `media_suite` | **execute-inline plant:** `MediaWarmupThread.execute` runs the task on the caller | caught, reverted (2 of 34 failed): MediaWarmupThreadTest: aTaskRunsOnItsOwnDaemonThreadAtBackgroundPriorityNeverOnTheCaller, theControllersDefaultWarmUpRunsTheRealOneOnThatThread |
| KM22 | `media_suite` | the warm-up thread keeps the default priority | caught, reverted (2 of 34 failed): MediaWarmupThreadTest: aTaskRunsOnItsOwnDaemonThreadAtBackgroundPriorityNeverOnTheCaller, theControllersDefaultWarmUpRunsTheRealOneOnThatThread |
| KM23 | `media_suite` | no warm-up request before the offer | caught, reverted (3 of 34 failed): CallMediaControllerTest: aPortThatAppearsAfterActiveWarmsUpBeforeItsOffer, aRingingCallIsWarmedUpWhenThePortAppears, theWarmUpNeverStartsWhileACallsMediaRuns |
| KM24 | `media_suite` | the warm-up may start while a call's media runs | caught, reverted (1 of 34 failed): CallMediaControllerTest.theWarmUpNeverStartsWhileACallsMediaRuns |
| KM25 | `core_media_suite` | the task catches Exception only | caught, reverted (1 of 97 failed): MediaWarmupTest.anErrorInTheWarmUpIsLoggedByClassAndGoesNoFurther |
| KM26 | `core_media_suite` | a refused task leaves `requested` set | caught, reverted (1 of 97 failed): MediaWarmupTest.aRefusedTaskIsLoggedAndALaterRequestMayTryAgain |
| KM27 | `media_suite` | **P1:** the zero-frame count is not reset each second | caught, reverted (1 of 34 failed): GatewayMediaPumpTest.allZeroSecondsAreCountedWhereverTheyFall |
| KM28 | `media_suite` | **P1b:** the frame count is not reset each second | caught, reverted (1 of 34 failed): GatewayMediaPumpTest.allZeroSecondsAreCountedWhereverTheyFall |
| KM29 | `media_suite` | the interval figures never restart | caught, reverted (2 of 34 failed): GatewayMediaPumpTest: allZeroSecondsAreCountedWhereverTheyFall, theStatsLineCarriesEncodeTimeCaptureSpacingZeroSecondsAndTheSendQueue |
| KM30 | `media_suite` | the stop line uses the interval figures | caught, reverted (2 of 34 failed): GatewayMediaPumpTest: allZeroSecondsAreCountedWhereverTheyFall, theStatsLineCarriesEncodeTimeCaptureSpacingZeroSecondsAndTheSendQueue |
| KM31 | `core_media_suite` | `FrameTiming.next()` forgets the last arrival | caught, reverted (1 of 97 failed): FrameTimingTest.theNextIntervalStartsEmptyAndMeasuresFromTheLastArrival |
| P10 | `lab_suite` | **P10, as the reviewer planted it:** every guard key present, with its raw value (`o.has` and `o.opt`) | caught, reverted (1 of 91 failed): HelperBridgeTest.theGuardCountsAreLoggedAsNumbersOnlyWithTheirStart |

### Not run, and why
- Nothing ran on a phone or a Mac: this round is host work only. The device questions of the U5 section stand.
  Question 3 now reads `trim_requests` and `trim_asked_ms`, since the guard only measures by default.
- `scripts/mutation-smoke.sh` as a whole: it also needs the Swift suites. The entries run are the ones this round adds
  or changes, and the 18 older entries on the files it changed (R1-8).
- `scripts/media-cross-test.sh`: the Opus profile, the codec and the vectors are unchanged.
- No Swift was changed, so no `swift test` beyond `scripts/test-protocol.sh`.

### Records for the coordinator
- **TEST_RESULTS:** R1-1 … R1-9 above. All are host or CI results; none is device or G2 evidence.
- **STATE:** U5 review round 1 fixed on `claude/audio-r2-u5`. G2-MEDIA stays BLOCKED. The guard measures only by
  default; the M-run decides whether trimming is ever turned on (`--ez sc_lab_trim_backlog true`).
- **BACKLOG:** none new.
