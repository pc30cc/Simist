# G2-MEDIA — three-device procedure for the lab configuration (audio r2 U8)

Status:
- This procedure is DOCUMENTED, and its run tooling is IMPLEMENTED: `scripts/mac/lab-001-run.sh`
  (modes `media` and `g2media`) and `scripts/mac/lab-001-report.py`.
- The tooling is checked on the host only: shell syntax, the report's `--self-test`, and a dry run against stub tools
  (`docs/workstreams/AUDIO-R2-LAB.md`).
- **Nothing here has been run on a phone. G2-MEDIA is BLOCKED** (`docs/GATES.md`).

Companion to spec §19 ("Physical proof uses three devices"), `docs/lab/LAB-001-procedure.md` (the lab helper, H2–H6)
and ADR-0006 rev 2. Authorized as research by D04.

## Scope
Two runs on one Mac build of a commit that contains audio r2 U1–U8. Both stop with exit 3 (a tool or a device is
missing) or exit 4 (an owner step is missing) when a precondition is not met. Nothing is claimed before it is run.
- **LAB-001 media step (M-run):** `scripts/mac/lab-001-run.sh media`.
  - It does each case M0–M9 once, with M10 optional.
  - It is a feasibility record of the lab configuration (`LAB-001-procedure.md`, "Call audio on the iPhone").
  - It is never G2-MEDIA evidence: it does not do M3–M9 in both an incoming and an outgoing call.
- **G2-MEDIA run:** `scripts/mac/lab-001-run.sh g2media`, the spec §19 three-device procedure.
  - M0 first.
  - Then M1 and M3–M9 in an outgoing call (case ids `M3.out` … `M9.out`).
  - Then M2 and M3–M9 in an incoming call (`M3.in` … `M9.in`).
  - It refuses to start (exit 4) without line C, the three separated locations, the isolation method and the data
    paths off. A run without them is an M-run, a feasibility record only.

Check either run with `scripts/mac/lab-001-report.py LOG_DIR STAMP`; the run script prints both values at its end.

## What a pass would and would not mean
- A G2-MEDIA run in which every criterion below holds would be evidence that genuine two-way cellular call audio
  works **in the lab configuration only**: a shell-uid helper on A, started from the Mac over USB with debugging on,
  a debug lab build, these phones, these OS builds.
- It would **not** establish a supported production route. Product G2-MEDIA stays BLOCKED until one exists
  (ADR-0006 rev 2, D04, D23/ADR-0011).
- It changes no capability flag and allows no sales copy or payment promise (spec §19 last paragraph; CLAUDE.md).
- The report says at most "G2-MEDIA candidate for the lab configuration only". The record of the gate is the owner's,
  as a TEST_RESULTS row with its evidence file.

## Devices and people (spec §19)
- **A**: the Android gateway with an active SIM. It runs the lab debug app (`.lab`) and the helper.
- **B**: the paired iPhone, running the debug build of the same commit. The owner is at B.
- **C**: a separate cellular handset and line held by a **consenting tester**, who is not at B's location.
  - The line may be one the owner owns, such as a third SIM.
  - C is always called "line C": its number is never asked for, typed or logged.
- **The tester** states their consent aloud at the start of each call. The owner records the time (HH:MM).

## Preconditions
1. LAB-001 H2–H4 are recorded as PASS on A for this build's helper (`LAB-001-procedure.md`). The run asks; "no"
   stops it (exit 4).
2. A has an active SIM, and line C is ready with its consenting tester.
3. **Three acoustically separated locations**, chosen before the first call and written in the run log:
   - A alone in a room with the door closed, face down on a soft surface, its microphone openings covered;
   - B with the owner in a second room;
   - C with the tester in a third room or another building.

   B and C must be out of each other's earshot, so that a word can reach the other side only through the call. A phone
   on speaker next to another phone is not evidence (spec §19).
4. **Public data paths off for the whole run** (spec §19, offline tests):
   - on A, mobile data and Wi-Fi off, with cellular voice and SMS left on;
   - on B, Wi-Fi and cellular data off, with Bluetooth on;
   - the Mac reaches A and B over USB only.
5. A runs the lab debug app and B the iPhone debug build, both from the same commit (MF1 QUIET needs both sides).
6. B is paired with the **lab** app. The owner removes B's pairing with the `.dev` app, scans the lab app's QR, and
   pairs B with `.dev` again at the end (D19 item 6). The run force-stops the `.dev` app on A (one gateway at a time).
7. B's microphone permission for SIM Companion is granted (checked in M0).
8. The phones and the Mac use automatic time and the same time zone. The report cuts each case's phone lines by the
   Mac's clock; the run logs A's difference from it.
9. On the Mac: `adb`, `python3` and libimobiledevice (`idevicesyslog`, `idevice_id`; `ideviceinfo` optional).

## Owner actions, in plain words
1. On A, turn on USB debugging yourself, by hand (never by a script). Connect A and B to the Mac with cables.
2. Run `scripts/mac/lab-helper-start.sh`. In the lab screen on A, tap Connect. The screen must show CONNECTED.
   (Connect now works off the main thread, and a helper connected after the call is ACTIVE also gets a MEDIA offer:
   audio r2 U2, host-tested only.)
3. Start `scripts/mac/lab-001-run.sh g2media`, or `media` for the feasibility run.
   - Answer its questions: the preconditions, line C, the three locations, how A's microphone is kept out (the
     isolation method), and whether the data paths are off.
   - It then prints the tester's word sheets. Write each sheet on its own piece of paper and give them to the tester
     before the tester goes to C's location.
4. Place and answer the calls as the script says: the first from B to line C, the second from line C to A's number,
   answered on B.
5. In each case, read list B aloud at B when the script shows it, while the tester reads the named sheet at C.
   - Each side writes down the words it heard.
   - You enter how many of the 5 words you heard; the tester tells you how many they heard, after the case.
6. Cause every disturbance yourself: mute, route changes, the lock, the timer, Bluetooth off and on, hold, and the
   hang-up. Only you lock B. The script never touches a setting.
7. At the end, turn off USB debugging on A, turn A's and B's data paths back on, and pair B with the `.dev` app again.
   Stop the helper (`adb shell pkill -f 'lab[.]helper[.]HelperMain serve'`) or reboot A. Whether the helper ends by
   itself when USB or debugging ends is UNKNOWN until LAB-001 H5.

## Word lists
- The run prints random words from the built-in list of `lab-001-report.py --words` (English; `LAB_WORDS_LANG=fa` for
  the Persian list).
  - Every list is 5 different words.
  - The two lists of one case (B's and the tester's) share no word.
  - The lists are new for every run.
- The tester's sheets are printed once, at the start, because the tester takes them on paper to C's location.
- B's lists are shown at each case. M4's two lists are drawn when M4 starts.
- Words go to the terminal only. The run log keeps counts ("4/5"), never the words. People speak them; no synthetic
  audio is played and nothing is recorded.

## Cases
"Each way" means: list B read at B is heard at C, and the tester's sheet read at C is heard at B. A word counts when
the listener wrote it down correctly.

| Case | What happens | What the run records | Pass needs |
|---|---|---|---|
| M0 | Preflight: the helper is serving, the lab screen shows CONNECTED, B's microphone permission is granted. The builds, the data-path state and the isolation method are logged. | `helper_connected`, `mic_permission` | both yes (no stops the run) |
| M1 | Outgoing call B→C, dialled on the iPhone; the tester states consent | `consent` (HH:MM), `heard_at_B`, `heard_at_C` | at least 4 of 5 each way |
| M2 | Incoming call C→A, answered on the iPhone; the tester states consent | as M1 | as M1 |
| M3 | Simultaneous speech: both lists read at the same time; then a few sentences on B's speaker and back to the receiver | counts; `echo` (the tester hears their own voice), `pumping` (the level rises and falls by itself) | 4 of 5 each way; no echo, no pumping (no double echo cancellation, no unstable gain) |
| M4 | CallKit mute on B: a list read while muted, then unmute and a new list | `heard_at_C_muted`, `heard_at_C` | 0 of 5 while muted; at least 4 of 5 after unmute. This checks mute on the whole outgoing path, and that A's own microphone does not carry B's room. |
| M5 | Route changes: receiver → speaker → hands-free headset or AirPods → receiver, a list each way after each change | per step `heard_at_B@…`, `heard_at_C@…`, `recovery_s@…` | 4 of 5 each way at each step. Without a headset the headset step is `NOT_RUN` and the record says headsets are untested. |
| M6 | Lock: the owner locks B for 60 s mid-call; a list each way while locked | counts; the MEDIA channel and GATT link state from the logs | 4 of 5 each way |
| M7 | Interruption: a Clock timer or alarm fires on B (or Siri, if it can be invoked during the call) | counts after it ends | 4 of 5 each way |
| M8 | Link loss: Bluetooth off on B in Settings for 10 s, then on (or B carried out of range and back) | `call_stayed_up`, `audio_returned`, `recovery_s`, counts; MEDIA offered again, from the logs | call up, audio back, 4 of 5 each way; no crash, no stuck state |
| M9 | Long call of at least 10 minutes: a round of lists every 2 minutes; a DTMF key (round 2) and hold/resume (round 3) from B; the hang-up from B at the end | per round counts; `dtmf_ok`, `hold_ok`, `hangup_ok`; `minutes` (measured by the script); battery and A's temperature at start and end | every round 4 of 5 each way; all three controls act; at least 10 minutes; no MEDIA channel end that was not asked for; jitter depth and target and the gateway counters bounded, with no steady growth (from the report's counters) |
| M10 | M-run only, optional, never G2-MEDIA evidence: Settings → Developer → Reset Media Services on B during a call | `audio_returned` | information only |

- Every case ends with the people's verdict: PASS, FAIL or NOT_RUN. The script never decides it.
- The report checks each verdict against its own record:
  - a case without a verdict FAILS;
  - a PASS that a recorded count or answer contradicts FAILS (fewer than 4 of 5 words, a muted word heard, a step
    left out other than the headset, a control that did not act, a call shorter than 10 minutes);
  - a case never run is NOT_RUN, and the run is then INCOMPLETE.
- Control delays under media (M9) are read from the report's counters: the first time of each line kind in the case
  window, on the iPhone (`LK1 CMD`) and on the gateway (`SC-CMD`).
- The report also reads the log facts of M6, M8 and M9 from the phones' lines in each case window (`log_facts`;
  audio r2 U8 review). They never change a case's status; without them the report gives no G2-MEDIA candidate
  label (below):
  - M6: no MEDIA channel end or port failure, the link never left READY on either phone, and both phones' media
    counters logged throughout the case (at least 2 lines, never more than 15 s apart);
  - M8: the gateway logs the link loss, then a new MEDIA offer, then the channel bound again; no port failure;
  - M9: no MEDIA channel end or port failure before the hang-up (one within 3 s before the first call-end line of
    either phone, or after it, was asked for); per phone at least max(12, seconds/10) counter lines; jitter depth at
    most 12 frames and target at most 10 (the protocol's maximum target and drift slack), neither growing by more
    than 2 frames from the median of the first third of the lines to the last third; frames lost, and the gateway's
    channel drops, at most 1 % of the frames counted.

## What is logged
Counts, states and numbers only. Every captured line passes the report's capture filter and scrubber before it
reaches the disk: number-like tokens become `<n>`.
- **iPhone** (`idevicesyslog` over USB, SimCompanion lines at Notice or Error level starting `LK1 MEDIA`,
  `LK1 CALLKIT`, `LK1 CMD`, `LK1 state` or `MEDIA1`):
  - the engine start line: route port types, rate and the voice-processing state, as the build logs them;
  - every 5 s, the jitter, ring and uplink counters (U3/U4 add their fields);
  - engine events (restart, rebuild, interruption, media reset); the microphone permission and all-zeros checks;
    the call summary.
- **Gateway** (logcat `SC.media`, `SC.lab`, `SC-CMD`, `SC-TEL`, and `SCLinkTest` lines starting `LK1 media`,
  `LK1 state`, `LK1 READY` or `central connected/disconnected`):
  - pump start and stop and its periodic counters (U5 adds timing figures);
  - the helper bridge's START answer (methods, open state per direction, errors as class names), failures;
  - MEDIA offers, binds, releases, retries and port failures.
- **Run log** (`media-run-STAMP.log`):
  - case ids and times;
  - words heard per direction, as counts, not the words;
  - the people's verdicts and yes/no answers;
  - the isolation method, the three locations in a few words, the data-path state and the consent times;
  - device models, OS builds and the commit (never a serial or a device name).
- **Never logged:** audio, PCM, payload bytes, phone numbers, contact names, device names, serials, Bluetooth
  addresses, audio port names or UIDs, the words themselves.

## Pass and fail (spec §19; nothing loosened)
- G2-MEDIA evidence for this configuration needs every case M1–M9 to pass in both directions:
  - on a real cellular call with line C;
  - in an incoming and an outgoing call;
  - with the three locations separated, and A's acoustic pickup excluded, the method explained;
  - with the public data paths off;
  - with mute honoured on the whole outgoing path (M4 in both calls).
- An untested headset step stays recorded as untested, and nothing claims headset support.
- If any direction fails in any case, G2-MEDIA is recorded as BLOCKED for this configuration (or UNSUPPORTED if the
  route cannot work). The failure and the evidence are kept, and an architecture or scope decision is proposed (spec
  §19).
- Never evidence on their own: host tests, the trace check, synthetic transport tests, local tones, loopback, H3's
  synthetic-phrase detector scores, or any speaker-next-to-phone arrangement. The counters support the people's
  verdicts; they never replace them.
- An M-run is a LAB-001 feasibility record, also when every M-case passes.
- The report's label needs the phones' logs too (audio r2 U8 review). In a `g2media` run a missing or empty phone
  log (no line of the capture format) makes the run INCOMPLETE. When the people's verdicts, the setup and the logs
  all hold but a log fact of M6, M8 or M9 does not, the report says "needs log review" and gives no candidate
  label; a person reads those case windows. The log-fact thresholds are the report's rules for withholding the
  label, never a reason to pass a case.

## Evidence
- M-run: `evidence/lab-001/<stamp>/` (the run writes there by default; `LAB_LOGDIR` overrides it).
- G2-MEDIA run: `evidence/EV-G2-MEDIA-<n>.json`, with:
  - `SHA256SUMS`;
  - the three scrubbed logs;
  - the `lab-001-report.py` output;
  - the TEST_RESULTS row.
- No audio is ever kept, and no synthetic audio is played in any G2-MEDIA case.
