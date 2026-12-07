# Battery run without a debugger (ADR-0009 test plan): final design note

Status: **PROPOSED, design only.** Nothing here is implemented, built, tested, installed or run. The design starts
from design 3, the winner in all three judgements. It adds the best ideas of designs 1 and 2 and leaves out what a
judge found in conflict with a rule. Code facts were checked read-only on main **d2c947e** and on the unmerged
branches `origin/claude/ws-t-capture-f13` (F13, capture) and `origin/claude/ws-g-b9-restart` (F12, iPhone connect).
Platform behaviour marked **(doc)** comes from Android or Apple documentation. None of it has been checked on the
SM-A185N (Android 17) or the iPhone17,2 (iOS 27.2).

**Implementation status (2026-12-07; host checks and CI only, nothing installed or run on a phone; the record is
`docs/workstreams/BAT-1.md`):**
- **IMPLEMENTED, debug builds only, merged (branch `claude/bat1-histories` from main 92a4451):** the two histories of §4
  with the shared fixture of §4.1 (gateway §4.2 from `LinkTestController.log()`, iPhone §4.3 from
  `LinkSessionModel.note()`), the read-back of §5 (`scripts/mac/lk1-battery-readback.sh`), the clocks and brackets of §6
  as far as the report needs them, the report of §7 (`scripts/mac/lk1-battery-report.py`, with `--self-test` and
  `--merge-ios-dump`), the release-clean check of §9.5, and the §10 mutation entries that need no series (KH8–KH11,
  KH13, SH1–SH7, PH1–PH10, plus new KH17–KH18).
- **IMPLEMENTED, debug builds only, owner Q1 answered yes (D26), branch `claude/bat1-series` from main 733c958 (not
  merged when this was written):** the timed series of §3.1–§3.3. In `:synthrun`: `SeriesPlan`, `SeriesState` (the
  state file) and `SyntheticSeries` (arm, fire, next, end, stale, guard, stop, the reboot check). In `src/debug`:
  `SeriesAlarmReceiver` (`goAsync()`), `AndroidAlarmPort` (`setExactAndAllowWhileIdle(ELAPSED_REALTIME_WAKEUP, …)`,
  `FLAG_IMMUTABLE | FLAG_UPDATE_CURRENT`, request code 0x5EA1, gated by `canScheduleExactAlarms()`), the power
  observers, the extras `sc_synthetic_series` and `sc_synthetic_series_stop` (once per launch), and
  `src/debug/AndroidManifest.xml` with `SCHEDULE_EXACT_ALARM` and the non-exported receiver. In main:
  `SyntheticEventSender.sendOne`, `GatewayLinkSession.sendOneSyntheticEvent` and `LinkTestController`'s hand-off.
  Also `scripts/mac/lk1-battery-start.sh`, the read-back's stop step, the MESSAGES §10a note, the series rows of
  `check-release-clean.sh`, and mutation entries KH1–KH7, KH12, KH14–KH16 plus new KH22–KH26. The gateway now writes
  `arm`, `fire`, `next`, `end`, `stale`, `guard`, `power`, `send{refused, no_session}` and `proc{why:"alarm"}` itself,
  in the forms of `tests/fixtures/battery-history/records.tsv`. AUTOMATED_TEST_VERIFIED on the host (JUnit 5 and
  Robolectric); never run on a phone.
- **Where the code differs from this text (histories):**
  - privacy rows **G32, C24 and T5**, not G26 and C23: D22 took G26 and C23 on main, and `origin/claude/android-signin`
    uses G27–G31;
  - the gateway's debug wiring (`debugImplementation(project(":synthrun"))`, `DebugSyntheticRun`) went in before Q1:
    without the series it held only the history, which observes; §12 step 5 had put it after Q1 because it carried
    the receiver and the permission;
  - without an arm, a new gateway history starts with the debug extra `--ez sc_synthetic_history_new true` (once per
    launch) and its first record is `begin{why:"adb", phase, state, ready_n, auth}`;
  - the gateway writes `pw` after each tapped `send` with a seq (read on the history's own thread), not at a `fire`;
  - `arm`'s link facts are flat fields (`phase`, `state`, `ready_n`, `auth`): the record encoder has no nested
    objects;
  - `check-release-clean.sh` is written for bash 3.2, not zsh, so the CI Android job (Linux) runs it;
  - `SimCompanionCore` now depends on `SimCompanionProtocol` (the tap's state words come from `LinkState.allCases`);
  - `SyntheticEventNotifier`'s methods are `#if DEBUG` (a release build keeps an empty class);
  - a second fixture, `records.tsv`, pins the records an app writes itself (Kotlin and Swift check their keys and key
    order against it) and the series records (the report's schema check).
- **Where the code differs from this text (timed series, `claude/bat1-series`):**
  - no `pw` at the `arm` and none at the `fire` (§3.3 arm step 3, fire step 4): `pw` stays after each tapped `send`
    with a seq, as the merged recorder writes it. A fire's records come in this order: `fire`, then `next` (or `end`),
    then the tapped `send` and its `pw` from the link thread and the history's thread;
  - the state file has one more key, `next_t` (the next event's planned elapsedRealtime), so `fire.planned_t` and
    `late_ms` are right in a process the alarm started:
    `{"v":1,"id":…,"plan":"…","next":…,"next_t":…,"active":…,"armed_t":…,"boot_w":…,"last_t":…}`;
  - a series whose next alarm cannot be exact (the permission withdrawn mid-run, or `SecurityException` from
    `setExactAndAllowWhileIdle`) ends: `end{why:"exact_not_allowed"}` and `SYNTH series end id=N: exact alarms not
    allowed` (a new `why` word, in the report and in `records.tsv` too); it never sets an inexact alarm. At the arm the
    same case is the refusal `exact alarms not allowed`;
  - new log line `SYNTH series stop: no series active` (a stop with nothing active); the read-back sends the stop
    extra before its R2 copy (§8 step 11) and logs which line answered;
  - `SYNTH series refused: plan invalid (<word>)` adds the plan's refusal word; an arm refused for an invalid plan is
    recorded with `settle_s` 0 and `gaps_s` []; `exact` is `canScheduleExactAlarms()` at the arm, refused or not; the
    refused `arm`'s `series` is the id the arm would have taken;
  - a plan may omit `gaps` (`settle=<s>`: one event);
  - the wake: `PendingResult.finish()` is called by the thread that releases it (any thread may call it), not posted
    to the main thread. It is released once, when the hand-off has returned **and** the fire's own steps are done (the
    next alarm set, the state saved), so the CPU cannot sleep before the next alarm exists; the 5 s guard still
    releases it (`guard`) if the hand-off never returns. Never for the Pong;
  - `send{refused, no_session}` for an alarm in a process with no link thread is written by `SyntheticSeries`, not by
    the receiver; with a link thread but no session, `LinkTestController` logs `SYNTH not sent seq=N: no LK1 session
    running` through `log()` and the tap records the same;
  - every series step (arm, stop, fire, guard, power, the reboot check) holds one lock, the recorder's, so the
    records keep their order across the main, link and history threads;
  - the reboot check runs at the first record of each process (the recorder's `proc` hook), and again at arm, stop
    and fire;
  - the power observers are registered on the application context (`RECEIVER_NOT_EXPORTED`) while a series is active,
    and again in a process an alarm started;
  - `SyntheticRunHost` stays a `fun interface`: `sendOneSyntheticEvent(seq, done)` has a default that refuses
    (false), and `LinkSnapshot` gains `sessionRunning`. Main's hand-off returns false at once in a release build
    (`BuildConfig.DEBUG`), so R8 drops it;
  - tests (§9): the design's `:synthrun` test `everyEventIsAnExactAllowWhileIdleElapsedWakeupAlarm` is split. In
    `:synthrun`, `everyEventGetsOneAlarmAtItsTime` (fake alarm port). The exact, allow-while-idle, elapsed-wakeup and
    immutable checks are the Robolectric `DebugSyntheticRunTest.everyEventIsAnExactAllowWhileIdleElapsedWakeupAlarm`, so
    KH5 runs in `battery_app_suite`. `thePowerRecordCarriesDozePlugAndDebugger` is in `GatewayRunRecorderTest`
    (merged with the histories);
  - mutation entries (§10): KH3 plants "the next alarm waits for the hand-off" (`if (hold.released) scheduleNext(…)`):
    in this code the outcome never reaches the series, so this is the nearest form of "set in the outcome callback".
    KH7 removes the stored state's match (`takeIf { active && id && next }`). New: KH22 (the arm's exact check
    removed), KH23 (the exact check before each next alarm removed), KH24 (the 5 s guard removed), KH25 (the receiver
    exported), KH26 (`FLAG_MUTABLE`);
  - `lk1-battery-start.sh`: each check the owner must fix ("Alarms & reminders", READY, the iPhone's new history) is
    asked at most 3 times, then exit 4; "do not touch before" is the last planned event + 15 min (Mac clock,
    approximate); exits 2 for a plan the gateway refuses as invalid, 1 for a release build or no answer, 4 for the
    other refusals.

---------------------------------------------------------------------------------------------------------------------

## 0. Summary and what changed from the winner

The owner asked for "a longer run on battery with no debugger attached" (ADR-0009, the end of the test plan). The
run must keep the owner's per-state record without USB:
- BLE state;
- authentication;
- data arrival;
- the notification;
- the delay;
- a new event after silence (1, 5 and 15 min, and longer).
Results are read back after the phones are plugged in again.

The design has five parts:
1. **Stimulus.** The gateway gets a debug-only *series*, armed once over USB adb before the cables come out. Each event
   is fired by an exact allow-while-idle alarm, which wakes the gateway's CPU only at the event time, as an arriving
   SMS would. The wake ends when the record is handed to the link; it is never held for the probe's Pong. Between
   events the series sends nothing, holds no wake, and never starts, stops or restarts a session.
2. **Two debug-only histories of typed records**, one per phone, written on the phone when each event happens. They
   come from a strict whitelist of the apps' own log funnels: `LinkTestController.log()` on the gateway and
   `LinkSessionModel.note()` on the iPhone. They contain no free text, no identifiers and no keys.
3. **Read-back over USB after replug.**
   - Gateway: `adb exec-out run-as … cat`, read twice. The first copy must be a byte prefix of the second.
   - iPhone: a numbered dump through the existing live relay, with a count and a digest. The owner taps Dump, and taps
     it again if lines are missing.
4. **Delays without a shared clock.** Bracket events with the app in front, at the start and at the end, bound the
   offset between the gateway's and the iPhone's sleep-counting clocks as intervals. Every delay names its clocks.
5. **A new report, `lk1-battery-report.py`.**
   - Checks with an exit code cover only the tooling and whether the run counts as "on battery, no debugger".
   - The link's behaviour is reported as observations per event and per state, never as a pass or a fail.

**Grafted from the other designs:**

| From | Idea | Where |
|---|---|---|
| design 1 | One shared keep/drop fixture read by the Kotlin, Swift and Python tests | §4.1, §9 |
| design 1 | Notification id carries `gw_session_ms`, so delivered notifications match events without a clock | §4.3 |
| design 1 | Late-timer whitelist covers the F12 branch's `… fired N ms late` forms | §4.2, §4.3 |
| design 2 | Debugger and plug facts recorded per event: gateway `Debug.isDebuggerConnected` and plug type; iPhone `P_TRACED` (public `sysctl`, Apple QA1361), battery state and level | §4.2, §4.3, C9, C10 |
| design 2 | Invariant I1: an acked event means a `recv` record exists. A gap reads as "unknown", never "not received". Closed verdict set | §4.3, §7.4 |
| design 2 | The next alarm is set from the actual fire time, right after the send, never after the outcome | §3.3 |
| design 2 | Read-back integrity: R1 is a byte prefix of R2, and the copy matches `run-as sha256sum` | §5 |
| design 2 | Deep-sleep share per gap on both phones | §6.3 |
| design 2 | Short USB dry run (D0), cross-checked against the live capture | §8 |
| judges | `exchange_spanned_gateway_sleep` flag, because the probe Ping can wait for the next wake (§3.1) | §6.3, §7 |

**Removed or changed, because a judge found a conflict with a rule or a defect:**

| Item (design 3) | Why | Now |
|---|---|---|
| `USE_EXACT_ALARM` as an option | It is a permission meant for alarm-clock apps (judge 3) | `SCHEDULE_EXACT_ALARM` in the debug manifest only. The owner turns on "Alarms & reminders" for the dev app; the arm is refused while it is off |
| Re-dumps by relaunching the iPhone app with `devicectl … --terminate-existing -sc_synth_history dump:A-B` | A Mac-initiated phone action (judges 2 and 3) | The owner taps Dump again. The iPhone launch arguments and range dumps are removed |
| devicectl copy of the app's container | Needs a permission it does not need; not required | Not in this change |
| `LinkSnapshot` (main) used by `:synthrun` | Crosses the module boundary (judge 1) | `:synthrun` has its own `LinkFacts`; the debug adapter maps main's snapshot to it |
| Late-timer whitelist without the F12 forms | Misses `… fired N ms late` (judges 1 and 2) | Added |
| Gateway `^notifications (enabled\|disabled)` not kept | The b9 branch adds `notifications enabled (N ms after the central connected)` | Kept, with an optional `(N ms …)` |
| New privacy row "C20" | C20 already exists on main (C20–C22) | **C23** (free on main and on both branches); G26 and T5 are free too |
| "+776 lines" for the F13 report change | Wrong (judge 3) | Not repeated |
| Series lines through `log()` | Re-enters the tap | The series logs with `Log.i(SCLinkTest, …)` directly and writes its own typed records |

One owner decision blocked the run (§13, Q1); answered yes on 2026-12-07 (D26).

---------------------------------------------------------------------------------------------------------------------

## 1. Scope, and what the run cannot show

**In scope.** One battery run, BAT-1:
- both phones on battery, the iPhone locked and face up, the gateway's screen off;
- the phones stationary about 1 m apart;
- debug builds of the one combined build (F12 + F13 + this change);
- synthetic events only.

The report derives the conditions at each event: Doze, sleep, iOS relaunches, protected data, Low Power Mode. Every
other ADR-0009 state is listed as "not run on battery". The result is **G2-LIFECYCLE input, not a gate result**, like
EV-B04-BG-1…4. G2-LIFECYCLE stays BLOCKED, and the report has no pass criterion for it.

**What it cannot show:**
1. **That a person saw a notification when it arrived.** The report has three facts:
   - posted: the `add` completion;
   - delivered: iOS's own date, from `getDeliveredNotifications` at read-back;
   - still present at the owner's look before replug.
   Whether the screen lit up, or a banner or sound came, is not visible (Focus and Scheduled Summary are recorded only
   as settings).
2. **When the iPhone's radio received the event.** Only when the app's code ran. iOS's time before it woke the app is
   inside `send_to_recv`.
3. **Exact delays.** Two-clock delays are intervals; between the brackets, linear drift is assumed and checked
   (`drift_not_linear`).
4. **The gateway without wakes.** The alarm wakes the gateway's CPU at each event, so the run shows how the link
   carries an event when something wakes the gateway, as an SMS would.
   - It cannot say whether the gateway's own timers would have fired in Doze on their own. Their lateness is
     recorded.
   - (doc) An allow-while-idle alarm also gives the app a short temporary allowlist in Doze, and holding the
     exact-alarm permission may relax some background limits for the debug app. A release build without the
     permission could behave less favourably.
5. **Whether the probe Ping waited in the gateway's queue.** GATT units go one at a time, the next one after
   `onNotificationSent` (`GattServerTransport.kt:505-527`, `:820-831`). The wake ends at the hand-off, so the Ping can
   wait for the next wake. The report sees only that the gateway slept during the exchange
   (`exchange_spanned_gateway_sleep`), not which unit waited.
6. **Doze, if it did not happen.** If the gateway never entered deep Doze, or its CPU never suspended, the report says
   "not exercised". Samsung's sleeping-app lists have no API; only the owner's reading of the settings records them.
7. **The link's state between events.** Nothing is sampled, because sampling would be a wake. A suspended iPhone app
   records nothing.
8. **Records lost in small windows.**
   - a process killed between a receipt and its append;
   - iPhone records queued before the first unlock when the process ends;
   - gateway records at a sudden power loss (no fsync).
   Each becomes a gap or `outcome_missing`, never "not received".
9. **Why iOS ended or relaunched the app.** Only that a new process started in the background.
10. **Real SMS or call behaviour, statistics, battery cost.**
    - One run, one pair of phones, synthetic events only.
    - Debug builds: Swift `-Onone`, a debuggable APK.
    - Battery % is recorded only at events.
11. **The detail the whitelist drops** (BLE error text, reasons, RSSI). It exists only in a live capture on USB (D0).

---------------------------------------------------------------------------------------------------------------------

## 2. Base checked

- **main is d2c947e.** It contains the refusal merge after 5095990, which adds the gateway idle-pause lines
  `LK1 waiting for a new connection in N ms (failure n in a row)` (`LinkDriver.kt:777`) and
  `LK1 idle pause ended (<why>) after n failure(s) in a row` (`:522`).
- **Line references on main:**
  - `LinkTestController.sendSyntheticEvents` :345 and `log()` :487;
  - `MainActivity.applySyntheticEvents` :292, called once per launch at :255;
  - `GatewayLinkSession.sendSyntheticEvents` :179-191;
  - `SyntheticEventSender`: `start` :43, `sendNext` :62, `logOutcome` :90;
  - `LinkDriver.kt`: :756 `<STATE> timer ran N ms late`, :959 refresh timer, :1092 pairing confirmation code,
    :1140 probe deadline late, :1154 `no Pong within`, :1230 reconnect attempt, :1323 attempt timer late;
  - `LinkSessionModel.swift`: :119 synchronous `MainActor.assumeIsolated` envelope delivery, :506-517
    `syntheticEvent`, :613 `note()`;
  - `SyntheticEventNotifier.swift:39`: the notification id;
  - `CompanionLinkService.swift:40`: the process-start line;
  - `LocalNotifier.swift:35`: `removeAllDeliveredNotifications`.
- **`sendAcknowledged`** (`LinkDriver.kt:547-556`) hands the event and then the probe Ping to the transport in one
  call. The probe deadline runs on a Handler, whose uptime clock stops in deep sleep. A deadline more than 5 s late
  re-arms for another 10 s (`:1133-1147`).
- **The branches do not touch the tap points.**
  - Neither branch changes `log()`, `note()`, `syntheticEvent`, `SyntheticEventNotifier`, `SyntheticEventSender`,
    `MainActivity` or `LinkSessionView`.
  - The b9 branch changes `GatewayLinkSession` at :84, :94 and :194-212, so the new method there lands after that
    merge.
  - The b9 branch adds `S limit fired N ms late` (S = CONNECTING, AUTHENTICATING or NEGOTIATING),
    `reconnect attempt n: GATT setup limit fired N ms late`, `reconnect attempt n: back-off timer fired N ms late` and,
    on the gateway, `notifications enabled (N ms after the central connected)`.
  - The F13 `lt1-ios-filter.awk` keeps app Notice lines whose first word is `LK1`, so `LK1 HIST …` lines pass.
- **Build facts.**
  - App unit tests run only as `:app:testDevelopmentDebugUnitTest` (CI `ci.yml:113`).
  - `scripts/test-protocol.sh` runs `:protocol:test :core:test` without the SDK.
  - There is no `src/debug` or `src/release` source set yet.
  - Release has `isMinifyEnabled = true`.
  - Mutation-smoke id prefixes KH, SH and PH are unused on main and on both branches.

---------------------------------------------------------------------------------------------------------------------

## 3. Gateway: the timed series

**Owner Q1 answered yes (D26, 2026-12-07). Sections 3.1–3.5 are implemented on branch `claude/bat1-series`, debug
builds only (see the status at the top for where the code differs).**

### 3.1 Trigger and its limits (ADR-0009 decision 8a, PROPOSED, owner Q1)

**The alarm:**
- `AlarmManager.setExactAndAllowWhileIdle(ELAPSED_REALTIME_WAKEUP, plannedT, pi)`.
- `pi` is a `PendingIntent.getBroadcast` to a non-exported `SeriesAlarmReceiver` (debug manifest), with
  `FLAG_IMMUTABLE | FLAG_UPDATE_CURRENT` and one fixed request code. Only one alarm is ever pending.

**Permission:**
- `SCHEDULE_EXACT_ALARM`, in `src/debug/AndroidManifest.xml` only.
- The arm is refused (`exact alarms not allowed`) while `canScheduleExactAlarms()` is false. It never falls back to an
  inexact alarm.
- The owner turns on Settings → Apps → Special access → "Alarms & reminders" → SIM Companion (dev). The start script
  reads the state over USB with `appops get` and never sets it.

**The wake:**
- It is the alarm broadcast's own wake, kept through `goAsync()` until `sendOne` has returned on the link thread (the
  event and its probe handed to the transport). Then `finish()` runs.
- A 5 s guard calls `finish()` if that has not happened, and records `guard`.
- No wake lock is held for the Pong or between events. A stretched probe deadline is observed, not prevented.

**What the series never does:**
- start, stop or restart a session;
- advertise or connect;
- send anything between events;
- change a link timer or rule.

**Bounds:** gaps of at least 60 s, at most 24 events, and at most 24 h in all.

**What the alarm itself does, and how it shows:**
- Link timers that were due may run at the alarm's wake, as they would at an SMS's wake. Link records within 5 s after
  a fire are flagged `coincides_with_fire`.
- The BLE controller transmits the event and the probe.

**Rejected alternatives:**
- A Handler-timed series: in deep sleep it fires whenever something else wakes the gateway, so the silence is not
  controlled.
- A gateway button: the owner would wake the screen and end Doze.
- iPhone-sent events: a suspended app has no timers, and events go from the gateway to the iPhone.

**Amendment text, decision 8a (PROPOSED):**
> For the battery run, a debug gateway build can be armed once from adb (an activity extra, as in decision 8) with a
> bounded plan of synthetic events. Each event is fired by an exact allow-while-idle alarm that wakes the gateway's
> CPU for that event only, as an incoming SMS would. The wake lasts until the record is handed to the link, never to
> the probe's answer. The series never starts, restarts or reconnects a session, never touches advertising, sends
> nothing between events, and records a refusal instead of stopping. Release builds neither contain nor honour it.
> Both debug apps keep a history of typed records (no free text, no identifiers, no keys), read back over USB after
> the run. The series observes the link; it changes no link rule.

### 3.2 The plan

**Extras** (debug only; once per launch, like every launch extra):
- `--es sc_synthetic_series "settle=<s>;gaps=<s>,<s>,…"`;
- `--ez sc_synthetic_series_stop true`.

**Event times:**
- Event 1 fires at arm + settle.
- Event k+1 fires at the *actual* fire of event k + gap_k, set right after event k's send, not after its outcome. So
  every silence on the gateway's clock is at least its gap, and a missed Pong can never stall the plan.

**Bounds (`SeriesPlan`):**
- settle 60–3600 s;
- each gap 60–14 400 s;
- 1–24 events;
- total at most 86 400 s;
- digits only, no unknown or repeated key.
- Anything else is refused with an enum reason.

**BAT-1 plan:** `settle=900;gaps=60,300,900,1800,3600,60,300,900,3600,7200`.
- 11 events, planned at +15, 16, 21, 36, 66, 126, 127, 132, 147, 207 and 327 min.
- The 1, 5 and 15 min silences come early, probably before deep Doze, and again after 2 h, probably in Doze.
- 30, 60 and 120 min are the longer silences.
- The run takes about 5.5 h.

**D0 dry-run plan:** `settle=120;gaps=60,120,300`.

**Event numbers:**
- `seq = 1000·id + k` (1001, 1002, …).
- `id` = 1 + (previous id mod 99), kept in the state file across arms. adb events stay 1…N.
- The lock screen shows "Test event 2003".
- Matching is always by (seq, session_ms).

### 3.3 Lifecycle

**State file:** `noBackupFilesDir/sc-synth-series-v1.json`, for example
`{"v":1,"id":2,"plan":"settle=900;gaps=…","next":3,"active":true,"armed_t":…,"boot_w":…,"last_t":…}`.
It is written at arm, at each fire and at the end.

**Arm** (`MainActivity` → `controller.syntheticRun?.onLaunch(intent)`). The arm is refused, logged
`SYNTH series refused: <reason>` and recorded as `arm{refused}`, when:
- the build is a release build;
- the plan is invalid (with its reason);
- no LK1 session is running;
- there is no authenticated READY session;
- exact alarms are not allowed.

Otherwise:
1. Any active series ends (`superseded`) and its alarm is cancelled.
2. The history is rotated, keeping one `.prev` file.
3. `proc` and `arm` are written (plan, link facts, `pw`).
4. The observers are registered (§4.2).
5. Alarm 1 is set, the state saved, and `SYNTH series armed …` logged.

**Fire k** (`SeriesAlarmReceiver.onReceive` → `goAsync()`):
1. Load the state. If it is not active, or the alarm's id or index does not match the state, write `stale`, call
   `finish()` and stop.
2. Write `fire`: `planned_t`, `t`, `up`, `w` taken at `onReceive`, and `late_ms`.
3. Post to the link thread: `host.sendOneSyntheticEvent(seq) { main.post(finish) }`.
   - The send logs `SYNTH queued …` and later its outcome, or `SYNTH not sent seq=N: …`, through `log()`, and the tap
     records them.
   - With no link thread in this process, the receiver records `send{refused, no_session}` itself and calls `finish()`.
4. Take the power snapshot and write `pw{seq, …}`. This is done after posting, so the reads do not delay the send.
5. If k < count: set alarm k+1 at fire `t` + gap_k, save the state, and write `next`. Otherwise write `end done` and
   unregister the observers.
6. The outcome comes later on the link thread, through the tap. No wake is held for it.

**Process death:**
- (doc) A pending alarm survives. Its fire starts a process only for the receiver.
- The history gets `proc{why:"alarm"}`, `fire`, the refusal `no_session`, and the next alarm.
- The receiver never starts `LinkTestService` or a session (`START_NOT_STICKY` stays true).
- `TelephonyApplication` builds its graph lazily and starts nothing.

**Reboot:**
- (doc) Alarms are cleared.
- The first record after the boot (BootReceiver's session start is tapped) finds the state active, with a smaller `t`
  than the state's `last_t` or a `boot_w` off by more than 60 s. It writes `end gateway_restarted` and sets the state
  inactive.

**Force stop:** nothing is recorded. The report lists the missing fires (`fires_missing`).

**Owner's Stop, unpair, Bluetooth off:** the series goes on. Each event is refused and recorded.

### 3.4 Gateway log lines (tag SCLinkTest)

The series writes these with `Log.i` directly, not through `log()`, so the tap never sees them:
- `SYNTH series armed id=2 events=11 first_in_ms=900000 exact=yes`;
- `SYNTH series refused: release build | plan invalid (<why>) | no LK1 session running | no authenticated READY session
  | exact alarms not allowed`;
- `SYNTH series fire id=2 seq=2003 late_ms=412`;
- `SYNTH series next id=2 seq=2004 in_ms=300000`;
- `SYNTH series end id=2: done | stopped | superseded | gateway restarted`;
- `SYNTH series alarm ignored: not the current series`;
- `SYNTH series wake released by its 5 s guard`.

The send path keeps today's formats: `SYNTH queued seq=… t=… session_ms=…`, `SYNTH acked …` and `SYNTH not
acknowledged …`. New: `SYNTH not sent seq=N: release build | no authenticated READY session | no LK1 session running`
(`the link refused it` exists today).

### 3.5 Code layout: debug-only by build

**New pure-JVM module `apps/android/synthrun`**, like `:core`:
- JUnit 5, package `com.example.simcompanion.synthrun`.
- It depends only on `:protocol` (the LinkState names, for the tap's vocabularies).
- The app gets it through `debugImplementation(project(":synthrun"))` only, so release variants do not have it on
  their classpath.

**Contents:**
- `SeriesPlan.kt`: parse, bounds and encode.
- `SyntheticSeries.kt`: the state machine.
  - Ports: `AlarmPort`, `SendPort { sendOne(seq, done) }`, `PowerPort`, `LinkPort { facts(): LinkFacts }`,
    `SeriesStateStore`, `RunClock { elapsedMs, uptimeMs, wallMs }`, `log`.
  - `LinkFacts` is defined here, not in app code.
- `RunHistory.kt`: `Rec`, `JsonLine` (fixed key order; Ints, Longs, Booleans and enum words only), caps and rotate.
- `GatewayLineTap.kt`: the whitelist of §4.2.
- `Power.kt`.

**App `src/debug`** (debug variants of both flavors):
- `AndroidManifest.xml`: `SCHEDULE_EXACT_ALARM`, and the receiver with `exported="false"`.
- `gateway/synthrun/SyntheticRunFactory.kt`.
- `DebugSyntheticRun.kt`. It wires the ports:
  - the alarm;
  - the history sink: `noBackupFilesDir`, append under one lock;
  - the power port:
    - `isDeviceIdleMode`, `isDeviceLightIdleMode`, `isInteractive`, `isPowerSaveMode`;
    - `isIgnoringBatteryOptimizations`, `isBackgroundRestricted`;
    - `appStandbyBucket`;
    - capacity, `isCharging`, and the plug type from the sticky `ACTION_BATTERY_CHANGED`;
    - `Debug.isDebuggerConnected()`;
  - the state file;
  - `SystemObservers`: context-registered while a series is active, for screen on/off, power connected/disconnected,
    deep and light idle changed, and power-save changed. (doc) These are delivered when the system changes state
    anyway, and the series adds no wake.
  - It maps main's `LinkSnapshot` to `LinkFacts`.
- `SeriesAlarmReceiver.kt`.

**App `src/release`:** `gateway/synthrun/SyntheticRunFactory.kt` with `create(...) = null`.

**Main source set: the only shared edits**, a few lines each and none in the link logic:
- New `gateway/link/SyntheticRun.kt`: the interfaces `SyntheticRun { onLogLine(line); onLaunch(intent) }` and
  `SyntheticRunHost { sendOneSyntheticEvent(seq, done); linkSnapshot(): LinkSnapshot }`, plus
  `data class LinkSnapshot(phase, linkState, readySessions, auth)`.
- `LinkTestController`:
  - `val syntheticRun by lazy { SyntheticRunFactory.create(context, this) }`;
  - the `SyntheticRunHost` implementation;
  - in `log()`, after `Log.i`: `syntheticRun?.onLogLine(line)`.
- `GatewayLinkSession`: `sendOneSyntheticEvent(seq, debugBuild)`, using the same lazily created sender as the adb path.
- `SyntheticEventSender.sendOne(seq): Boolean`.
  - The body of `sendNext` moves into a private `sendEvent(seq)`, which keeps the same lines.
  - It refuses a release build and a session that is not authenticated READY.
  - It never touches `run`, so it never supersedes an adb series, and it never chains.
- `MainActivity.applySyntheticEvents` (:292): one line. The extra names live only in debug code.

**What a release build contains:**
- Not `:synthrun`, the receiver, the permission, the extra names or the history.
- `sendOne` and the host methods stay in main, unreachable (the factory returns null) and refused at runtime as
  today's sender is.
- Whether R8 strips them is reported by the release-clean check (§9.5).

---------------------------------------------------------------------------------------------------------------------

## 4. The histories

### 4.1 Rules for both phones

- **Typed records only.**
  - A record holds parsed integers, booleans and fixed enum words. A log line is never stored.
  - Lines that match no whitelist row are dropped. That covers the pairing confirmation code (`LinkDriver.kt:1092`,
    `LinkDriver.swift:1043`); CMD, PHONE, NOTIFY and CALLKIT lines; envelope dumps; `error: …` text; BLE detail and
    RSSI; reasons; PONG lines; and `LK1 HIST …`.
- **No identifiers:** no Bluetooth addresses, CoreBluetooth identifiers, session ids, epochs, install ids, boot ids,
  serials or pids.
  - The per-process READY counter `ready_n` and `handshake{mode:"RECONNECT"}` stand for "a new authenticated session".
  - A new READY means a new epoch (LINK.md §3).
- **Written when it happens.** Each record is appended synchronously before the next step, with its clocks taken when
  the line is logged.
  - Gateway: one `write(2)` of at most 400 B under one lock, without fsync or binder calls on the link thread.
  - iPhone: `FileHandle` seek, write and close; it survives a process death.
- **Clocks on every record:**
  - gateway: `t` = `elapsedRealtime` (counts deep sleep), `up` = `uptimeMillis` (does not), `w` = wall;
  - iPhone: `m` = `CLOCK_MONOTONIC` (counts sleep on Darwin; `CentralLinkPort.swift:145-147`), `u` = `DispatchTime`
    uptime (does not), `w` = wall.
- **Format:**
  - `v` (1), `i` (index from 0 per file) and `k` (kind) on every record;
  - one JSON object per line, UTF-8, at most 400 B, fixed key order.
- **Caps:**
  - 20 000 records or 2 MiB per file.
  - Link, power and app records stop at 18 000 and write one `cap`.
  - Series, `send`, `ack`, `recv` and `post` records go on to the hard cap and its final `cap`.
  - A 6 h run needs a few hundred records.
- **Debug only by build:** `:synthrun` and `src/debug` on the gateway, `#if DEBUG` on the iPhone.
- **Retention:** one previous generation (`.prev.jsonl`). The files go with the app and are never backed up.
- **One shared fixture** pins the whitelists: `tests/fixtures/battery-history/lines.tsv`, with rows
  `<side>\t<keep|drop>\t<line>\t<expected record JSON or ->`.
  - The `:synthrun` test reads the gateway rows and the Swift test the iPhone rows.
  - The report's self-test checks every expected record against its schema (C1), so the three lists cannot drift
    apart.
  - It includes:
    - the main and F12 late-timer forms;
    - the b9 `notifications enabled (N ms …)`;
    - `LK1 pairing confirmation code 123456` (drop);
    - `LK1 BLE FAILED (connect failed: <text>)` (keep, detail dropped);
    - `error: …` (drop);
    - CMD lines (drop).

### 4.2 Gateway history

**Files:** `noBackupFilesDir/sc-synth-history-v1.jsonl` (credential-encrypted storage, not backed up) and the state
file.

**Records written by the series:**
- `proc`: `why` (`first` or `alarm`), `vc`, and `boot_w` (= w − t).
- `arm`: series, settle_s, gaps_s, exact, `refused` (enum or null), link `{phase, state, ready_n, auth}`.
- `fire`: series, seq, planned_t, late_ms.
- `pw`: seq, deep, light, screen, saver, plug (`none|usb|ac|wireless|dock|other`), charging, pct, bucket, opt_exempt,
  bg_restricted, dbg.
- `next{seq, in_ms}`, `end{series, why}`, `stale{series, index}`, `guard{seq}`.
- `power{ev}`, where ev is `screen_on`, `screen_off`, `plug_on`, `plug_off`, `deep_on`, `deep_off`, `light_on`,
  `light_off`, `saver_on` or `saver_off`.

**Records from the tap** (every regex anchored; STATE = the LinkState names from `:protocol`; anything else is
dropped):

| Line | Record |
|---|---|
| `^SYNTH queued seq=(\d+) t=(\d+) session_ms=(-?\d+)$` | `send{seq, res:"queued", gw_t, session_ms}` |
| `^SYNTH acked seq=(\d+) after_ms=(\d+)$` | `ack{seq, res:"acked", after_ms}` |
| `^SYNTH not acknowledged seq=(\d+): no Pong by the probe deadline \(after_ms=(\d+)\)$` | `ack{seq, res:"no_pong", after_ms}` |
| `^SYNTH not acknowledged seq=(\d+): session ended before the Pong$` | `ack{seq, res:"ended"}` |
| `^SYNTH not sent seq=(\d+): (release build\|no authenticated READY session\|no LK1 session running\|the link refused it)$` | `send{seq, res:"refused", why}` |
| `^SYNTH series of (\d+) events, \d+ ms apart$` | `adb_series{count}` (the brackets) |
| `^SYNTH (refused\|stopped before seq=(\d+)): ` | `send{res:"refused", seq?, why}` (known texts mapped, else `other`) |
| `^LK1 state (STATE)$` | `link{ev:"state", state}` |
| `^LK1 (STATE) -> (STATE) on ([A-Z][A-Za-z]{1,40})$` | `link{ev:"transition", from, to, on}` |
| `^LK1 READY v\d+\.\d+ send_limit=\d+ B (authenticated\|UNAUTHENTICATED) session=(\d+)$` | `link{ev:"ready", auth, n}` |
| `^LK1 Noise (PAIRING\|RECONNECT) (as\|confirmed as) (initiator\|responder)` | `link{ev:"handshake", mode, role, confirmed}` |
| `^LK1 handshake failed: ` | `link{ev:"handshake_failed"}` (reason dropped) |
| `^LK1 (STATE) timer ran (\d+) ms late`, `^LK1 refresh timer ran (\d+) ms late` | `link{ev:"timer_late", what, late_ms}` |
| `^LK1 (CONNECTING\|AUTHENTICATING\|NEGOTIATING) limit fired (\d+) ms late$` (F12) | `link{ev:"limit_late", what, late_ms}` |
| `^LK1 reconnect attempt (\d+): (GATT setup limit\|back-off timer) fired (\d+) ms late$` (F12) | `link{ev:"limit_late", what, n, late_ms}` |
| `^LK1 reconnect attempt (\d+): timer ran (\d+) ms late` | `link{ev:"timer_late", what:"reconnect", n, late_ms}` |
| `^LK1 probe deadline ran (\d+) ms late` | `link{ev:"probe_late", late_ms}` |
| `^LK1 no Pong within \d+ ms: link quality dropped$` / `^LK1 record received: link quality recovered$` | `link{ev:"quality_dropped"}` / `{ev:"quality_recovered"}` |
| `^LK1 waiting for a new connection in (\d+) ms \(failure (\d+) in a row\)$` / `^LK1 idle pause ended \(` | `link{ev:"idle_pause", ms, n}` / `{ev:"idle_pause_end"}` |
| `^LK1 reconnect attempt (\d+)/\d+ in (\d+) ms$` | `link{ev:"reconnect_attempt", n, ms}` |
| `^central (connected\|disconnected)\b` | `link{ev:"central_on" \| "central_off"}` |
| `^notifications (enabled\|disabled)( \((\d+) ms after the central connected\))?$` | `link{ev:"cccd_on" \| "cccd_off", after_ms?}` |
| `^advertising service$` / `^advertising not started: ` | `link{ev:"adv_on"}` / `{ev:"adv_failed"}` |
| `^adapter off: link lost, GATT server closed \(central=(yes\|no)\)$` | `link{ev:"adapter_off", central}` |
| `^adapter on: GATT server opened again` / `^(error: )?adapter on: GATT server not opened` | `link{ev:"adapter_on"}` / `{ev:"adapter_failed"}` |
| `^start: GATT server, LK1 session` / `^stopped$` | `link{ev:"session_start"}` / `{ev:"session_stop"}` |
| `^start: after boot` (not `skipped`) / `^start: after boot skipped` | `link{ev:"boot_start"}` / `{ev:"boot_skip"}` |

**Example:**
```
{"v":1,"i":9,"k":"fire","t":813240431,"up":601412880,"w":1796546700534,"series":2,"seq":2001,"planned_t":813240020,"late_ms":411}
{"v":1,"i":10,"k":"send","t":813240446,"up":601412895,"w":1796546700549,"seq":2001,"res":"queued","gw_t":813240446,"session_ms":1912003}
{"v":1,"i":11,"k":"pw","t":813240452,"up":601412901,"w":1796546700555,"seq":2001,"deep":false,"light":true,"screen":false,"saver":false,"plug":"none","charging":false,"pct":91,"bucket":10,"opt_exempt":false,"bg_restricted":false,"dbg":false}
{"v":1,"i":12,"k":"ack","t":813240531,"up":601412980,"w":1796546700634,"seq":2001,"res":"acked","after_ms":85}
```

### 4.3 iPhone history

**File:** `Application Support/sc-synth-history-v1.jsonl`.
- It is created with `.completeUntilFirstUserAuthentication` and `isExcludedFromBackup = true`, following the
  `SmsNoticeMarkFile` precedent.
- Records are appended, never atomically rewritten, so the exclusion stays set.
- Nothing gets a weaker protection class, and the Keychain is not touched.

**Records:**
- `begin`: why = `button`, with a snapshot of state, auth, ready_n, place, pd, lpm, dbg.
- `proc{place, pd, dbg}` and `app{place, state, became_active}`.
- `pd{available}`: from the recorder's own `protectedData…` observers, seen only while the process runs.
- `link` records, the same kinds as on the gateway.
- `recv`, `post`, `nset`, `gap{lost}`, `cap`.

**Whitelist (`SyntheticRunLineTap`):**

| Line | Record |
|---|---|
| `^LK1 process start: app=(front\|background) protected_data=(yes\|no)$` | `proc{place, pd, dbg}` (dbg read then) |
| `^LK1 app (front\|background) state=([A-Z]+)( \(became active\))?$` | `app{…}` |
| state, transition, Noise, handshake failed, quality, probe late, `timer ran`, F12 `limit fired` and `reconnect attempt n: … fired`, as on the gateway | `link{…}` |
| `^LK1 READY v\d+\.\d+ send_limit=\d+ B (authenticated\|UNAUTHENTICATED) session=(\d+)( after (\d+) ms)?$` | `link{ev:"ready", auth, n, after_uptime_ms}`. Uptime clock; leaves out sleep |
| `^LK1 BLE (IDLE\|WAITING_FOR_BLUETOOTH\|BLUETOOTH_OFF\|NOT_ALLOWED\|UNSUPPORTED\|SCANNING\|FOUND\|CONNECTING\|DISCOVERING_GATT\|SUBSCRIBING\|READY\|DISCONNECTED\|FAILED)\b` | `link{ev:"ble", phase}` (detail dropped) |
| `^LK1 link up\b` | `link{ev:"link_up"}` |
| `^LK1 stopped$` / `^LK1 start: session with the Noise handshake` | `link{ev:"session_stop" \| "session_start"}` |
| **F17** `^LK1 start requested(: already running, nothing to do)?$` | `link{ev:"start_requested", running}` (EV-B04-BG-5 F17: the first process after a restart logged no session line) |
| **F17** `^LK1 BLE manager at process start: (created in (\d+) ms\|already there\|not created \(Bluetooth not allowed yet\)); background time left (unlimited\|(\d+) s)$` | `link{ev:"ble_manager", made, create_ms?, bg_left_s}` (`made` = created, already, not_created; `bg_left_s` −1 for unlimited) |
| **F17** `^LK1 BLE state restored by iOS: (\d+) peripheral\(s\), (\d+) connected, scan=(yes\|no), (\d+) pending connect\(s\) kept$` | `link{ev:"restored", peripherals, connected, scan, pending_kept}` (counts only; dropped before F17) |
| `^LK1 SYNTH recv seq=(\d+) state=([A-Z]+) authenticated=(true\|false) app=(front\|background\|locked-protected-data) gw_session_ms=(\d+)$` | `recv{seq, gw_session_ms, state, auth, place, pd, lpm, thermal, bat, pct, bg_left_s, dbg}`. The context is read then: `isLowPowerModeEnabled`, `thermalState`, `UIDevice.batteryState/Level` (monitoring enabled by the recorder), `backgroundTimeRemaining` (−1 in front), `isProtectedDataAvailable`, and `P_TRACED` via `sysctl(KERN_PROC_PID)` |
| `^LK1 SYNTH notification posted seq=(\d+) ok=(true\|false)$` / `^… not posted seq=(\d+): authorization=([a-z-]+)$` | `post{seq, ok, auth?}` |
| **new** `^LK1 SYNTH notification settings seq=(\d+) authorization=(\w+) alert=(\w+) lock_screen=(\w+) center=(\w+) summary=(\w+) sound=(\w+)$` | `nset{…}` (enum names) |

**Write before post (I1).**
- `syntheticEvent` calls a new Kit helper, `SyntheticIntake.receive(line:note:post:)`, which calls `note` (and so
  appends `recv`) before `post`. This makes the order a host-tested property.
- `MainActor.assumeIsolated` delivery is synchronous (:119), and the driver answers the probe Ping as a later record.
- So a gateway `acked` implies that a `recv` record exists unless:
  - the iPhone history has a gap or a cap there; or
  - the write failed (counted, and logged as `LK1 HIST write failed count=N`, which is not tapped).

**Notification id:** `sc-synthetic-<seq>-<gw_session_ms>-<uptime ns>`, built and parsed by Kit's
`SyntheticNotificationId`.
- The uptime suffix keeps it unique, so a duplicate receipt still shows twice, as today.
- `gw_session_ms` lets the delivered list match events without a clock.
- Ids of the old form are counted, not matched.

**Before the first unlock:**
- Records wait in memory (at most 64) and are written at `protectedDataDidBecomeAvailable`, followed by `gap{lost:n}`
  when any were dropped.
- No session runs before the first unlock (the trust cannot be read), so no `recv` can wait there.

**Dump through the live relay.**
- `SyntheticRunRecorder.dump()` logs with Logger subsystem `com.example.simcompanion.companion`, category
  `linksession`, Notice level, `.public`.
- It writes directly, not through `note()`, at 50 lines/s:
```
LK1 HIST begin n=42 bytes=9876 queued=0 lost=0
LK1 HIST 0/42 {"v":1,"i":0,"k":"begin",…}
…
LK1 HIST delivered seq=2001 gw_session_ms=1912003 date_ms=1796546700790   (one per new-form "sc-synthetic-" id; getDeliveredNotifications)
LK1 HIST end n=42 digest=1234567890123456789 delivered=11 old_form=0
```
- The digest is FNV-1a 64 over the UTF-8 payloads of records 0…N−1, each followed by `\n`, in decimal, so the privacy
  scan's hex rule does not trip. A golden vector is shared by the Swift test and the Python self-test.
- "New test history (debug)" rotates the file and logs `LK1 HIST new prev=<records>`.

**Debug UI** (`LinkSessionView`, the existing `#if DEBUG` section):
- "New test history (debug)";
- "Dump test history to log (debug)";
- the status "Test history: N records (M waiting for unlock, F write failures)".
- There are no launch arguments.

**Code:**
- `apps/ios/Sources/SimCompanionCore/SyntheticRunHistory.swift`: entirely `#if DEBUG`, Linux-testable.
  - Record types, `SyntheticRunLineTap`, `SyntheticRunHistory` (caps, queue, `dumpLines()`, digest).
  - `SyntheticRunStore` with memory and file implementations (protection and exclusion under `canImport(Darwin)`).
  - `RunClock`, `Fnv1a64`, `SyntheticIntake`, `SyntheticNotificationId`.
- `apps/ios/App/SimCompanion/Link/SyntheticRunRecorder.swift`: entirely `#if DEBUG`.
  - `@MainActor` shared recorder, Darwin clocks, the protected-data observers, the context reads (including `P_TRACED`),
    `newHistory()` and `dump()`.

---------------------------------------------------------------------------------------------------------------------

## 5. Read-back after replug (USB only; no private API, no system log archive, no devicectl)

**Gateway** (debuggable build; precedent `lk1-keystore-run.sh:49-50`, `:89`):
```
R1 (right after replug, before the end brackets):
adb exec-out run-as com.example.simcompanion.gateway.dev cat no_backup/sc-synth-history-v1.jsonl > battery-gw-STAMP-R1.jsonl
R2 (after the end brackets and the stop):
adb exec-out run-as com.example.simcompanion.gateway.dev cat no_backup/sc-synth-history-v1.jsonl > battery-gw-STAMP-R2.jsonl
adb shell run-as com.example.simcompanion.gateway.dev sha256sum no_backup/sc-synth-history-v1.jsonl   (hash only)
adb exec-out run-as com.example.simcompanion.gateway.dev cat no_backup/sc-synth-series-v1.json > battery-gw-series-STAMP.json
adb logcat -d -v epoch -s SCLinkTest:I > battery-gw-ring-STAMP.log      (cross-check C5; only SYNTH lines are read)
adb logcat -g > battery-gw-ringsize-STAMP.txt                           (sizes only)
```
R1 must be a byte prefix of R2 (the file is append-only), and R2's sha256 must match the phone's.

**iPhone:**
1. The readback script starts a new capture (`capture-lt1.sh`, readback stamp S2).
2. The owner opens the app (READY) and taps "Dump test history to log (debug)".
3. `lk1-battery-readback.sh` collects the `LK1 HIST` lines from `lt1-ios-S2.log` and merges the dumps by index.
   - Two dumps that differ at the same index fail.
   - It checks `n` and the digest. If records are missing, it asks the owner to tap Dump again (at most 3 times).
4. It writes `battery-ios-STAMP.jsonl` and `battery-ios-delivered-STAMP.json`.

---------------------------------------------------------------------------------------------------------------------

## 6. Clocks and delays

### 6.1 Clocks

| Value | Phone and clock | Counts sleep |
|---|---|---|
| `t`, `planned_t`, `gw_t`, `late_ms`, `after_ms`, `session_ms` | gateway `elapsedRealtime` | yes |
| `up` | gateway `uptimeMillis` | no |
| gateway `w` | gateway wall (network time only with Wi-Fi: no SIM, no NITZ) | n/a |
| `m` | iPhone `CLOCK_MONOTONIC` | yes |
| `u`, READY `after_uptime_ms` | iPhone `DispatchTime` uptime | no |
| iPhone `w`, delivered `date_ms` | iPhone wall | n/a |
| Mac action log | Mac wall, full date | n/a (never used in a delay) |

### 6.2 Brackets

**Bracket events.** The start bracket S and the end bracket E are each 5 adb events (`--ei sc_synthetic_event 5`),
on USB with the app in front.

**Why an acked event bounds its own delay.** For an acked event j queued at t_j, acked a_j later, and received at m_j:
- the iPhone handles the event before the Ping behind it;
- the gateway logs the ack only after the Pong.
So δ_j ∈ [0, a_j]. The report widens the lower end by 5 ms, because `t=` is read just after the hand-off.

**The offset.** Let θ = iPhone `m` − gateway `t`. Then θ(t_j) ∈ [m_j − t_j − a_j, m_j − t_j + 5].
- S is the intersection over at least 3 acked start events, each widened by 20 ppm × its distance to S's time. E is
  the same at the end.
- Linear interpolation: θ(t) ∈ [lo_S(1−f) + lo_E·f, hi_S(1−f) + hi_E·f], with f = (t − t_S)/(t_E − t_S).

**Battery event k:**
- δ_k ∈ [m_k − t_k − θhi(t_k), m_k − t_k − θlo(t_k)], intersected with [0, a_k] when acked.
- An empty intersection fails C7 for that event, and its delay is reported null with the reason.
- Every acked event also gives its own θ interval. If it misses the band, the report flags `drift_not_linear`.

**Wall clocks.**
- The same is computed on wall clocks and reported next to the monotonic result.
- Wall is used instead when a phone rebooted between S and E, and the report says so.
- Wall steps: a change of more than 50 ms in (w − t) on the gateway or (w − m) on the iPhone between two records is a
  `wall_step`, with its time.

### 6.3 Per-event figures (each with its clocks)

| Name | Clocks | Meaning |
|---|---|---|
| `gw_ack_ms` = `after_ms` | gateway `elapsedRealtime` only | queued → Pong. An upper bound of queued → receipt |
| `send_to_recv_ms` [lo, hi] and midpoint | gateway `elapsedRealtime` → iPhone `CLOCK_MONOTONIC`, via S and E (their dates given), linear drift assumed | queued → the app's code handled it |
| `recv_to_post_ms` | iPhone `CLOCK_MONOTONIC` only | receipt → `add` completion |
| `recv_to_delivered_ms` | iPhone wall only (`UNNotification.date`) | receipt → iOS's delivery date |
| `send_to_delivered_ms` [lo, hi] | the two rows above combined | the ADR's "send to notification" |
| `fire_to_send_ms`, `late_ms` | gateway `elapsedRealtime` only | stimulus figures, reported apart, never in the product delay |
| `silence_gw_s` | gateway `elapsedRealtime` | since the previous fire, and since the last link record |
| `silence_ios_s`, `ios_slept_share` | iPhone `m`; Δ(m − u)/Δm | since the app's previous record; how much of that time the iPhone slept |
| `gw_slept_share` | gateway Δ(t − up)/Δt | between the previous and this event's records |
| `gw_suspended_in_exchange_ms` | gateway Δ(t − up) from `send` to `ack` | above 50 ms: `exchange_spanned_gateway_sleep` (§1 item 5) |

---------------------------------------------------------------------------------------------------------------------

## 7. Report: `scripts/mac/lk1-battery-report.py LOG_DIR STAMP [--readback-stamp S2]`, and `--self-test`

### 7.1 Why a new script, and its inputs

**Why a separate script:** it keys on the histories, not on Mac trigger lines, and it keeps dates. Both branches
change `lk1-background-report.py`, and the new script imports nothing from it.

**Inputs:**
- R1 and R2;
- the series state;
- the gateway ring copy;
- `battery-ios-STAMP.jsonl` and the delivered list;
- `lk1-bat-STAMP.log`;
- `lt1-ios-*.log` and `lt1-android-*.log` of both stamps (brackets and the dump);
- the shared fixture (self-test).

### 7.2 Matching and window

- A gateway `send` (seq, session_ms) matches an iPhone `recv` (seq, gw_session_ms). Its `ack` is the first one with
  that seq after the `send`. A delivered entry matches on (seq, gw_session_ms). Duplicates are flagged.
- **Window:** from `arm` to the earliest of:
  - the plan's end + 15 min;
  - the first gateway `plug_on` or `screen_on` after the unplug;
  - the first unplanned iPhone `app front`.
- The brackets lie outside the window.

### 7.3 Output (JSON, `lk1-battery-report-STAMP.json`)

```
{ "report": "lk1-battery-report v1", "stamp": …, "inputs": {name: sha256}, "gateway_r1_prefix_of_r2": bool,
  "run": {"plan": …, "armed": {"gw_w", "gw_t"}, "unplugged_mac": …, "replugged_mac": …, "window": {…},
          "battery_run": bool, "battery_reasons": [...], "no_debugger": bool, "debugger_reasons": [...]},
  "clock_brackets": {"start": {"events", "theta_mono_ms": [lo,hi], "theta_wall_ms": [lo,hi], "at"}, "end": {…},
                     "drift_ppm": [lo,hi], "wall_steps": {"gateway": [], "iphone": []},
                     "basis": "gateway elapsedRealtime vs iPhone CLOCK_MONOTONIC, start/end brackets, linear drift assumed"},
  "gateway": {"processes", "doze": {"observed", "deep": [[from,to]], "light": [...]}, "suspended_s", "awake_s",
              "screen_on", "plug_in_window", "buckets", "late_timers", "link": [...], "fires_missing": [...]},
  "iphone": {"processes", "relaunches_in_background", "front_in_window", "pd", "low_power", "slept_s", "link", "gaps"},
  "events": [{"seq", "planned_t", "fired_t", "late_ms", "gap_class": "1m|5m|15m|30m|60m|120m", "occurrence": 1|2,
              "silence_gw_s", "gateway": {"pw", "link_state", "ready_n", "auth"}, "send", "ack",
              "iphone": {"recv", "post", "settings", "delivered": {"date_ms"} | null, "silence_ios_s", "slept_share"},
              "delays": {"gw_ack_ms": {"value", "clocks"}, "send_to_recv_ms": {"interval", "mid", "clocks"}, …},
              "verdict": "<closed set, 7.4>",
              "flags": ["late_fire", "late_outcome", "coincides_with_fire", "exchange_spanned_gateway_sleep",
                        "after_ios_relaunch", "first_after_recovery", "drift_not_linear", "duplicate"]}],
  "per_state": [ …7.5… ],
  "owner": {"seen_before_replug": "as typed", "touched": "as typed", "bracket_answers": [...]},
  "checks": [{"id": "C1", "ok", "detail"}, …], "missing": [...], "not_exercised": [...], "not_shown": [§1 list] }
```

### 7.4 Rules

**Checks** (exit 1 when one fails). They judge the tooling and whether the run counts; never the link.

| Id | Check |
|---|---|
| C1 | Schema and whitelist: every line parses; `v` = 1; known kind; only allowed keys and value types; strings only from the vocabularies; the shared fixture's expected records validate |
| C2 | iPhone completeness: the dump union covers 0…N−1, the digest matches, overlapping dumps agree |
| C3 | Gateway integrity: R1 is a prefix of R2; the sha256 matches; one `arm`; fires in order; each fire has a `send` before the next fire; each queued event has one `ack` or is listed in `outcome_missing` |
| C4 | History = live capture: the bracket events and every D0 event have the same seq, session_ms and `gw_t` as the line's `t=`; the iPhone `recv` is within 5 ms of the relay line's time |
| C5 | Gateway history ⊇ the SYNTH lines still in the logcat ring |
| C6 | Brackets: at least 3 acked front events at each end, and a non-empty θ |
| C7 | Delay bounds: every acked event in the window has a two-clock interval that meets [0, after_ms] |
| C8 | Privacy scan of both histories and the report: no hex run of 12 or more characters, no UUID or MAC form, no key outside the schema, no string outside the vocabularies (the owner's typed notes are exempt and kept apart) |
| C9 | Battery: every series event in the window has gateway `plug=none` and iPhone `bat=unplugged` (when a `recv` exists). Otherwise "not a battery run" |
| C10 | No debugger: gateway `dbg=false` at every fire, iPhone `dbg=false` at every `proc` and `recv` in the window. Otherwise "debugger attached" |
| C11 | Consistency: no acked event without a `recv` where the iPhone history is complete (I1); no `recv` without a gateway `send`; no duplicate `recv`; no series seq queued twice |

**Verdict per event** (closed set; an observation that never affects the exit code):
- `delivered, notification posted`;
- `delivered, post failed`;
- `delivered, not posted (authorization=…)`;
- `delivered, post result unknown`;
- `not received (no Pong by the deadline)`;
- `not received (session ended before the Pong)`;
- `refused at the gateway (<why>, link=<state>)`;
- `alarm did not fire (<restart|stopped|unknown>)`;
- `unknown (<which history lacks what>)`.

**Wording rules:**
- "Not received" is used only when the iPhone history is complete over the event (C2 ok, no `gap`, no process without
  records) and the gateway reports no Pong or an ended session.
- An acked event without a `recv` is "unknown" and fails C11.
- "Seen" is never claimed.

### 7.5 Per-state record (the owner's fields)

One row per gap class and occurrence, plus one row per recovery. The state is "both on battery, iPhone locked,
gateway screen off, stationary", with the observed sub-conditions (deep Doze or not, iPhone relaunched or not,
protected data).

| Owner's field | From | Shown as |
|---|---|---|
| BLE state | gateway `link` state, central, cccd, adapter and advertising; iPhone `ble`, transitions, `recv.state` | the state at the send and at the receipt; the transitions since the previous event on each side |
| Authentication | READY `auth` and `ready_n`; `handshake{RECONNECT}`; `recv.auth` | authenticated at the send and at the receipt; "new session (new epoch) since the previous event: yes or no" |
| Data arrival | `send`, `ack`, `recv` | the verdict |
| Notification | `post`, `nset`, delivered `date_ms`, the owner's look | posted / delivered (iOS date) / present at the look |
| Delay | §6.3 | `send_to_recv_ms`, `send_to_delivered_ms` and `gw_ack_ms`, each with its clocks |
| New event after silence (1, 5, 15 min and longer) | plan, `fire.t`, previous fire | `silence_gw_s`, `late_ms`, sleep shares |
| Event after recovery | the first event after a new authenticated READY that followed a loss | listed apart; "not exercised" when no loss happened |

**`not_exercised`** lists, for example:
- "gateway deep Doze not observed";
- "gateway CPU never suspended between events";
- "iPhone never had protected data unavailable at a receipt";
- "no link loss, so no event after recovery";
- "only one occurrence per gap class".

**Evidence:** `EV-B04-BAT-1`, the same shape as EV-B04-BG-3, with the scope warning "synthetic events, debug builds,
on battery, one run; G2-LIFECYCLE input, not a gate result".

---------------------------------------------------------------------------------------------------------------------

## 8. The owner's procedure (the owner does every phone action; nothing is installed here)

**Before (coordinator):**
- the combined debug build (F12 + F13 + this change) is merged, built and installed together with the owner, with the
  pairing kept;
- the owner has answered Q1.

**A. Settings: read out and recorded, changed only where marked.**
- **Gateway:**
  - "Alarms & reminders" for SIM Companion (dev): **turn on** (needed for the series);
  - Battery saver off;
  - the app's battery setting and Samsung's sleeping or deep sleeping lists: as they are, read out;
  - Auto restart: note the time if on;
  - Wi-Fi: as it is, noted;
  - charge at least 80 %.
- **iPhone:**
  - Low Power Mode, Focus, Auto-Lock;
  - Require Passcode: Immediately (noted; makes "protected data unavailable" mean locked);
  - Notifications → SIM Companion (dev): Lock Screen, Notification Center and Banners on; Scheduled Summary off;
  - Automatic Updates: noted;
  - Bluetooth on; charge at least 80 %.
  - Clear old "Test event" notifications from Notification Center.

**B. Dry run D0 (USB, about 30 min, same day, before BAT-1).** The same steps as C with plan
`settle=120;gaps=60,120,300`, with both phones staying on USB and the iPhone locked. The live capture runs throughout,
so C4 checks every event. D0 is never reported as a battery result. If C1–C8 or C11 fail, BAT-1 does not start.

**C. Start (about 20 min, at the Mac).**
1. Coordinator: `capture-lt1.sh 60`, then `lk1-battery-start.sh BAT1 default`.
   - The script makes read-only checks:
     - adb is present and a capture is running;
     - `appops get … SCHEDULE_EXACT_ALARM`;
     - `settings get global low_power` and `wifi_on`;
     - `dumpsys deviceidle get deep` and `light`;
     - the battery level;
     - `logcat -g`.
   - It stops with exit 4 and a message if "Alarms & reminders" is off, or if no authenticated READY is in the
     capture. The owner then fixes it (or taps Start on the gateway) and presses Enter.
2. Owner, iPhone: open SIM Companion from the home screen and go to the session tab. Wait for READY, then tap "New test
   history (debug)". The script waits for `LK1 HIST new`.
3. Start bracket: the script sends `--ei sc_synthetic_event 5` and checks 5 queued, 5 acked, 5 recv and 5 posted
   lines. The owner answers y/n: did 5 "Test event" notifications show?
4. Arm: the script sends `--es sc_synthetic_series "<plan>"`, checks `SYNTH series armed`, and prints the planned
   times and "do not touch before HH:MM" (Mac clock, approximate).
5. Owner:
   - iPhone: go to the home screen, lock it with the side button, and lay it face up.
   - Gateway: press the side button (screen off) and lay it face up about 1 m from the iPhone.
   - Unplug both cables and press Enter. The script logs the time.
   - Write down the time you leave (iPhone clock).

**D. During the run (about 5 h 40 min).**
- Do not touch, move or charge either phone, do not clear notifications, and do not unpair. Unpairing removes the
  delivered notifications.
- If you must touch a phone, write down the time (iPhone clock) and what you did.
- If a battery falls below 15 %, plug it in and note the time. Later events then show as "not a battery run".

**E. End (about 20 min, after the printed time).**
6. Owner, before plugging in: wake the iPhone without unlocking it. Expand the "Test event" group on the lock screen
   and tell the coordinator the numbers you see, and whether you touched a phone.
7. Plug both phones into the Mac. Do not open the apps yet. Coordinator: `lk1-battery-readback.sh STAMP`. The script
   copies R1 from the gateway and starts a capture (S2).
8. Owner: unlock the iPhone, open the app from the home screen, and wait for READY.
9. End bracket: 5 events and the y/n question.
10. Owner: tap "Dump test history to log (debug)". Tap it again if the script asks (at most 3 times).
11. The script sends `--ez sc_synthetic_series_stop true`, then copies R2, the sha256, the state and the ring.
12. Coordinator: `lk1-battery-report.py ~/simist-work/logs STAMP --readback-stamp S2`.

The owner spends about 20 minutes at the start and 20 at the end.

---------------------------------------------------------------------------------------------------------------------

## 9. Host tests

### 9.1 Kotlin `:synthrun` (pure JVM, no SDK)

Run with `./gradlew :synthrun:test`, added to `scripts/test-protocol.sh` and so to CI.

- **`SeriesPlanTest`:**
  - `theBat1PlanParses`;
  - `aGapBelowOneMinuteIsRefused`;
  - `aGapAboveFourHoursIsRefused`;
  - `settleOutsideOneMinuteToOneHourIsRefused`;
  - `moreThan24EventsAreRefused`;
  - `aPlanLongerThanADayIsRefused`;
  - `unknownOrRepeatedKeysAndNonDigitsAreRefused`;
  - `encodeThenParseIsTheSamePlan`.
- **`SyntheticSeriesTest`** (fake ports and clock):
  - `aReleaseBuildArmsNothing`;
  - `armWithoutAnAuthenticatedReadySessionIsRefusedAndRecorded`;
  - `armWithoutExactAlarmsIsRefusedNeverInexact`;
  - `everyEventIsAnExactAllowWhileIdleElapsedWakeupAlarm`;
  - `onlyOneAlarmIsEverPending`;
  - `theFireRecordKeepsThePlannedAndTheActualTime`;
  - `aLateFireStillLeavesTheWholeGapBeforeTheNext`;
  - `theNextAlarmIsSetAtTheFireNotAtTheOutcome` (a SendPort that never reports an outcome);
  - `aRefusedEventDoesNotEndTheSeries`;
  - `theWakeIsReleasedOnceAfterTheSendOnly` (`done` once, after `sendOne`, also when it throws);
  - `theGuardReleasesAWakeTheSendNeverReleased`;
  - `aStaleAlarmSendsNothing`;
  - `anAlarmInANewProcessUsesTheStoredStateAndRecordsTheProcess`;
  - `stopCancelsTheAlarmAndRecordsTheEnd`;
  - `aNewArmSupersedesAndRotatesTheHistory`;
  - `seqNumbersAreIdTimesThousandPlusIndex`;
  - `aRecordAfterABootEndsTheSeriesAsRestarted`;
  - `thePowerRecordCarriesDozePlugAndDebugger`;
  - `nothingIsSentOrScheduledBetweenEvents`.
- **`GatewayLineTapTest`:**
  - `everyFixtureRowGivesItsRecordOrIsDropped` (the shared fixture);
  - `neitherTheCheckCodeNorCommandLinesEverEnterTheHistory`;
  - `bothLateTimerFormsAreKept` (main `ran`, F12 `fired`);
  - `noFreeTextEverReachesARecord` (property over 1000 random suffixes);
  - `transitionsKeepOnlyEnumWords`.
- **`RunHistoryTest`:**
  - `keysComeInAFixedOrderAndValuesAreTyped`;
  - `linkRecordsStopAtTheirCapAndSeriesRecordsGoOn`;
  - `theHardCapEndsWithOneCapRecord`;
  - `clocksAreTakenWhenTheLineIsLogged`;
  - `rotateKeepsOnePreviousGeneration`.

### 9.2 Kotlin `:app`

Robolectric tests in `src/testDebug` for the debug-only code, and `src/test` for main. They need the SDK; on a host
without it they are BLOCKED, and CI and the Mac run them.

- `DebugSyntheticRunTest`:
  - `armSetsAnExactAllowWhileIdleElapsedWakeupAlarm` (`ShadowAlarmManager`);
  - `observersAreRegisteredOnlyWhileASeriesIsActive`;
  - `theHistoryFileIsInNoBackupFilesDir`.
- `SeriesAlarmReceiverTest`:
  - `anAlarmWithoutASessionStartsNothing` (no `LinkTestService` start; the refusal is recorded);
  - `goAsyncIsFinishedOnce`;
  - `theReceiverIsNotExported`.
- `MainActivitySeriesExtrasTest`:
  - `theArmExtraActsOncePerLaunch` (not on a recreation, not from Recents);
  - `theStopExtraStopsTheSeries`.
- `LinkTestControllerTapTest`: `logPassesEachLineToTheRunOnce`.
- `SyntheticEventSenderTest` (src/test, new cases):
  - `sendOneRefusesInAReleaseBuildWithItsSeq`;
  - `sendOneRefusesWithoutAnAuthenticatedReadySessionAndStopsNothing`;
  - `sendOneLogsTheSameQueuedAndOutcomeLines`;
  - `sendOneNeverSupersedesAnAdbSeries`;
  - the existing `start(count)` cases unchanged.

### 9.3 Swift (`swift test` on Linux)

`SimCompanionCoreTests/SyntheticRunHistoryTests.swift`, `#if DEBUG`:
- `everyFixtureRowGivesItsRecordOrIsDropped`;
- `noCommandPhoneOrCheckCodeLineEntersTheHistory`;
- `histDumpLinesAreNeverTapped`;
- `bothLateTimerFormsAreKept`;
- `aReceiptIsAppendedAtOnceWhenTheStoreIsWritable`;
- `beforeTheFirstUnlockRecordsWaitAndAGapCountsWhatWasLost`;
- `capsStopLinkRecordsFirst`;
- `aDumpNumbersEveryRecordOnceFromZero`;
- `theDigestMatchesTheGoldenVector`;
- `aReceiptIsNotedBeforeItsNotificationIsAsked` (`SyntheticIntake` order probe);
- `notificationIdCarriesSeqAndSessionMs` (build, parse, old form rejected);
- `theRecvLineIsByteEqualToTodaysFormat`;
- `theFileStoreAppendsReadsAndRotatesInATemporaryDirectory`.

The file protection and the backup exclusion are Darwin-only and are not tested on Linux. App code (the recorder, the
`note()` hook, the notifier lines, the buttons, `P_TRACED`) is built only by Xcode and is claimed as BUILD_VERIFIED at
most.

### 9.4 Python (`lk1-battery-report.py --self-test`)

It reads the shared fixture and the digest golden vector, and builds these cases:
- matching with a seq collision;
- bracket intersection and interpolation, and a planted clock error caught by C7;
- a run across midnight;
- a queued event without an outcome before a `proc` (`outcome_missing`);
- an acked event with no `recv` ("unknown", C11 fails);
- a dump merged from two partial dumps, and a digest mismatch;
- R1 not a prefix of R2;
- a planted hex id (C8);
- a plugged fire (C9);
- `dbg=true` at a fire (C10);
- no idle records → "deep Doze not observed";
- an exchange spanning gateway sleep (flag set);
- a wall step;
- an iPhone reboot (wall basis).

### 9.5 Release-clean check (`scripts/mac/check-release-clean.sh`)

Mac; recorded as run only when it actually runs.
- **Gateway `developmentRelease` APK:**
  - `aapt2 dump permissions` shows neither `SCHEDULE_EXACT_ALARM` nor `USE_EXACT_ALARM`;
  - the manifest has no `SeriesAlarmReceiver`;
  - the dex strings contain none of `sc_synthetic_series`, `sc-synth-history` or `SYNTH series`;
  - it reports, for information, whether `sendOne` survived R8.
  - Compiling `developmentRelease` at all proves that main does not reference `:synthrun`.
- **iPhone Release binary:** `strings` finds neither `sc-synth-history` nor `LK1 HIST`. This also verifies that the
  package's `#if DEBUG` is off in Release.

---------------------------------------------------------------------------------------------------------------------

## 10. Mutation smoke (`scripts/mutation-smoke.sh`; prefixes KH, SH and PH)

**New suites:**
- `synthrun_suite`: `:synthrun:test`. Needs no SDK.
- `battery_app_suite`: `:app:testDevelopmentDebugUnitTest --tests '*DebugSyntheticRunTest*' '*SeriesAlarmReceiverTest*'
  '*MainActivitySeriesExtrasTest*' '*SyntheticEventSenderTest*' '*LinkTestControllerTapTest*'`. BLOCKED without the
  SDK.
- `battery_report_suite`: `python3 -I scripts/mac/lk1-battery-report.py --self-test`.
- The existing `swift_suite`.

| Id | Planted bug | Caught by |
|---|---|---|
| KH1 | `GAP_S` minimum 60 → 1 | `aGapBelowOneMinuteIsRefused` |
| KH2 | next alarm at `planned_t + gap` | `aLateFireStillLeavesTheWholeGapBeforeTheNext` |
| KH3 | next alarm set in the outcome callback | `theNextAlarmIsSetAtTheFireNotAtTheOutcome` |
| KH4 | `return` after a refused send | `aRefusedEventDoesNotEndTheSeries` |
| KH5 | inexact `setAndAllowWhileIdle` | `everyEventIsAnExactAllowWhileIdleElapsedWakeupAlarm` |
| KH6 | `done()` before `sendOne`, or never | `theWakeIsReleasedOnceAfterTheSendOnly` |
| KH7 | stale-id check removed | `aStaleAlarmSendsNothing` |
| KH8 | tap widened to `^LK1 .*` | `neitherTheCheckCodeNorCommandLinesEverEnterTheHistory` |
| KH9 | F12 `fired` form removed from the tap | `bothLateTimerFormsAreKept` |
| KH10 | the matched line's tail kept in a field | `noFreeTextEverReachesARecord` |
| KH11 | link cap ignored | `linkRecordsStopAtTheirCapAndSeriesRecordsGoOn` |
| KH12 | `debugBuild` not checked at arm | `aReleaseBuildArmsNothing` |
| KH13 | `pw.dbg` constant false | `thePowerRecordCarriesDozePlugAndDebugger` |
| KH14 | receiver starts `LinkTestService` | `anAlarmWithoutASessionStartsNothing` |
| KH15 | arm extra applied on recreation | `theArmExtraActsOncePerLaunch` |
| KH16 | `sendOne` reuses `start(1)` | `sendOneNeverSupersedesAnAdbSeries` |
| SH1 | the iPhone tap accepts any `LK1` | `noCommandPhoneOrCheckCodeLineEntersTheHistory` |
| SH2 | records always queued | `aReceiptIsAppendedAtOnceWhenTheStoreIsWritable` |
| SH3 | queue overflow without a `gap` | `beforeTheFirstUnlockRecordsWaitAndAGapCountsWhatWasLost` |
| SH4 | digest without `\n` | `theDigestMatchesTheGoldenVector` |
| SH5 | dump numbered from 1 | `aDumpNumbersEveryRecordOnceFromZero` |
| SH6 | `post` before `note` in `SyntheticIntake` | `aReceiptIsNotedBeforeItsNotificationIsAsked` |
| SH7 | notification id without `gw_session_ms` | `notificationIdCarriesSeqAndSessionMs` |
| PH1 | match by seq only | collision case |
| PH2 | C7 removed | planted clock error |
| PH3 | bracket = union of intervals | bracket case |
| PH4 | dates dropped | midnight case |
| PH5 | acked without `recv` judged "not received" | I1 case |
| PH6 | C8 hex rule weakened to ≥ 32 | planted id |
| PH7 | `doze.observed` true without idle records | `not_exercised` case |
| PH8 | R1-prefix check removed | prefix case |
| PH9 | C10 ignores `dbg` | debugger case |
| PH10 | `exchange_spanned_gateway_sleep` never set | exchange case |

Exact `file|text|replacement` lines are fixed once the code exists. The smoke runs from a clean clone (CLAUDE.md), and
the script stops on a duplicate id.

---------------------------------------------------------------------------------------------------------------------

## 11. Files

**New files:**
- `apps/android/synthrun/build.gradle.kts`.
- `apps/android/synthrun/src/main/kotlin/com/example/simcompanion/synthrun/`: `SeriesPlan.kt`, `SyntheticSeries.kt`,
  `RunHistory.kt`, `GatewayLineTap.kt`, `Power.kt`.
- `apps/android/synthrun/src/test/kotlin/…/`: the four tests of §9.1.
- `apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/SyntheticRun.kt`.
- `apps/android/app/src/debug/AndroidManifest.xml`.
- `apps/android/app/src/debug/kotlin/com/example/simcompanion/gateway/synthrun/`: `SyntheticRunFactory.kt`,
  `DebugSyntheticRun.kt`, `SeriesAlarmReceiver.kt`.
- `apps/android/app/src/release/kotlin/com/example/simcompanion/gateway/synthrun/SyntheticRunFactory.kt`.
- `apps/android/app/src/testDebug/kotlin/…/`: `DebugSyntheticRunTest.kt`, `SeriesAlarmReceiverTest.kt`,
  `MainActivitySeriesExtrasTest.kt`.
- `apps/android/app/src/test/kotlin/…/LinkTestControllerTapTest.kt`.
- `apps/ios/Sources/SimCompanionCore/SyntheticRunHistory.swift`.
- `apps/ios/Tests/SimCompanionCoreTests/SyntheticRunHistoryTests.swift`.
- `apps/ios/App/SimCompanion/Link/SyntheticRunRecorder.swift`.
- `tests/fixtures/battery-history/lines.tsv` and `digest-golden.txt`.
- `scripts/mac/lk1-battery-start.sh`, `lk1-battery-readback.sh` and `check-release-clean.sh` (zsh).
- `scripts/mac/lk1-battery-report.py`.

**Edits:**
- `apps/android/settings.gradle.kts`: `include(":synthrun")` among the pure-JVM modules.
- `apps/android/app/build.gradle.kts`: `debugImplementation(project(":synthrun"))`.
- `LinkTestController.kt`: lazy `syntheticRun`, the `SyntheticRunHost` implementation, one line in `log()`.
- `GatewayLinkSession.kt`: `sendOneSyntheticEvent`.
- `SyntheticEventSender.kt`: `sendOne`, with `sendEvent` factored out.
- `MainActivity.kt`: one line.
- `SyntheticEventSenderTest.kt`: the new cases.
- `LinkSessionModel.swift`:
  - `#if DEBUG` recorder property;
  - one tap line in `note()`;
  - `syntheticEvent` goes through `SyntheticIntake` and passes `gwSessionMs`.
- `SyntheticEventNotifier.swift`: the new id, the settings line, and the delivered listing for the dump.
- `LinkSessionView.swift`: two buttons and the status.
- `scripts/test-protocol.sh`: `:synthrun:test`.
- `scripts/mutation-smoke.sh`: the suites and entries of §10.
- **Docs:**
  - ADR-0009: decision 8a and the battery run in the test plan;
  - `packages/protocol/MESSAGES.md` §10a: series seq `1000·id + k`, `sc_synthetic_series`, the notification id;
  - `PRIVACY_DATA_MAP`: new G26 (gateway history), C23 (iPhone history) and T5 (Mac copies); updated G20 and C18
    (the check code never enters a history), G21 (the new extras) and C15 (the id, the settings line, the delivered
    list);
  - TEST_PLAN; CLAUDE.md commands; STATE, BACKLOG (C04, B04) and TEST_RESULTS.

**Not edited:**
- either `LinkDriver`, the transports, `constants.json`, the proto or LINK.md;
- `CompanionLinkService` (the b9 branch rewrites `processStarted`);
- `lk1-background-report.py`, `capture-lt1.sh`.

---------------------------------------------------------------------------------------------------------------------

## 12. Implementation order (small commits, on a branch from main after the F13 and b9 merges)

0. Docs, PROPOSED:
   - ADR-0009 decision 8a and the test-plan text;
   - the MESSAGES §10a note;
   - the privacy rows G26, C23 and T5.
   The owner answers Q1 on this text.
1. Shared fixture, plus `:synthrun` with `SeriesPlan` and its tests. `settings.gradle.kts`, `test-protocol.sh`.
2. `:synthrun` `RunHistory`, `JsonLine` and `GatewayLineTap`, with tests driven by the fixture.
3. `:synthrun` `SyntheticSeries` and its tests (fake ports).
4. Gateway main seams:
   - `SyntheticEventSender.sendOne` with its tests;
   - `GatewayLinkSession.sendOneSyntheticEvent`;
   - `SyntheticRun.kt`;
   - `LinkTestController` (lazy property, host, `log()` line);
   - `MainActivity` line;
   - `src/release` factory, plus a `src/debug` factory that returns null for now.
   Check: both variants compile, and nothing changes at runtime.
5. Gateway debug wiring, **after Q1 = yes**:
   - `debugImplementation`;
   - debug manifest;
   - `DebugSyntheticRun`, `SeriesAlarmReceiver`, observers;
   - `src/testDebug` tests.
6. iPhone Kit: `SyntheticRunHistory.swift` (tap, store, queue, digest, `SyntheticIntake`, `SyntheticNotificationId`)
   with Linux tests.
7. iPhone App: `SyntheticRunRecorder`, the `note()` hook, `syntheticEvent` through `SyntheticIntake`, the notifier's id
   and settings line and delivered listing, the buttons.
8. `lk1-battery-report.py` with its self-test.
9. `lk1-battery-start.sh`, `lk1-battery-readback.sh`, `check-release-clean.sh`.
10. `mutation-smoke.sh` suites and KH, SH and PH entries.
    - Host checks: `:synthrun:test`, `swift test`, the report self-test, and the smoke from a clean clone.
    - Then CI (Robolectric).
11. Docs after verification: TEST_PLAN, CLAUDE.md, STATE, BACKLOG, TEST_RESULTS rows.

**Then:**
- the one combined Mac build of both apps (debug), plus a `developmentRelease` compile and `check-release-clean.sh`;
- install with the owner;
- D0, then BAT-1.

The results describe the combined build: F12 changes the NEGOTIATE and GATT_SETUP limits, so READY timings differ
from earlier runs, and the evidence record says so.

---------------------------------------------------------------------------------------------------------------------

## 13. Question for the owner (answered 2026-12-07: yes, D26)

**Answer (D26):** «آیا این لازم هست اگر لازم هست انجام بده» (is this needed? if it is needed, do it). It is needed
(no USB, no SIM and Doze leave no other way to fire an event at a planned time), so the answer is applied as **Yes**.

**Q1. May the debug gateway wake itself at each planned test event (ADR-0009 decision 8a)?**
- An exact alarm wakes the gateway's CPU once per event: at least 60 s apart, at most 24 times, only until the event
  is handed to the link.
- Between events nothing is sent and nothing is held awake. The session is never started or restarted.
- It needs you to turn on "Alarms & reminders" for SIM Companion (dev) on the gateway. The release build has neither
  the permission nor the code.
- **Yes:** the design as written.
- **No:** a series timed by the gateway's own Handler, without wakes. In deep sleep the events then fire whenever
  something else wakes the gateway, so the report can only say "silence not controlled", and the 1, 5 and 15 min
  silences cannot be guaranteed.

**Defaults** (not questions; the owner can change them when they read the procedure):
- BAT-1 is about 5.5 h. An overnight variant appends `,7200,7200` and then needs Auto restart and automatic iOS updates
  off.
- The gateway's Wi-Fi and the other phone settings stay as they are and are recorded.
- Lock-screen looks during the run are allowed if noted.
