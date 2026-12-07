# SIM-CONTROL-1 — SMS and call control over the authenticated link, with a real SIM (procedure)

Status: **RUN ONCE** on 2026-12-06 (`evidence/EV-SIM-CONTROL-1-1.json`, TEST_RESULTS #203–#206; written by WS-C on
2026-12-04). Outcome, with one SIM of carrier 1 in the gateway and the owner's own line: DEVICE_VERIFIED for that
phone, SIM and carrier only, app in front: C0, S1, X1, X2, S2, C3, C4 and C5. C1 passed in the report but is not
counted: it was dialled twice and the run was not stopped (section 6). FAIL in the report: S1 and X1 (193457), C2
and C3 (194102), C0 (202314, most likely a capture loss); S1, C3 and C0 passed in another capture, C2 did not. C1
and C2 need a clean re-run; E1 stays host only. The coordinator runs it with the owner and a consenting
participant (D15). Whatever has not passed on the phones stays **AUTOMATED_TEST_VERIFIED on the host only**.

Scripts: `scripts/mac/sim-control-run.sh` (guided steps, time stamps, the gateway's `SC-CMD`/`SC-TEL` lines) and
`scripts/mac/sim-control-report.py LOG_DIR STAMP` (per-case verdict, privacy scan). Host checks of the tooling (CI):
`sim-control-report.py --self-test` and `sim-control-preflight-report.py --self-test` (synthetic lines in the real
logcat and idevicesyslog formats: every case's PASS, a FAIL for every check, C3's CONDITIONAL for HOLD/UNHOLD refused
with `ACTION_NOT_SUPPORTED`, the privacy scan) and
`scripts/check-sim-control-cases.sh` (the run scripts' default case lists under zsh, and the run script's keyed line
tag, run with a fictional number). Code under test: the gateway's
`gateway/command/CommandRouter.kt` over the WS-T executors, and the iPhone's `SimCompanionCommands` through its
development screen ("Command test (development)" under the LK1 session tab, `CommandDevView.swift`).

## 1. What this run can and cannot show
- It can show, for **one** gateway phone, **one** SIM and **one** carrier, at one place and time: that commands from
  the iPhone reach the carrier once, that the observed outcomes come back with their own meanings, that the gateway
  refuses duplicates and stale commands, and that no number or text reaches the logs.
- It does **not** show: other phones, SIM 2 or dual-SIM behaviour, call waiting, other carriers, roaming, delivery
  reports on other networks, background or locked-iPhone behaviour, any call **audio** (G2-MEDIA is separate, spec
  §19), or anything about emergency calls.
- **Never evidence:** a simulator, a mock, loopback, a self-managed test connection, a call between the two test
  phones' own lines, speakerphone next to the other phone, synthetic tones, or any step the report marks NOT_RUN or
  HOST_ONLY. A person's "yes" without the matching log lines is not a PASS.

## 2. People, phones, consent
- **Owner:** works both test phones (the Android gateway with the test SIM, the iPhone with the companion app).
- **Participant:** a person who owns the **consenting line** (the other handset) and has agreed, in writing and
  before the run, to receive a few made-up SMS and short test calls from the test SIM, to call and text it, and to
  have the run logged **without** their number. They may stop at any time. Without that written consent the run does
  not start.
- **The line's tag:** the run log names the consenting line only by a **tag keyed by a secret kept on the Mac
  only**: 8 hex digits, in two groups of four, of an HMAC-SHA256 of the number (`line_hash` in
  `sim-control-run.sh`). The key is `~/simist-work/.sc-line-key` (32 random bytes as hex). The run script makes it on
  its first run: it writes the key in full to a new file of mode 600 and then links that file to the key's name, so
  a run that stops on the way leaves no short key. It refuses a key file that others can read or that does not hold
  32 bytes, and a number with fewer than 7 digits. The key is never printed, logged, committed, pasted in a chat or
  put in an evidence bundle. Like everything in `~/simist-work`, it is in the Mac's own backups. Without the key
  nobody can test a guessed number against the tag. A plain hash of a number gives no such protection, because
  trying every number of a country reverses it. The run script before cb7f9ec (on main until the merge of
  claude/sim-line-hash) logged such a plain hash (`consenting line sha256 …`, the runs of 2026-12-06). The tag is
  never committed to the repo either (section 5). A new key gives new tags, so tags made under different keys cannot
  be compared.
- Content: made-up texts only (no personal content, no codes, no links). No emergency number is ever typed, dialled
  or texted on any phone in this run. No premium or short-code number.
- Cost: each SMS and call is charged to the test SIM; the owner accepts that before the run.

## 3. Preparation (coordinator, on the Mac)
1. Build both apps at the WS-C commit or later (`scripts/build-android.sh development debug`; the iOS app on the
   Mac). Install them as in the earlier LK1 runs.
2. On the gateway: insert the test SIM. In the app's dial pad (WS-T `DialerActivity`) the owner taps the permissions
   button and allows SEND_SMS, READ_SMS, RECEIVE_SMS, READ_PHONE_STATE, CALL_PHONE, READ_CALL_LOG, READ_CONTACTS and
   POST_NOTIFICATIONS, then accepts the request to make the app the **default phone app**. No role, app-op or
   permission is granted with `adb`. The script logs whether the app holds the dialer role.
3. Pair the phones by QR (ADR-0007 rev 2) if they are not paired; start the LK1 session on both. The gateway's log
   shows `LK1 READY v1.1 … authenticated`; minor 1 is required (catalogue).
4. Start `scripts/mac/capture-lt1.sh` (it writes the capture STAMP to `logs/lt1-current`).
5. In the Mac's terminal (zsh), type the participant's number at a hidden prompt:
   `read -rs "SC_TEST_LINE?consenting line: "; print; export SC_TEST_LINE`. Never type it on a command line (such as
   `export SC_TEST_LINE=…`): zsh saves command lines in `~/.zsh_history` and `~/.zsh_sessions`, files that the Mac's
   backups also keep. Never put it in a file, a commit, a log or a chat. Then run `scripts/mac/sim-control-run.sh`
   (or a subset: `… S1 X1 X2`) in the same terminal. It first makes the line's tag (section 2; on the first run also
   the key file) and stops with exit 3 if it cannot.

## 4. Steps (the script prints each one and waits for Enter; "s" + Enter skips a case)
| Case | Owner (test phones) | Participant (other handset) | PASS needs (report) |
|---|---|---|---|
| C0 | iPhone: Command test > Refresh status | — | gateway `STATUS sims>=1`; iPhone `CMD status sims>=1` |
| S1 | iPhone: type the consenting number and a made-up text, tap "Send SMS once" | confirm exactly one message arrived | one fresh `COMMAND kind=SMS_SEND`, one `SMS_SUBMIT … SUBMITTED replayed=false`, an update `SENT_REPORTED`, the iPhone at `sent_reported` or `delivery_reported`, participant "yes". DELIVERY_REPORTED is recorded when the network returns a report; its absence is **not** a failure (spec §17) |
| X1 | iPhone (debug build): tap "X1: send the newest operation again (same id)" right after S1 | confirm still one message | gateway `COMMAND … replayed=true`, no new `SMS_SUBMIT replayed=false`, an update `dup=true`, participant "yes" |
| X2 | wait > 35 s after READY, tap "X2: send a stale SMS command" | confirm nothing arrived | `COMMAND … state=REFUSED refusal=STALE_COMMAND fresh=false`, update `REFUSED COMMAND_EXPIRED`, no `SMS_SUBMIT … SUBMITTED`, iPhone `refused issue=command_expired`, participant "yes" |
| S2 | — | send one made-up SMS to the test SIM | gateway `EVENT seq=…`, iPhone `CMD sms_event … kind=received`, owner "yes" |
| C1 | iPhone: "Place call" to the consenting number; after it connects, END on the iPhone | answer | dial `COMPLETED`, call `ACTIVE` then `ENDED`, END `COMPLETED`, both "yes" |
| C2 | iPhone: "Place call" | answer, then hang up | dial `COMPLETED`, `ACTIVE`, `ENDED`, no END command, both "yes" |
| C3 | when the iPhone shows the ringing call: ANSWER, HOLD, UNHOLD, "DTMF 1", END | call the test SIM | `RINGING_IN`; ANSWER, HOLD, UNHOLD, DTMF, END each `COMPLETED`. HOLD/UNHOLD refused (`ACTION_NOT_SUPPORTED`: the call does not offer hold) → **CONDITIONAL**, recorded with the carrier, not a failure of the router |
| C4 | REJECT while it rings | call the test SIM | `RINGING_IN`, REJECT `COMPLETED`, `ENDED`, participant "yes" |
| C5 | nothing | call the test SIM, hang up after 2–3 rings | gateway `MISSED`, iPhone `CMD missed` |
| E1 | **nothing** | **nothing** | HOST_ONLY: `CommandRouterTest.anEmergencyNumberIsRefusedWithoutDialing`, `CallCommandsTest`. No safe synthetic number exists that a phone classifies as an emergency number without risk of a real emergency call, so this case never runs on a phone |

The order matters: X1 repeats the newest operation, so it follows S1 directly; X2 needs the session to be older
than the horizon (30 s + 2 s tolerance) so that a command stamped at the session start is stale.

## 5. Checking
`scripts/mac/sim-control-report.py ~/simist-work/logs STAMP` (with `SC_TEST_LINE` still set, the privacy scan also looks
for the line's digits). Exit 0 only when no case FAILED and no log line looks like a phone number: a run of 7 or more
digits, except one directly after "=" or next to a hex letter (only `SC_TEST_LINE`'s digits are looked for there, so
keep it set). The run's own capture STAMP is not counted only where the run script writes it, in the run log's
`begins (capture STAMP,` line; every other run of 7 or more digits on that line counts, even after "=" or a hex letter,
and the STAMP anywhere else counts. Record the command, the STAMP, the report's JSON (it contains no number or text),
the SIM slot used and the carrier as a neutral label such as "carrier 1" in `docs/TEST_RESULTS.md` and an
`evidence/EV-SIM-CONTROL-1-*.json` record (coordinator). The operator's name is never written in the repo (it hints at
the owner's country); the label is the carrier meant by "recorded with the carrier" (C3) and by "that phone, SIM and
carrier" below. The report reads the gateway's
lines as `logcat -v time` writes them, with the short tags padded (`I/SC-CMD  ( 4321): …`); the report before this fix
(ad99a58's, used after the first real run on 2026-12-06) read none of them, so its verdicts on real logs are not
evidence. Status words: each PASS case is DEVICE_VERIFIED for that phone, SIM and carrier only; CONDITIONAL cases stay
CONDITIONAL; NOT_RUN and HOST_ONLY cases are not device evidence.

Importing a run's logs (coordinator): the line's tag is never committed. In every copy of a run log that goes into the
repo, the begins line's tag is replaced by `<withheld>` (`consenting line tag (keyed) <withheld>`). In logs of the
older script the unsalted field is replaced the same way (`consenting line sha256 <withheld>`). Nothing else in the
file changes, and the original stays outside the repo. For each such file the sha256 of the original and of the
redacted copy are recorded. The redacted copy's sha256 goes into the evidence record. The original's sha256 is kept
only outside the repo, in the coordinator's notes next to the transfer's sha256. It is never committed, not even in
part: next to the redacted copy it would let anyone test a guessed tag, or with the older field a guessed number,
by filling it in and comparing the file's sha256. Before every commit that adds or changes evidence, run
`scripts/check-line-tag-withheld.sh`: it fails, naming only the file and line, when the index or the working tree
(tracked and untracked files) holds `consenting line tag (keyed) ` or `consenting line sha256 ` followed by hex
digits. It does not look into compressed or binary files, so never commit a tar archive. The report reads a redacted
copy as it reads the original: its privacy scan finds no digit in `<withheld>`. On copies of the four 2026-12-06
captures with the field withheld, its JSON was byte-identical to its JSON on the originals (report at cb7f9ec,
`SC_TEST_LINE` unset).

## 6. Stop conditions
Stop the run (Ctrl-C; the script then stops its logcat) and record why, when: a message or call reaches anyone other
than the participant; anything is sent or dialled twice; an emergency number appears anywhere; the participant asks
to stop; a log line shows a number or a text. Never "fix" such a run by editing logs.

## 7. SIM-CONTROL-0: pre-flight without a SIM (added 2026-12-05; DOCUMENTED, NOT RUN)
2026-12-06: no longer needed. SIM-CONTROL-1 has run the same command path with a real SIM, and with the SIM in the
gateway this pre-flight's guard stops it (exit 4) unless the SIM is taken out.

Before the SIM arrives, the command path over the authenticated link can be checked on the two test phones at no cost
and without a participant. With no active SIM both gateway executors refuse at their SIM selection, before any
platform send or dial API (`SmsSender.submit`: stale → permission → arguments → `SimSelection` → `divide`/`send`;
`CallCommands`: stale → permission → emergency check → `SimSelection` → `placeCall`); `SimSelection.resolve` refuses
`SIM_UNAVAILABLE` when no subscription is active. A missing permission refuses earlier (`PERMISSION_MISSING`), also
before the platform.

- Script: `scripts/mac/sim-control-preflight.sh [N0 N1 N2 N3 N4]`; report:
  `scripts/mac/sim-control-preflight-report.py LOG_DIR STAMP` (it reuses `sim-control-report.py`'s parsers and privacy
  scan; `--self-test` checks it on synthetic lines).
- **Guard:** the script reads `getprop gsm.sim.state` and stops (exit 4) unless every slot is `ABSENT`; the report
  fails the run if the guard line is missing or not all `ABSENT`. With a SIM the run is SIM-CONTROL-1 and needs the
  participant's written consent and the cost accepted.
- **Destination:** the fictional number +1 202 555 0123 (NANP 555-0100…0199 is reserved for fiction), typed by the
  owner; the privacy scan looks for its digits in all three logs.
- Cases (the owner taps on the iPhone's development command screen; the script never taps, grants or dials):

| Case | Owner | PASS needs (report) |
|---|---|---|
| N0 | Refresh status | gateway `STATUS sims=0`; iPhone `CMD status sims=0` |
| N1 | fictional number + "preflight", Send SMS once | one fresh `COMMAND kind=SMS_SEND state=REFUSED refusal=SIM_UNAVAILABLE`; no `SMS_SUBMIT` SUBMITTED/SUBMITTING; `UPDATE … REFUSED error=ERROR_CODE_SIM_UNAVAILABLE`; iPhone `phase=refused issue=sim_unavailable`. `PERMISSION_MISSING` instead → **CONDITIONAL** (the SIM step was not reached) |
| N2 | X1 (same operation again) | `COMMAND … replayed=true`; nothing submitted; `UPDATE dup=true`; iPhone `debug resend … sent=true` |
| N3 | X2 after > 35 s of session | `COMMAND … refusal=STALE_COMMAND fresh=false`; `UPDATE … ERROR_CODE_COMMAND_EXPIRED`; iPhone `issue=command_expired` |
| N4 | Place call (same number) | one fresh `COMMAND kind=CALL_PLACE state=REFUSED refusal=SIM_UNAVAILABLE`; `UPDATE … ERROR_CODE_SIM_UNAVAILABLE`; iPhone `kind=callDial phase=refused`; no `CALL` line (no call observed). `PERMISSION_MISSING` → CONDITIONAL |

- What it shows: the catalogue commands cross the real authenticated link both ways on the phones and the gateway's
  router, journal and refusal mapping answer them, before any SIM exists. What it does **not** show: any SMS or call,
  SIM selection with a SIM, carrier behaviour, delivery reports, call states. **Never evidence for C01/C02 on a real
  SIM or for G2-CONTROL**; SIM-CONTROL-1 stays required.
- Host check of the report: synthetic logs only (TEST_RESULTS).
