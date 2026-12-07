#!/usr/bin/env python3
"""Summarise the ADR-0009 background run with the owner (lk1-background-run.sh).

Usage: lk1-background-report.py LOG_DIR STAMP
       lk1-background-report.py --capture-check LOG_DIR STAMP
       lk1-background-report.py --self-test

Reads lt1-ios-STAMP.log and lt1-android-STAMP.log (capture-lt1.sh: iPhone LK1/LT1/DIAG1 lines, gateway SCLinkTest
lines), lk1-bg-STAMP.log (the run's steps) and, if present, lt1-ios-STAMP.status (the capture's own notes: relay and
logcat restarts, the gateway away from adb). A state runs from its "Bn start" line to its "Bn end" line (or the next
start). A state run more than once (--states B9,B9,B9, or one state per run invocation) gives one occurrence each, keyed
"B9", "B9#2", "B9#3" in run order ("key"; "state" stays the id). Runs from this version on also log "Bn setup" when the
SETUP step is shown: the owner's setup action (a Bluetooth switch, a restart) happens between it and "Bn start", so the
sections that need it (during_setup, the adapter lines, the restart timings, capture notes) start there; older logs have
no such line and every section stays cut by start and end. For each state occurrence it reports:
  - ble: the iPhone's BLE phases (LK1 BLE …) and restoration lines, the gateway's central connects/disconnects;
    the iPhone's link state transitions with their reasons ("LK1 A -> B on e", e.g. "CONNECTING -> RECONNECTING on
    timeout"; down_states keeps only the states entered);
  - sessions: authenticated READY lines on each phone (each READY is a new session, i.e. a new epoch), RECONNECT
    handshakes, unauthenticated sessions (must be none), the gateway's "start: after boot" lines, iPhone process starts
    (a relaunch by iOS or a person);
  - events: per trigger after a silence, the gateway's "SYNTH queued" line ("SYNTH sent" before device run
    20261205-125741; both are read), the gateway's acknowledgement line ("SYNTH acked …" or "SYNTH not acknowledged …:
    reason"; none in older logs; "no Pong by the probe deadline (after_ms=M)" gives M, the time that event waited, which
    in a series can be less than probe_reply_ms; the first form "no Pong within N ms" is read too, as a missed Pong whose
    wait was not logged), the iPhone's "SYNTH recv" line (state, authenticated, app place), whether the notification was
    posted and whether the owner saw it, and the delay send -> receive. "Queued" means the gateway's link took the
    record, not that it left the phone; "acked" means the iPhone's link answered the probe after it, not that a
    notification showed. An event the gateway saw acked whose "SYNTH recv" is not in the iPhone capture is received
    null, never false, with received_basis (report version 2; EV-B04-BG-3 F13: single iPhone lines can be missing from
    the capture); not acknowledged and unsent events stay false. events_received counts the true ones only,
    events_capture_lost the null ones (silence events, like events_received);
  - after_restore_event: the same for the one trigger after the owner's RESTORE step ("Bn trigger after restore rc=R",
    its own question "Bn owner (after restore): …"), kept apart from the silence events: the owner's "new event after
    recovery". Null for logs without restore lines (older runs); {"restore": …, "triggered": false} when the restore was
    skipped or the run had --no-restore-trigger;
  - during_setup (runs with setup lines): the iPhone's BLE phases and the gateway's central lines between "Bn setup" and
    "Bn start" (e.g. the link drop when the owner switched Bluetooth off);
  - capture_notes: the capture's status lines in the occurrence (a relay restart there means iPhone lines are missing);
  - capture_checks: the run's own "Bn capture: …" notes (lk1-background-run.sh calls --capture-check below after each
    trigger's 15 s): an acknowledged event whose receipt the capture lacked at question time; a note, never an answer;
  - capture_line_gaps (a diagnostic, never part of a verdict): where the iPhone capture lacks lines the app logged,
    inferred per iPhone process from the app's own lines (pids compared in memory, never printed): a link state
    transition whose from-state is not the last captured to-state ("after_state" and "next"), an "LK1 reconnect
    attempt" line while the last captured state is not RECONNECTING (the chain then goes on from RECONNECTING), an
    attempt number more than one above the last captured one (after_state "RECONNECTING (attempt M)": a whole attempt
    lost; the driver numbers its attempts from 1 again after READY and DISCONNECTED, so M is 0 after a transition into
    or out of these states; a lower number is no gap; a chain start forgets the number like the state), or an attempt
    line other than the back-off's own "reconnect attempt N/6 in …" whose number is not the last captured one (the
    same after_state: that attempt's back-off line lost, since only that line moves the number);
    the chain starts again at "LK1 start:" and "LK1 process start". Each gap has "at", the next transition or attempt
    line after the loss, and "since", the last captured line before it that still shows the chain's state (the last
    transition or attempt line, or for a lost transition also a later "LK1 state S" line of that state S): the lost
    lines lie between them. A state lists every gap whose stretch from since to at overlaps it (SETUP step to end), so
    a gap can be listed in two states; capture_line_gaps_outside_states (top level) holds the gaps that overlap no
    state, e.g. the start step's. A lower bound: lost lines that leave the chain whole (a loop back to the same state,
    any other line) are not seen (capture_line_gaps_basis);
  - ended_by_the_owner: the step at which the owner ended the state with "s" ("first unlock", "gateway back", "gateway
    unlock"; the run logs "Bn <step> skipped by the owner: state ended"), else null; the step is then not logged as done.
Clock basis: the raw delay is the iPhone's syslog time of "SYNTH recv" minus the gateway's logcat time of "SYNTH queued":
two different device clocks (both on network time), so it includes their skew. B0 (the app on screen) is the per-run
baseline: each event's delay is also given minus the median B0 delay ("baseline-corrected"), which removes most of the
skew; both values stay observations, not measurements of the radio. A trigger is matched to the first gateway send
after it and the first iPhone receipt after that send, both before the next trigger (after a silence or after the
restore) or the end of the state.

B10 (gateway restart): the gateway's "start: after boot" time (the line that starts the LK1 session service; "start:
after boot skipped: …" starts nothing and is not counted), its first authenticated READY, whether that READY came
before the first trigger reached the gateway (so the trigger's activity launch cannot have started the session), and
the time from sys.boot_completed=1 (the gateway's clock, recorded by the run script) to that READY.

B4, B11, B12 (the gateway's own Bluetooth off and on; B11 with no iPhone connected, B12 with the gateway app stopped
while its Bluetooth is off): gateway_adapter lists what the gateway logged about its adapter, in order: "adapter off:
link lost, GATT server closed (central=yes|no)", "adapter on: GATT server opened again[ (attempt N of 4)]", "adapter on:
GATT server not opened (…)" (with or without "Stop/Start is the manual recovery"), "advertising not started: …", the
start refused with "Bluetooth is off", "stopped", "start: GATT server, KIND …" (shown as "start (KIND)": "LK1
session", "unauthenticated LT1 echo test" or "unauthenticated LK1 session test"), "advertising service", central lines and
authenticated READYs, each with its time (the gateway's clock); whether advertising followed the last reopen, and the
times from that reopen ("adapter on: GATT server opened again") to the first advertising and to the first authenticated
READY after it (the F1 recovery time); and, when the run triggered after the restore, the gateway's clock of that
trigger's SYNTH line (queued or refused) and whether the gateway was READY again (an authenticated READY after its last
"adapter off") before it, all on one clock. B12 adds stop_while_off: Stop seen, Bluetooth
off before it, anything the stopped gateway did before its next start of any kind (must be nothing), every start after
the stop with its kind (starts_after_stop), the first LT1 echo start apart (echo_start_after_stop) and the first LK1
session start (lk1_start_after_stop), and the first READY on each phone measured from that LK1 session start only (an
echo start tapped first is not the session's start: EV-B04-BG-2 F11). Whether the gateway recovered after ON is reported, not asserted (it depends on the platform's
Bluetooth stack, like event arrival); a stopped gateway that comes back by itself is a failed check (below).

B9, B13 (iPhone restart; B13 with the gateway out of range until after the first unlock): iphone_restart gives the
owner's lock-screen and first-unlock times (Mac clock; the run counts 120 s between them), B13's "gateway back", and the
iPhone's first process start, first authenticated READY (with the app place then: background means iOS relaunched it,
front means a person opened it; the last "LK1 process start", "LK1 app front|background" or DIAG1 "trigger=app-active"
line before it, the DIAG1 line being logged each time the app becomes active, also when no "LK1 app front" line comes)
and first received event (iPhone clock), each relative to those steps. These are searched from the owner's lock-screen
step on: the power-off came before it, so a process start or READY between "Bn setup" and the power-off (the owner
opening the app at the SETUP step, or an iOS relaunch before the restart) is not the restart's (older logs without
that step: from the first process start in the occurrence). B13's "gateway back" is the owner's Enter
when the gateway is next to the iPhone, its arrival: it can reconnect on the way back, once in range, so B13 adds
gateway_first_central, the gateway's own first "central connected" after the first unlock (its clock), with the iPhone's
READY after it. The RESTORE step of B9/B13 is where the owner opens the app: restore_step_shown is when the run showed
it ("Bn restore step shown"; older logs: the last silence answer before the restore, the RESTORE prompt came right after
it), and ready_before_restore_step / first_event_before_restore_step say whether the READY and the first event came
before the owner was asked to open the app (true: not by the owner's opening; false: at or after it; for the READY also
false when the step was shown and no sign of a session came before it; null when no RESTORE step was shown, e.g. the
state ended by the owner, or for the event when none came). The READY's answer is also null, not true, when between
the lock-screen step (older logs without it: the last process start) and the READY the app came to the front, also in a
process that ended before the one that was READY (whose connect refreshed at that opening may have led to the READY;
review round 5; the reason then says "in an earlier process after the restart") (a front line as above, also
"LK1 app front … (became active)", or "LK1 pending connect refreshed (asked by the app …)") or left it ("LK1 app
background", logged only when the app leaves the front: a launch in the background logs none): the owner opened it
early, so the READY may be the owner's doing; or when an iPhone relay gap (from the capture's notes) lies between the
first unlock (older logs without the lock-screen step: or a later process start) and the READY, where such a line
may be lost, except the restart gap's tail:
the relay is down from the power-off until a few seconds after the first unlock in every restart, so a gap begun before
the first unlock and back at most 10 s after it is not counted (an opening in those seconds that leaves no line before
the READY stays unseen; the owner is told not to open the app). The READY's answer is null, not false, when no iPhone
READY line came before the step (none at all, or the first after it) but another line shows a session before the step
(a capture gap): the gateway's authenticated READY, its "SYNTH queued" or "SYNTH acked" (only over an authenticated READY
session), or an authenticated "LK1 SYNTH recv" on the iPhone. It is true, read through the restart gap, when no iPhone
READY line came before the step, the restart gap was back at most 10 s after the first unlock, the gateway's
authenticated READY lies in that gap, and the iPhone's first authenticated "LK1 SYNTH recv" after the gap and before
the step has an app place other than front, with no process start, front or background line and no other relay gap
between the gap's end and it (review round 4, F9: a relaunch fast enough to be READY within those seconds would
otherwise never be judged). ready_before_restore_step_reason says why it is null, or what a true read through the
restart gap rests on (else null). The place may be null (the process start of a relaunch is usually lost in the
restart gap, and a launch in the background logs no app line); that alone does not null the answer.
**ready_before_restore_step is the B9/B13 pass signal** (finding F5 of run 20261205-125741, as corrected in review): an
occurrence passes only with an authenticated READY before the owner is asked to open the app and with the app not
opened before it. It is given per occurrence and summarised as iphone_restart_pass (key -> true/false/null), reported,
not a check (below); how the occurrences of a run combine is LINK.md 5.1's rule (all of B9 x3 and B13 true; a false
fails; a null is repeated, never counted).
Report version 2 (EV-B04-BG-3 F14): first_authenticated_ready is the first iPhone READY the gateway also reached
(two_sided true): one inside a gateway READY interval, from the gateway's last "central connected" before its
authenticated READY to its first later line among a transition out of READY or DEGRADED, "central disconnected",
"disconnecting the central", "adapter off" or the next "central connected", widened by TWO_SIDED_TOLERANCE_S for the
two clocks. The restart timings follow it (its relative times, connect_timeouts' after_first_authenticated_ready_s,
B13's iphone_ready_after_it_s). An iPhone READY the gateway never reached before it is first_one_sided_ready. When the
gateway logged no central or READY line in the occurrence, first_authenticated_ready is the first iPhone READY as in
version 1 (two_sided null). The pass signal is unchanged: it still judges the first iPhone READY after the restart,
one-sided or not, and verdict_ready_two_sided says which kind that was (null without that READY or the gateway's
lines). first_event_acked is the gateway's first "SYNTH acked" after the restart (gateway clock), so an event whose
receipt the capture lost still shows when the first event reached the iPhone's link; capture_line_gaps_before_ready
lists the capture_line_gaps whose stretch from since to at overlaps the restart's own lines (from the lock-screen step,
where first_link_up, scans and connects start too, to first_authenticated_ready; none: to the RESTORE step or the
state's end): those fields may miss lines there.
What the iPhone's central did after the restart (the iPhone's own lines from the lock-screen step on, iPhone clock,
each relative to the owner's steps like the READY): scans, every "LK1 BLE SCANNING" with its first report, the
transport's "FOUND (…)" or, for a refreshed connect that starts at the scan's first report with no FOUND line,
"CONNECTING (…)", as logged, and first_report_after_s (SCANNING -> FOUND or CONNECTING: how long a fresh scan took to
report the gateway), both null when the next SCANNING or the occurrence's end came first; first_found, the transport's
first "LK1 BLE FOUND (RSSI …)" (the scan holds the gateway it found until the driver asks for the connect; builds with
LINK.md 5.1 "Pending work" only);
connects, every connect issued, "LK1 BLE CONNECTING (…)", with its detail as logged, its start_delay_ms ("starts in N
ms": the driver's pacing after a failed connection, timed by the iPhone's Bluetooth stack), and its outcome: what came
first after it among a link-up line ("link up"), "LK1 BLE FAILED" ("failed"), "LK1 BLE DISCONNECTED" ("disconnected"),
the end of a restored peripheral's pending connect before link up ("restored ended": "LK1 BLE restored peripheral's
pending connect ended before link up (…): not a failed connection; the next restored peripheral | a new scan", logged
in place of BLE FAILED or DISCONNECTED since EV-B04-BG-3 F12 option A, LINK.md 5.1 "Restoration"; neither failed nor
replaced: the driver was not told and paces nothing), a refresh ("refreshed") or the next connect ("replaced"), with
outcome_after_s, both null when nothing of these came before the occurrence's end; refreshes, every "LK1 pending connect refreshed (why): …" (the driver re-issued a connect
still pending one discovery window after it was issued, or the app asked when it came to the front; the list's length
is the refresh count); gateway_advertising, the gateway's "advertising service" lines from the lock-screen step on (the
gateway's clock): it restarts advertising at every 30 s DISCOVERING timeout and between reconnect attempts, so these
times next to the iPhone's connects show whether a connect came right after an advertising restart (ADR-0009: whether
B9's first connect of run 20261205-125741, 0.77 s after one, aimed at the advertisement that had just stopped is
UNKNOWN); first_link_up, the first line that shows the link up: the driver's "LK1 link up: service discovery
and subscribing within N ms" (builds with the pending work), else the transport's "LK1 BLE DISCOVERING_GATT" (its
didConnect) or "LK1 BLE SUBSCRIBING" (any build: one line of a relay gap may be missing, so the first of them is the
latest time by which the link was up). In run 20261205-125741 B9 the next connect line came 38.0 s
after the one issued at 14:45:57.7, with no link up between: that connect stayed pending without completing, most
likely until the owner opened the app (an inference: the capture has no line for the back-off's scan, so it may have
been replaced about 20 s after it began, by an attempt whose fresh background scan reported the gateway only then).
connect_timeouts (a diagnostic, not a criterion) lists every "LK1 CONNECTING -> X on timeout" after the restart, each
with its time after the owner's steps and after the first READY (negative: before it), and link_up_before_it (a link-up
line between the last connect issued before it and it; null without such a connect). In run 20261205-125741 the 10 s
CONNECTING timeout fired about 9.7 s late (link_up_before_it false) and ended nothing: no transport had been adopted, so
the pending connect stayed (corrected in review; earlier texts said it ended the connect). With the pending work
CONNECTING has no timer before link up, so such a line then means the GATT setup after link up timed out (true), and the
absence of a timeout proves nothing: a connect that never completes logs none.

States are named as the run names them; B7 is a process ended from a debug button (TN3115's crash row), never a system
memory termination ("ended by the system (memory)" stays NOT RUN unless it happens on its own).

Checks (exit 1 if any fails): no unauthenticated session; every received event (silence or after restore) came over an
authenticated session; no event received twice (key: the iPhone's session number and the event's gw_session_ms, unique
per send in a session); and, only when a B12 occurrence logged the gateway's "stopped", that the stopped gateway neither
reopened, advertised, accepted a central nor reached READY before its next start. Whether events arrive in a state is
reported, not asserted: that is what the run observes. For the same reason B9/B13's pass signal (iphone_restart_pass) is
reported and changes no exit code: whether iOS relaunches the app after a restart and completes its connect depends on
iOS and the radio, not on our own state machine alone; the checks fail only on what our code alone decides (no
unauthenticated session or event, no duplicate, a stopped gateway that stays down).
Prints JSON with report_version (2; version 1 had no such field) and report_version_note (what changed). Never prints
record bytes, keys or identifiers (the logs carry none).

--capture-check LOG_DIR STAMP (lk1-background-run.sh, after each trigger's 15 s, before the question): prints one line
when the last trigger of the state still open in lk1-bg-STAMP.log has an event that is received null by the rule above
(the gateway logged its Pong, the iPhone capture has no "SYNTH recv" for it), else nothing. A note for the coordinator
only: it never restarts the relay and never changes the run, the question or its timing. Exits 0 whether or not it
prints, 2 on usage.
"""
import json
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

REPORT_VERSION = 2
REPORT_VERSION_NOTE = (
    "version 2 (version 1 had no report_version field): an acknowledged event without a captured 'LK1 SYNTH recv' is "
    "received null with received_basis (was false); iphone_restart.first_authenticated_ready is the first iPhone "
    "READY the gateway also reached (was the first iPhone READY), and the restart timings follow it, while "
    "ready_before_restore_step still judges the first iPhone READY (verdict_ready_two_sided); new fields: "
    "events_capture_lost, capture_checks, capture_line_gaps (each gap with since and at; with capture_line_gaps_basis "
    "and the top-level capture_line_gaps_outside_states), and in iphone_restart first_authenticated_ready.two_sided, "
    "first_one_sided_ready, first_event_acked, verdict_ready_two_sided, capture_line_gaps_before_ready; "
    "iphone_restart_pass.ready_judged")
IOS = re.compile(r"^\w{3}\s+\d+ (\d\d):(\d\d):(\d\d\.\d+) \S*\[(\d+)\] <\w+>: (.*)$")
AND = re.compile(r"^\d\d-\d\d (\d\d):(\d\d):(\d\d\.\d+) \w/SCLinkTest\(\s*(\d+)\): (.*)$")
ACT = re.compile(r"^(\d\d):(\d\d):(\d\d\.\d+) (.*)$")
STATUS = re.compile(r"^\w{3}\s+\d+ (\d\d):(\d\d):(\d\d) capture: (.*)$")

STATE_START = re.compile(r"^(B\d+) start (.*)$")
STATE_END = re.compile(r"^(B\d+) end$")
STATE_SETUP = re.compile(r"^(B\d+) setup ")
STATE_SKIPPED = re.compile(r"^(B\d+) skipped by the owner")
TRIGGER = re.compile(r"^(B\d+) trigger after (\d+) s silence")
OWNER_SAW = re.compile(r"^(B\d+) owner: Did a 'Test event' notification show.*-> (\S+)$")
RESTORE_DONE = re.compile(r"^(B\d+) restore (done|skipped by the owner)$")
RESTORE_TRIGGER = re.compile(r"^(B\d+) trigger after restore rc=(\d+)")
OWNER_SAW_RESTORE = re.compile(r"^(B\d+) owner \(after restore\): Did a 'Test event' notification show.*-> (\S+)$")
LOCK_SCREEN = re.compile(r"^(B\d+) iPhone lock screen after boot \(owner\)")
FIRST_UNLOCK = re.compile(r"^(B\d+) iPhone first unlock \(owner\)")
GATEWAY_BACK = re.compile(r"^(B\d+) gateway back (?:next to the iPhone|in range) \(owner\)")
RESTORE_SHOWN = re.compile(r"^(B\d+) restore step shown$")
OWNER_ANSWER = re.compile(r"^(B\d+) owner: ")
STEP_ENDED = re.compile(r"^(B\d+) (.+) skipped by the owner: state ended$")
# The run's note after a --capture-check that printed a line (lk1-background-run.sh): never an answer or a step.
CAPTURE_CHECK = re.compile(r"^(B\d+) capture: (.*)$")

READY = re.compile(r"^LK1 READY v\S+ send_limit=\d+ B (authenticated|UNAUTHENTICATED) session=(\d+)")
UNAUTH = re.compile(r"NOT authenticated|UNAUTHENTICATED|unauthenticated LK1", re.I)
MODE = re.compile(r"^LK1 Noise (PAIRING|RECONNECT) as (initiator|responder)$")
BLE = re.compile(r"^LK1 BLE (.*)$")
DOWN = re.compile(r"^LK1 state (RECONNECTING|DISCONNECTED|DEGRADED)$")
TRANSITION = re.compile(r"^LK1 (\w+) -> (\w+) on (\w+)")
PROBE_MISS = re.compile(r"^LK1 no Pong within (\d+) ms")
LATE = re.compile(r"^LK1 .*ran (\d+) ms late: this side was paused")
APP = re.compile(r"^LK1 app (front|background) ")
PROCESS = re.compile(r"^LK1 process start: app=(\w+) protected_data=(\w+)")
# Logged by the iPhone app each time its scene becomes active (on screen), whichever tab is shown.
APP_ACTIVE = re.compile(r"^DIAG1 facts .* trigger=(?:app-active|active)$")
BOOT = re.compile(r"^start: after boot(.*)$")
# The boot receiver's line that starts the LK1 session service; "start: after boot skipped: …" (no pairing stored, no
# Bluetooth permissions) starts nothing, so B10 never measures from it.
BOOT_SESSION_START = re.compile(r"^start: after boot(?! skipped)")
GW_CENTRAL = re.compile(r"^central (connected|disconnected)")
GW_CENTRAL_CONNECTED = re.compile(r"^central connected")
# The gateway ends a central's connection: it saw the disconnect, or dropped the central itself (older gateway builds
# re-register the service after this line without a "central disconnected").
GW_LINK_ENDED = re.compile(r"^(?:central disconnected|disconnecting the central)")
# An iPhone READY counts as reached by the gateway too when it lies inside one of the gateway's READY intervals widened
# by this much on each side: the two phones' clocks (both on network time) differed by about 0.1-0.3 s in run
# 20261206-114230 (the gateway received the iPhone's Hello before the iPhone logged sending it), and a READY needs a
# handshake after the connection, which takes longer than this (EV-B04-BG-3 F14).
TWO_SIDED_TOLERANCE_S = 1.0
TWO_SIDED_STATES = ("READY", "DEGRADED")
SENT = re.compile(r"^(?:LK1 )?SYNTH (?:sent|queued) seq=(\d+) t=(\d+)")
ACKED = re.compile(r"^(?:LK1 )?SYNTH acked seq=(\d+) after_ms=(\d+)")
NOT_ACKED = re.compile(r"^(?:LK1 )?SYNTH not acknowledged seq=(\d+): (.*)$")
# Its reasons: a missed Pong with the time that event waited (the oldest waiting probe's deadline expires every waiting
# probe, so a later event of a series waited less than probe_reply_ms), or the first form, which claimed the full window
# for each event (the wait is then not known), or "session ended before the Pong" (kept as logged).
NO_PONG = re.compile(r"^no Pong by the probe deadline \(after_ms=(\d+)\)$")
NO_PONG_FIRST_FORM = re.compile(r"^no Pong within \d+ ms$")
RECV = re.compile(r"^LK1 SYNTH recv seq=(\d+) state=(\w+) authenticated=(\w+) app=([\w-]+)(?: gw_session_ms=(\d+))?")
# What a Pong shows (SyntheticEventSender): the iPhone's link received the record, not that the app showed anything.
RECEIVED_NULL_BASIS = ("the gateway's probe Pong came ({ack}): the iPhone's link received the record; no 'LK1 SYNTH "
                       "recv' line is in the iPhone capture (lost in the capture or not logged); see "
                       "owner_saw_notification")
# The iPhone driver logs every accepted transition (LinkDriver "A -> B on e") before its actions, then the app its
# "LK1 state B" line (the listener, at the end of the same input: before any later transition), and its reconnect
# attempt lines only in RECONNECTING; "LK1 start:" (Start) and "LK1 process start" begin a new chain. Its attempt number
# goes up by one per back-off, only with the back-off's own line ("reconnect attempt N/6 in M ms", scheduleReconnect);
# every other attempt line repeats the current N; it starts again from 1 after READY and DISCONNECTED (enterReady,
# cleanup; both since the first driver). So a captured number more than one above the last captured one (0 after a
# transition into or out of these states) means a whole attempt's lines were lost (EV-B04-BG-3 B9#3: attempt 4, then
# 6), and an attempt line other than the back-off's own with another number than the last captured one means at least
# that number's back-off line was lost (B9#1 and B9#2: 'attempt 3/6', then 'attempt 4: peer found ...'). A chain
# start forgets the number like the state.
ATTEMPT = re.compile(r"^LK1 (reconnect attempt (\d+))")
ATTEMPT_SCHEDULED = re.compile(r"^LK1 reconnect attempt \d+/\d+ in ")
STATE_SHOWN = re.compile(r"^LK1 state (\w+)$")
CHAIN_START = re.compile(r"^LK1 (?:start:|process start)")
ATTEMPT_RESET_STATES = ("READY", "DISCONNECTED")
CAPTURE_LINE_GAPS_BASIS = (
    "lines the iPhone app logged that the capture lacks, inferred per iPhone process from the app's own lines: a link "
    "state transition whose from-state is not the last captured to-state, a reconnect attempt line while the last "
    "captured state is not RECONNECTING, an attempt number more than one above the last captured one (a whole attempt "
    "lost; after_state 'RECONNECTING (attempt M)'), or an attempt line other than the back-off's own ('reconnect "
    "attempt N/6 in ...') whose number is not the last captured one (that attempt's back-off line lost; the same "
    "after_state), the number 0 after a transition into or out of READY or DISCONNECTED (the app logs every accepted "
    "transition, attempt lines only in RECONNECTING, moves the number only with the back-off's own line and numbers "
    "its attempts from 1 after READY and DISCONNECTED). 'at' is the next captured transition or attempt line after the "
    "loss and 'since' the last captured line of that process before it that still shows the chain's state (for a lost "
    "attempt: the last transition or attempt line; else also its 'LK1 state' line); the lost lines lie between the "
    "two (iPhone clock), and a state's list holds every gap whose stretch from 'since' to 'at' overlaps it (from its "
    "SETUP step to its end), so one gap can be listed in two states; capture_line_gaps_outside_states holds those that "
    "overlap no state. A lower bound: lost lines that leave the chain whole, such as an attempt's outcome before the "
    "next attempt's line, are not seen. A diagnostic, never part of a verdict")
GAPS_BEFORE_READY_BASIS = (
    "the capture_line_gaps whose stretch from 'since' to 'at' overlaps the restart's own lines (from the lock-screen "
    "step; older logs: the first process start, else the state's start), where first_link_up, scans and connects "
    "start too, up to first_authenticated_ready (none: to the RESTORE step or the end): those fields may miss lines "
    "there. Only the link state chain is checked, so a single lost line of another kind, such as 'LK1 app front', is "
    "not seen. A diagnostic: ready_before_restore_step does not use it")
ONE_SIDED_BASIS = ("an iPhone authenticated READY inside none of the gateway's READY intervals (its 'central connected' "
                   "before its authenticated READY to the end of that link, widened by TWO_SIDED_TOLERANCE_S): the "
                   "gateway did not reach READY on that link (EV-B04-BG-3 F14)")
VERDICT_READY = ("ready_before_restore_step judges the first iPhone authenticated READY after the restart, whether "
                 "the gateway also reached it or not (verdict_ready_two_sided per occurrence); "
                 "first_authenticated_ready and the restart timings use the first READY both phones reached")
BOOT_DONE = re.compile(r"^(B\d+) gateway sys\.boot_completed=1 gateway_clock=(\d\d):(\d\d):(\d\d)")
BASELINE = "B0"
GATEWAY_RESTART = "B10"
# The gateway's own Bluetooth off/on (GattServerTransport, merged after device run 20261205-125741 finding F1).
ADAPTER_STATES = ("B4", "B11", "B12")
STOP_WHILE_OFF = "B12"
IPHONE_RESTARTS = ("B9", "B13")
GATEWAY_OUT_OF_RANGE_RESTART = "B13"
ADAPTER_OFF = re.compile(r"^adapter off: link lost, GATT server closed \(central=(yes|no)\)")
ADAPTER_ON = re.compile(r"^adapter on: GATT server opened again(?: \(attempt (\d+) of \d+\))?$")
ADAPTER_NOT_OPENED = re.compile(r"^(?:error: )?adapter on: GATT server not opened \((.*)\)"
                                r"(: Stop/Start is the manual recovery|, next attempt in \d+ ms)$")
ADV_NOT_STARTED = re.compile(r"^advertising not started: (.*)$")
START_BT_OFF = re.compile(r"^error: Bluetooth is off$")
GW_STOPPED = re.compile(r"^stopped$")
GW_START = re.compile(r"^start: GATT server")
# The gateway's start buttons log one of (LinkTestController): "start: GATT server, LK1 session, Noise handshake (…)",
# "start: GATT server, unauthenticated LT1 echo test" (the debug button next to it) or "start: GATT server,
# unauthenticated LK1 session test". Only the first starts the LK1 session a run waits for: a time measured from a start
# is measured from it (EV-B04-BG-2 F11: B12's "start to READY" was 97.9 s, taken from an LT1 echo start tapped first;
# from the LK1 start it was 1.7 s). Any start ends the time a stopped gateway must stay down (a person started it).
LK1_START = re.compile(r"^start: GATT server, LK1 session\b")
ECHO_START = re.compile(r"^start: GATT server, unauthenticated LT1 echo test")
ADVERTISING = re.compile(r"^advertising service$")
CLOCK_BASIS = ("raw delay = iPhone syslog time of 'SYNTH recv' - gateway logcat time of 'SYNTH queued' (two device clocks, "
               "network time); baseline-corrected = raw - median raw delay of B0 (app on screen)")
RESTART_CLOCK_BASIS = ("owner's steps (lock screen, first unlock, gateway back): the Mac's clock when the owner pressed "
                       "Enter; restore step shown: the Mac's clock when the run showed the RESTORE step; process start, "
                       "READY, event: the iPhone's clock (both on network time)")
GATEWAY_BACK_BASIS = ("B13: gateway back = the owner's Enter with the gateway next to the iPhone (its arrival, not its "
                      "return into radio range: it may reconnect on the way, so after_gateway_back_s can be negative); "
                      "gateway_first_central (the gateway's first 'central connected' after the first unlock, the "
                      "gateway's clock) marks the reconnect")
NOTIFIED = re.compile(r"^LK1 SYNTH notification (posted seq=(\d+) ok=(\w+)|not posted seq=(\d+): (.*))$")
# The iPhone central after a restart (B9/B13; LINK.md 5.1 "Pending work"): the transport holds the gateway its scan found
# (FOUND), a connect issued (CONNECTING, its detail: "RSSI … dBm", "starts in N ms" for a paced connect, "replaces the
# pending connect", "restored peripheral, pending connect"), the driver's re-issue of a connect still pending, and the
# link up: the driver's line, or the transport's didConnect phase / the GATT subscribe phase (any build).
FOUND = re.compile(r"^LK1 BLE FOUND(?: \((.*)\))?$")
SCANNING = re.compile(r"^LK1 BLE SCANNING$")
CONNECT_ISSUED = re.compile(r"^LK1 BLE CONNECTING(?: \((.*)\))?$")
START_DELAY = re.compile(r"(?:^|, )starts in (\d+) ms(?:,|$)")
REFRESHED = re.compile(r"^LK1 pending connect refreshed \((.*?)\): ")
LINK_UP = re.compile(r"^LK1 (?:(link up): service discovery|BLE (DISCOVERING_GATT|SUBSCRIBING)(?: \(.*\))?$)")
CONNECT_FAILED = re.compile(r"^LK1 BLE (FAILED|DISCONNECTED)\b")
# A restored peripheral's pending connect that ended before link up (EV-B04-BG-3 F12 option A, LINK.md 5.1
# "Restoration"): logged in place of BLE FAILED or DISCONNECTED, and no failed connection for the driver; a BLE SCANNING
# and a BLE CONNECTING may follow it, which do not make it "replaced".
RESTORED_ENDED = re.compile(r"^LK1 BLE restored peripheral's pending connect ended before link up \((.*)\): "
                            r"not a failed connection; (the next restored peripheral|a new scan)$")
# What ended a connect, in the order the lines came (the first of them after the connect counts).
CONNECT_OUTCOMES = ((LINK_UP, "link up"), (REFRESHED, "refreshed"), (CONNECT_ISSUED, "replaced"))
IPHONE_RESTART_PASS = ("an authenticated READY on the iPhone before the run showed the RESTORE step, where the owner is "
                       "asked to open the app (ready_before_restore_step; finding F5 of run 20261205-125741 as corrected "
                       "in review), with the app not opened before it (else null, with "
                       "ready_before_restore_step_reason, as when only the gateway's READY or SYNTH lines show the "
                       "session before the step, or a relay gap after the first unlock may hide an opening); true "
                       "also when read through the restart gap (the reason then states it); not the absence of a "
                       "CONNECTING timeout. Reported, not a check; a run's B9 passes only with every B9 occurrence and "
                       "B13 true, any false fails it, and a null occurrence is repeated, never counted (LINK.md 5.1)")
REFUSED = re.compile(r"^(?:LK1 )?SYNTH (refused|stopped|not sent)(.*)$")
# The capture's notes on the iPhone relay (capture-lt1.sh): down (ended, mute after its start, or silent for N s) and back
# after N s; lines of a gap are lost.
RELAY_DOWN = re.compile(r"^iPhone relay (?:ended|printed nothing|silent for (\d+) s)")
RELAY_BACK = re.compile(r"^iPhone relay back after (\d+) s")
# How long after the first unlock the capture's relay may come back (its restart gap: at most about 6 s by its design,
# whole-second notes) with that gap still read as the restart's, not as one in which the owner could open the app.
RESTART_GAP_AFTER_UNLOCK_S = 10


def secs(h, m, s):
    return int(h) * 3600 + int(m) * 60 + float(s)


def hms(t):
    """Seconds of the day as HH:MM:SS.mmm (the logs' own clock)."""
    ms = round(t * 1000)
    return f"{ms // 3600000:02d}:{ms // 60000 % 60:02d}:{ms // 1000 % 60:02d}.{ms % 1000:03d}"


def read(path, rx):
    out, seen = [], set()
    if not path.exists():
        return out
    for line in path.read_text(errors="replace").splitlines():
        m = rx.match(line)
        if m and line not in seen:  # a restarted logcat may replay identical lines
            seen.add(line)
            g = m.groups()
            out.append((secs(*g[:3]), g[-1]))
    return out


def states(act):
    """[(id, title, t0, t1, setup)] in run order; setup is the time of its "Bn setup" line or None (older logs)."""
    out, open_, setup = [], None, {}
    for t, x in act:
        if m := STATE_SETUP.match(x):
            setup[m.group(1)] = t
        elif m := STATE_SKIPPED.match(x):
            setup.pop(m.group(1), None)
        elif m := STATE_START.match(x):
            if open_:
                out.append((*open_[:3], t, open_[3]))
            open_ = (m.group(1), m.group(2), t, setup.pop(m.group(1), None))
        elif (m := STATE_END.match(x)) and open_ and m.group(1) == open_[0]:
            out.append((*open_[:3], t, open_[3]))
            open_ = None
    if open_:
        out.append((*open_[:3], float("inf"), open_[3]))
    return out


def read_with_pids(path):
    """The iPhone's lines as (time, pid, text), deduplicated like read(). The pid only tells processes apart in memory;
    it is never printed."""
    out, seen = [], set()
    if not path.exists():
        return out
    for line in path.read_text(errors="replace").splitlines():
        m = IOS.match(line)
        if m and line not in seen:
            seen.add(line)
            out.append((secs(*m.groups()[:3]), m.group(4), m.group(5)))
    return out


def capture_line_gaps(lines):
    """[(since, at, gap)] for the whole iPhone capture (CAPTURE_LINE_GAPS_BASIS), from read_with_pids(); each gap is
    {"since", "at", "after_state", "next"}: the last captured line before the loss that still shows the chain's state,
    the next transition or attempt line after it, the last captured state (with the last attempt number for a lost
    attempt), and that line's transition or attempt. One gap at most per line."""
    last, num, chain, held, gaps = {}, {}, {}, {}, []

    def gap(since, t, after_state, nxt):
        gaps.append((since, t, {"since": hms(since), "at": hms(t), "after_state": after_state, "next": nxt}))

    for t, pid, x in lines:
        if CHAIN_START.match(x):
            for d in (last, num, chain, held):
                d.pop(pid, None)
        elif m := TRANSITION.match(x):
            if pid in last and last[pid] != m.group(1):
                gap(held[pid], t, last[pid], f"{m.group(1)} -> {m.group(2)} on {m.group(3)}")
            last[pid] = m.group(2)
            chain[pid] = held[pid] = t
            if m.group(1) in ATTEMPT_RESET_STATES or m.group(2) in ATTEMPT_RESET_STATES:
                num[pid] = 0
        elif m := ATTEMPT.match(x):
            n = int(m.group(2))
            if pid in last and last[pid] != "RECONNECTING":
                gap(held[pid], t, last[pid], m.group(1))
                last[pid] = "RECONNECTING"
            elif pid in num and (n > num[pid] + 1 or n != num[pid] and not ATTEMPT_SCHEDULED.match(x)):
                # A whole attempt lost, or this attempt's back-off line: the lost lines follow the last chain line, not
                # a later "LK1 state" line (that of a transition into RECONNECTING comes after its first back-off line).
                gap(chain[pid], t, f"RECONNECTING (attempt {num[pid]})", m.group(1))
            num[pid] = n
            chain[pid] = held[pid] = t
        elif (m := STATE_SHOWN.match(x)) and last.get(pid) == m.group(1):
            held[pid] = t  # the state still held here: a lost transition out of it came later
    return gaps


def overlaps(since, at, lo, hi):
    """Whether a capture line gap's stretch (since, at) reaches into [lo, hi]."""
    return since < hi and at > lo


def gateway_link_ended(x):
    """A gateway line that ends a READY interval (see gateway_ready_intervals)."""
    if m := TRANSITION.match(x):
        return m.group(1) in TWO_SIDED_STATES and m.group(2) not in TWO_SIDED_STATES
    return bool(GW_LINK_ENDED.match(x) or ADAPTER_OFF.match(x))


def gateway_ready_intervals(gw):
    """[(from, to)] per gateway authenticated READY (gateway clock): from the gateway's last "central connected" at or
    before it (none: the READY itself) to its first later line that ends the link (gateway_link_ended) or the next
    "central connected" (none: open)."""
    out = []
    for t, x in gw:
        if (m := READY.match(x)) and m.group(1) == "authenticated":
            start = max((tc for tc, xc in gw if tc <= t and GW_CENTRAL_CONNECTED.match(xc)), default=t)
            end = min((te for te, xe in gw if te > t and (gateway_link_ended(xe) or GW_CENTRAL_CONNECTED.match(xe))),
                      default=float("inf"))
            out.append((start, end))
    return out


def two_sided(t, intervals):
    """Whether an iPhone READY at t (iPhone clock) lies in a gateway READY interval, within TWO_SIDED_TOLERANCE_S."""
    return any(a - TWO_SIDED_TOLERANCE_S <= t <= b + TWO_SIDED_TOLERANCE_S for a, b in intervals)


def within(lines, t0, t1):
    return [(t, x) for t, x in lines if t0 <= t < t1]


def first(lines, rx, t0, t1=float("inf")):
    """(time, match) of the first line in [t0, t1) that matches rx, or None."""
    return next(((t, m) for t, x in lines if t0 <= t < t1 and (m := rx.match(x))), None)


def phone(lines):
    s = {"ready_authenticated": 0, "ready_unauthenticated": 0, "sessions": [], "modes": [], "ble": [], "down": [],
         "transitions": [], "probe_misses": 0, "late_timers": 0, "app": [], "process_starts": [], "boot_starts": [], "central": []}
    for _, x in lines:
        if m := READY.match(x):
            s["ready_authenticated" if m.group(1) == "authenticated" else "ready_unauthenticated"] += 1
            s["sessions"].append(int(m.group(2)))
        elif UNAUTH.search(x):
            s["ready_unauthenticated"] += 0  # counted by READY; other lines only flag below
        if m := MODE.match(x):
            s["modes"].append(m.group(1))
        if m := BLE.match(x):
            s["ble"].append(m.group(1))
        if m := DOWN.match(x):
            s["down"].append(m.group(1))
        if m := TRANSITION.match(x):
            s["transitions"].append(f"{m.group(1)} -> {m.group(2)} on {m.group(3)}")
        if PROBE_MISS.match(x):
            s["probe_misses"] += 1
        if LATE.match(x):
            s["late_timers"] += 1
        if m := APP.match(x):
            s["app"].append(m.group(1))
        if m := PROCESS.match(x):
            s["process_starts"].append(f"app={m.group(1)} protected_data={m.group(2)}")
        if m := BOOT.match(x):
            s["boot_starts"].append(m.group(0))
        if m := GW_CENTRAL.match(x):
            s["central"].append(m.group(1))
    s["unauthenticated_lines"] = sum(1 for _, x in lines if UNAUTH.search(x))
    return s


def not_acknowledged(reason):
    if m := NO_PONG.match(reason):
        return f"not acknowledged: no Pong by the probe deadline, after {m.group(1)} ms"
    if NO_PONG_FIRST_FORM.match(reason):
        return "not acknowledged: no Pong by the probe deadline (wait not logged)"
    return f"not acknowledged: {reason}"


def match_event(e, tt, end, sends, acks, recvs, notes):
    """Fill event e for a trigger at tt whose window ends at end (the next trigger of any kind, or the state's end)."""
    send = next(((t, seq) for t, seq in sends if tt <= t < end), None)
    if send:
        e["sent"] = True
        e["seq"] = send[1]
        e["gateway_ack"] = next((a for t, seq, a in acks if seq == send[1] and send[0] <= t < end), None)
        recv = next(((t, m) for t, m in recvs if send[0] - 1.0 <= t < end), None)
        if recv:
            t, m = recv
            e |= {"received": True, "link_state": m.group(2), "authenticated": m.group(3) == "true",
                  "app": m.group(4), "delay_send_to_receive_ms": round((t - send[0]) * 1000)}
            note = next((m2 for t2, m2 in notes if t <= t2 < end), None)
            if note:
                e["notification"] = "posted" if note.group(2) and note.group(3) == "true" else (
                    "post failed" if note.group(2) else f"not posted: {note.group(5)}")
        elif (e["gateway_ack"] or "").startswith("acked"):
            # The iPhone's link answered the probe after the record: not a missed event, but its receipt is not in the
            # capture (EV-B04-BG-3 F13). Unknown, not false; a not acknowledged event stays false.
            e["received"] = None
            e["received_basis"] = RECEIVED_NULL_BASIS.format(ack=e["gateway_ack"])
    return e


def events(state_id, t0, t1, act, gw, io):
    """(silence events, after-restore event or None, gateway refusals) of one state occurrence."""
    mine = [(t, x) for t, x in act if t0 <= t < t1 and x.startswith(state_id + " ")]
    triggers = [(t, int(m.group(2))) for t, x in mine if (m := TRIGGER.match(x))]
    saw = [m.group(2) for t, x in mine if (m := OWNER_SAW.match(x))]
    restore = next((m.group(2) for t, x in mine if (m := RESTORE_DONE.match(x))), None)
    restore_trigger = next(((t, int(m.group(2))) for t, x in mine if (m := RESTORE_TRIGGER.match(x))), None)
    saw_restore = next((m.group(2) for t, x in mine if (m := OWNER_SAW_RESTORE.match(x))), None)
    # Every trigger ends the window of the one before it: a silence event never takes the after-restore send.
    starts = sorted([t for t, _ in triggers] + ([restore_trigger[0]] if restore_trigger else []))

    def window_end(tt):
        return next((t for t in starts if t > tt), t1)

    sends = [(t, int(m.group(1))) for t, x in gw if (m := SENT.match(x))]
    acks = [(t, int(m.group(1)), f"acked after {m.group(2)} ms") for t, x in gw if (m := ACKED.match(x))]
    acks += [(t, int(m.group(1)), not_acknowledged(m.group(2))) for t, x in gw if (m := NOT_ACKED.match(x))]
    acks.sort(key=lambda a: a[0])
    recvs = [(t, m) for t, x in io if (m := RECV.match(x))]
    notes = [(t, m) for t, x in io if (m := NOTIFIED.match(x))]
    refusals = [x for t, x in gw if REFUSED.match(x) and t0 <= t < t1]
    out = []
    for i, (tt, silence) in enumerate(triggers):
        e = {"silence_s": silence, "sent": False, "gateway_ack": None, "received": False, "notification": None,
             "owner_saw_notification": saw[i] if i < len(saw) else None}
        out.append(match_event(e, tt, window_end(tt), sends, acks, recvs, notes))
    after = None
    if restore_trigger:
        tt, rc = restore_trigger
        after = {"restore": restore, "triggered": True, "trigger_rc": rc, "sent": False, "gateway_ack": None,
                 "received": False, "notification": None, "owner_saw_notification": saw_restore}
        match_event(after, tt, window_end(tt), sends, acks, recvs, notes)
    elif restore:
        after = {"restore": restore, "triggered": False}
    return out, after, refusals


def median(xs):
    xs = sorted(xs)
    if not xs:
        return None
    n = len(xs)
    return xs[n // 2] if n % 2 else (xs[n // 2 - 1] + xs[n // 2]) / 2


def duplicates(io):
    """Receipts keyed by (the iPhone's current session number, gw_session_ms): a key seen twice is a duplicate."""
    session, seen, dup = None, set(), 0
    for _, x in io:
        if m := READY.match(x):
            session = int(m.group(2))
        elif (m := RECV.match(x)) and m.group(5) is not None:
            key = (session, int(m.group(5)))
            dup += key in seen
            seen.add(key)
    return dup


def gateway_restart(sid, t0, t1, act, gw):
    boot = next(((secs(*m.groups()[1:]), t) for t, x in act
                 if t0 <= t < t1 and (m := BOOT_DONE.match(x)) and m.group(1) == sid), None)
    starts = [t for t, x in gw if t0 - 600 <= t < t1 and BOOT_SESSION_START.match(x)]
    readies = [t for t, x in gw if t0 - 600 <= t < t1 and (m := READY.match(x)) and m.group(1) == "authenticated"]
    synth = [t for t, x in gw if t0 <= t < t1 and (SENT.match(x) or REFUSED.match(x))]
    first_ready = next((t for t in readies if not starts or t >= starts[0]), None)
    out = {"after_boot_start_gateway_clock": starts[0] if starts else None,
           "first_authenticated_ready_gateway_clock": first_ready,
           "ready_before_first_trigger": (first_ready is not None and (not synth or first_ready < synth[0])),
           "boot_completed_to_ready_s": None}
    if boot and first_ready is not None:
        out["boot_completed_to_ready_s"] = round(first_ready - boot[0], 1)
    return out


def adapter_label(x):
    """A short label for a gateway line that tells what its GATT server, advertising or session did; None otherwise."""
    if m := ADAPTER_OFF.match(x):
        return f"adapter off (central={m.group(1)})"
    if m := ADAPTER_ON.match(x):
        return "adapter on: opened again" + (f" (attempt {m.group(1)})" if m.group(1) else "")
    if m := ADAPTER_NOT_OPENED.match(x):
        return f"adapter on: not opened ({m.group(1)})" + (", Stop/Start needed" if "Stop/Start" in m.group(2) else "")
    if m := ADV_NOT_STARTED.match(x):
        return f"advertising not started: {m.group(1)}"
    if START_BT_OFF.match(x):
        return "start refused: Bluetooth is off"
    if GW_STOPPED.match(x):
        return "stopped"
    if GW_START.match(x):
        return f"start ({start_kind(x)})"
    if ADVERTISING.match(x):
        return "advertising"
    if m := GW_CENTRAL.match(x):
        return f"central {m.group(1)}"
    if (m := READY.match(x)) and m.group(1) == "authenticated":
        return "READY"
    return None


def start_kind(x):
    """What a gateway "start: GATT server, KIND[, …]" line started: "LK1 session", "unauthenticated LT1 echo test",
    "unauthenticated LK1 session test", or "unknown" for a line without a kind."""
    rest = x[len("start: GATT server"):]
    return rest[2:].split(", ")[0] if rest.startswith(", ") else "unknown"


def gateway_adapter(w0, t1, gw):
    """What the gateway logged about its adapter, server, advertising and session from w0 (setup or start) to t1."""
    lines = [(t, x) for t, x in gw if w0 <= t < t1]
    reopened = [t for t, x in lines if ADAPTER_ON.match(x)]
    out = {"sequence": [f"{hms(t)} {lab}" for t, x in lines if (lab := adapter_label(x))],
           "closed_central": [m.group(1) for _, x in lines if (m := ADAPTER_OFF.match(x))],
           "opened_again_attempts": [int(m.group(1) or 1) for _, x in lines if (m := ADAPTER_ON.match(x))],
           "not_opened": [m.group(1) for _, x in lines if (m := ADAPTER_NOT_OPENED.match(x))],
           "manual_recovery_needed": any((m := ADAPTER_NOT_OPENED.match(x)) and "Stop/Start" in m.group(2)
                                         for _, x in lines),
           "advertising_not_started": [m.group(1) for _, x in lines if (m := ADV_NOT_STARTED.match(x))],
           "start_refused_bluetooth_off": sum(1 for _, x in lines if START_BT_OFF.match(x)),
           "advertising_after_adapter_on": None, "adapter_on_to_advertising_s": None, "adapter_on_to_first_ready_s": None}
    if reopened:
        on = reopened[-1]
        adv = next((t for t, x in lines if t > on and ADVERTISING.match(x)), None)
        ready = next((t for t, x in lines if t > on and (m := READY.match(x)) and m.group(1) == "authenticated"), None)
        out["advertising_after_adapter_on"] = adv is not None
        out["adapter_on_to_advertising_s"] = None if adv is None else round(adv - on, 1)
        out["adapter_on_to_first_ready_s"] = None if ready is None else round(ready - on, 1)
    return out


def restore_trigger_order(sid, w0, t0, t1, act, gw):
    """B4/B11/B12: the gateway's line for the trigger after the restore (SYNTH queued/sent or refused, the first at or
    after the run's trigger line, as for the events) and whether the gateway had an authenticated READY after its last
    "adapter off" before that line. Gateway clock only; null without a restore trigger, its line or an "adapter off"."""
    out = {"restore_trigger_gateway_clock": None, "ready_before_restore_trigger": None}
    tt = next((t for t, x in act if t0 <= t < t1 and (m := RESTORE_TRIGGER.match(x)) and m.group(1) == sid), None)
    g = None if tt is None else next((t for t, x in gw if tt <= t < t1 and (SENT.match(x) or REFUSED.match(x))), None)
    if g is None:
        return out
    out["restore_trigger_gateway_clock"] = hms(g)
    off = max((t for t, x in gw if w0 <= t < g and ADAPTER_OFF.match(x)), default=None)
    if off is not None:
        out["ready_before_restore_trigger"] = any(off < t < g and (m := READY.match(x)) and m.group(1) == "authenticated"
                                                  for t, x in gw)
    return out


def stop_while_off(w0, t1, gw, io):
    """B12: from the gateway's "stopped" to its next start of any kind ("start: GATT server, …", a person's tap) the
    gateway must do nothing (gateway clock). The READY times are measured from the first LK1 session start after the
    stop ("start: GATT server, LK1 session, …"), never from an LT1 echo start or another start tapped before it; every
    start after the stop is listed with its kind, and the first LT1 echo start is reported apart."""
    stopped = first(gw, GW_STOPPED, w0, t1)
    out = {"stopped": stopped is not None, "bluetooth_off_before_stop": None, "start_after_stop": False,
           "while_stopped": [], "iphone_ready_while_stopped": 0, "starts_after_stop": [], "echo_start_after_stop": None,
           "lk1_start_after_stop": None, "gateway_first_ready_after_start_s": None,
           "iphone_first_ready_after_start_s": None, "ready_only_after_start": None}
    if not stopped:
        return out
    ts = stopped[0]
    out["bluetooth_off_before_stop"] = first(gw, ADAPTER_OFF, w0, ts) is not None
    start = first(gw, GW_START, ts, t1)
    te = start[0] if start else t1
    out["start_after_stop"] = start is not None
    # Anything the stopped gateway did: its adapter followed, a server opened, advertising, a central or a READY (a
    # disconnect is not coming back). The iPhone's READYs in that time are counted apart: another clock, observation.
    out["while_stopped"] = [lab for t, x in gw if ts < t < te and (lab := adapter_label(x))
                            and lab not in ("stopped", "central disconnected")]
    out["iphone_ready_while_stopped"] = sum(1 for t, x in io if ts < t < te and (m := READY.match(x))
                                            and m.group(1) == "authenticated")
    out["starts_after_stop"] = [{"at": hms(t), "kind": start_kind(x), "after_stop_s": round(t - ts, 1)}
                                for t, x in gw if ts < t < t1 and GW_START.match(x)]
    echo = first(gw, ECHO_START, ts, t1)
    if echo:
        out["echo_start_after_stop"] = {"at": hms(echo[0]), "after_stop_s": round(echo[0] - ts, 1)}
    lk1 = first(gw, LK1_START, ts, t1)
    if lk1:
        tl = lk1[0]
        out["lk1_start_after_stop"] = {"at": hms(tl), "after_stop_s": round(tl - ts, 1)}
        g = first([(t, x) for t, x in gw if (m := READY.match(x)) and m.group(1) == "authenticated"], READY, tl, t1)
        i = first([(t, x) for t, x in io if (m := READY.match(x)) and m.group(1) == "authenticated"], READY, tl, t1)
        out["gateway_first_ready_after_start_s"] = round(g[0] - tl, 1) if g else None
        out["iphone_first_ready_after_start_s"] = round(i[0] - tl, 1) if i else None  # two clocks: an observation
        out["ready_only_after_start"] = not out["while_stopped"] and g is not None
    return out


def iphone_restart(sid, t0, t1, w0, act, io, gw, gaps, line_gaps=()):
    """B9/B13: the owner's lock screen / first unlock / gateway back (Mac clock), the iPhone's first process start,
    authenticated READY and event after the restart (iPhone clock), each relative to the owner's steps. line_gaps:
    capture_line_gaps() of the whole iPhone capture."""
    mine = [(t, x) for t, x in act if t0 <= t < t1 and x.startswith(sid + " ")]
    lock = next((t for t, x in mine if LOCK_SCREEN.match(x)), None)
    unlock = next((t for t, x in mine if FIRST_UNLOCK.match(x)), None)
    back = next((t for t, x in mine if GATEWAY_BACK.match(x)), None)
    shown = next((t for t, x in mine if RESTORE_SHOWN.match(x)), None)
    shown_basis = "logged" if shown is not None else None
    if shown is None:  # older logs: the RESTORE prompt came right after the last silence answer
        done = next((t for t, x in mine if RESTORE_DONE.match(x)), t1)
        shown = max((t for t, x in mine if t < done and OWNER_ANSWER.match(x)), default=None)
        shown_basis = None if shown is None else "the last silence answer before it (older log)"

    def rel(t):
        r = {"after_lock_screen_s": None if lock is None else round(t - lock, 1),
             "after_first_unlock_s": None if unlock is None else round(t - unlock, 1),
             "after_restore_step_s": None if shown is None else round(t - shown, 1)}
        if sid == GATEWAY_OUT_OF_RANGE_RESTART:
            r["after_gateway_back_s"] = None if back is None else round(t - back, 1)
        return r

    out = {"clock_basis": RESTART_CLOCK_BASIS + ("; " + GATEWAY_BACK_BASIS if sid == GATEWAY_OUT_OF_RANGE_RESTART else ""),
           "lock_screen_after_boot": None if lock is None else hms(lock),
           "first_unlock": None if unlock is None else hms(unlock),
           "lock_screen_to_first_unlock_s": None if lock is None or unlock is None else round(unlock - lock, 1)}
    if sid == GATEWAY_OUT_OF_RANGE_RESTART:
        out["gateway_back"] = None if back is None else hms(back)
    out["restore_step_shown"] = None if shown is None else hms(shown)
    out["restore_step_basis"] = shown_basis
    # The restart's own lines start at the owner's lock-screen step: the power-off came before it, so a process start,
    # READY or event from then on is the new process's, while one between "Bn setup" and the power-off (the owner
    # opening the app at the SETUP step) is not (review round 4, F7). Older logs without that step: from the first
    # process start in the occurrence, else from the state's start.
    if lock is not None:
        proc = first(io, PROCESS, lock, t1)
        after = lock
    else:
        proc = first(io, PROCESS, w0, t1)
        after = proc[0] if proc else t0
    out["first_process_start"] = None if not proc else {
        "at": hms(proc[0]), "app": proc[1].group(1), "protected_data": proc[1].group(2), **rel(proc[0])}
    readies = [(t, m) for t, x in io if after <= t < t1 and (m := READY.match(x)) and m.group(1) == "authenticated"]
    # The verdict's READY (restart_verdict, the front check): the first iPhone READY, one-sided or not, as in version 1.
    ready = readies[0] if readies else None
    # F14 of EV-B04-BG-3: the timings use the first iPhone READY the gateway also reached. Without any gateway central
    # or READY line in the occurrence nothing can be compared: the first iPhone READY, two_sided null.
    known = any(after <= t < t1 and (GW_CENTRAL.match(x) or ((m := READY.match(x)) and m.group(1) == "authenticated"))
                for t, x in gw)
    intervals = gateway_ready_intervals(gw) if known else []
    both = next(((t, m) for t, m in readies if two_sided(t, intervals)), None) if known else ready
    one = next(((t, m) for t, m in readies if (both is None or t < both[0]) and not two_sided(t, intervals)),
               None) if known else None
    out["first_authenticated_ready"] = None
    # The front check (restart_verdict) runs from the lock-screen step: nobody can open the app before the first unlock,
    # so a front or background line after that step is the owner's opening after the restart, also in a process that
    # ended before iOS relaunched the app for the READY (the connect refreshed at that opening may be the one that led
    # to the READY: review round 5). Older logs without that step: from the last process start before the READY.
    front_from = after
    if ready:
        if lock is None:
            front_from = max([after] + [t for t, x in io if after <= t <= ready[0] and PROCESS.match(x)])
    if both:
        place = None  # the app's place then: the last process start, app line or app-active line before the READY
        for t, x in io:
            if after <= t <= both[0]:
                if m := PROCESS.match(x):
                    place = m.group(1)
                elif m := APP.match(x):
                    place = m.group(1)
                elif APP_ACTIVE.match(x):
                    place = "front"
        out["first_authenticated_ready"] = {"at": hms(both[0]), "session": int(both[1].group(2)), "app": place,
                                            "two_sided": True if known else None, **rel(both[0])}
    out["first_one_sided_ready"] = None if not one else {
        "at": hms(one[0]), "session": int(one[1].group(2)), **rel(one[0]), "basis": ONE_SIDED_BASIS}
    out["verdict_ready_two_sided"] = None if not ready or not known else two_sided(ready[0], intervals)
    recv = first(io, RECV, after, t1)
    out["first_event_received"] = None if not recv else {"at": hms(recv[0]), "app": recv[1].group(4), **rel(recv[0])}
    # The gateway's first probe Pong after the restart (its clock): shows when the first event reached the iPhone's
    # link also when the capture lost the receipt line (EV-B04-BG-3 B9#3).
    ack = first(gw, ACKED, after, t1)
    out["first_event_acked"] = None if not ack else {"at": hms(ack[0]), "clock": "gateway",
                                                     "after_ms": int(ack[1].group(2)), **rel(ack[0])}
    if sid == GATEWAY_OUT_OF_RANGE_RESTART:
        c = first(gw, GW_CENTRAL_CONNECTED, unlock if unlock is not None else after, t1)
        out["gateway_first_central"] = None if not c else {
            "at": hms(c[0]), **rel(c[0]), "iphone_ready_after_it_s": None if not both else round(both[0] - c[0], 1)}
    mine_io = [(t, x) for t, x in io if after <= t < t1]
    out["scans"] = [scan_outcome(t, mine_io, rel) for t, x in mine_io if SCANNING.match(x)]
    found = first(mine_io, FOUND, after)
    out["first_found"] = None if not found else {"at": hms(found[0]), "detail": found[1].group(1), **rel(found[0])}
    out["connects"] = [connect_outcome(t, m.group(1), mine_io, rel) for t, x in mine_io if (m := CONNECT_ISSUED.match(x))]
    out["gateway_advertising"] = [{"at": hms(t), **rel(t)} for t, x in gw if after <= t < t1 and ADVERTISING.match(x)]
    out["refreshes"] = [{"at": hms(t), "why": m.group(1), **rel(t)} for t, x in mine_io if (m := REFRESHED.match(x))]
    up = first(mine_io, LINK_UP, after)
    out["first_link_up"] = None if not up else {"at": hms(up[0]), "line": up[1].group(1) or up[1].group(2), **rel(up[0])}
    out["connect_timeouts"] = [
        {"at": hms(t), "transition": f"{m.group(1)} -> {m.group(2)} on {m.group(3)}", **rel(t),
         "after_first_authenticated_ready_s": None if not both else round(t - both[0], 1),
         "link_up_before_it": link_up_before(t, mine_io)}
        for t, x in io if after <= t < t1 and (m := TRANSITION.match(x))
        and m.group(1) == "CONNECTING" and m.group(3).lower() == "timeout"]
    # From the restart's own lines on, like first_link_up, scans and connects (the app can log before the owner's
    # logged first unlock: in EV-B04-BG-3 B9 the process started 6.2 s before it).
    hi = both[0] if both else min(t1, shown if shown is not None else t1)
    out["capture_line_gaps_before_ready"] = {"gaps": [g for s, t, g in line_gaps if overlaps(s, t, after, hi)],
                                             "basis": GAPS_BEFORE_READY_BASIS}
    # Before the owner was asked to open the app (Mac clock against the iPhone's; both on network time, far less apart
    # than a person takes to open an app): true means the READY or the event did not come from the owner's opening.
    # The READY's answer is the B9/B13 pass signal (restart_verdict): false also when the step was shown and no READY
    # came at all; null, with a reason, when it cannot be judged.
    out["ready_before_restore_step"], out["ready_before_restore_step_reason"] = restart_verdict(
        shown, ready, after, front_from, unlock, t1, io, gw, gaps)
    out["first_event_before_restore_step"] = None if not recv or shown is None else recv[0] < shown
    return out


def restart_verdict(shown, ready, after, front_from, unlock, t1, io, gw, gaps):
    """B9/B13's pass signal and, when it is null or read through a capture gap, why: (True, None) for an authenticated
    iPhone READY before the RESTORE step with the app not brought to the front between the lock-screen step (older logs
    without it: the last process start) and the READY (iOS's relaunch, not a person's opening; an opening in a process
    that ended before the READY's counts too); (True, basis) when the READY line is lost
    in the capture's restart gap and the rest shows a background session before the step (restart_gap_pass); (False,
    None) for no sign of a session before the step; (None, reason) without a RESTORE step, when the app came to the
    front or left it ('LK1 app background') before the READY, when a capture gap after the first unlock may hide such a
    line, or when no iPhone READY line came before the step but another line shows a session before it (the gateway's
    authenticated READY, 'SYNTH queued' or 'SYNTH acked', or an authenticated 'SYNTH recv' on the iPhone)."""
    if shown is None:
        return None, "no RESTORE step was shown"
    if ready and ready[0] < shown:
        relaunch = max([front_from] + [t for t, x in io if front_from <= t <= ready[0] and PROCESS.match(x)])

        def where(t):  # a line of a process that ended before the one that was READY
            return " in an earlier process after the restart" if t < relaunch else ""
        front = next((t for t, x in io if front_from <= t <= ready[0] and front_line(x)), None)
        if front is not None:
            return None, (f"not judged: the app came to the front at {hms(front)}{where(front)}, before the READY "
                          "(opened before the RESTORE step)")
        left = next((t for t, x in io if front_from <= t <= ready[0] and (m := APP.match(x)) and m.group(1) == "background"),
                    None)
        if left is not None:
            return None, (f"not judged: the app left the front at {hms(left)} ('LK1 app background'){where(left)}, "
                          "before the READY: it was on screen before it (opened before the RESTORE step)")
        gap = next(((gs, ge) for gs, ge in gaps if unlock is not None and blind_gap(gs, ge, max(unlock, front_from),
                                                                                    ready[0], unlock)), None)
        if gap is not None:
            return None, (f"not judged: the iPhone relay was down from about {hms(gap[0])} to {hms(gap[1])}, after the "
                          "first unlock and before the READY (a capture gap: a front line may be lost)")
        return True, None
    basis = restart_gap_pass(shown, unlock, t1, io, gw, gaps)
    if basis:
        return True, basis
    end = min(shown, t1)
    seen = [(t, f"the gateway's authenticated READY at {hms(t)} (gateway clock)") for t, x in gw
            if after <= t < end and (m := READY.match(x)) and m.group(1) == "authenticated"]
    seen += [(t, f"the gateway's '{x.split(' seq=')[0].removeprefix('LK1 ')}' at {hms(t)} (gateway clock; only over an "
                 "authenticated READY session)") for t, x in gw if after <= t < end and (SENT.match(x) or ACKED.match(x))]
    seen += [(t, f"an authenticated 'SYNTH recv' on the iPhone at {hms(t)}") for t, x in io
             if after <= t < end and (m := RECV.match(x)) and m.group(3) == "true"]
    if seen:
        none = ("no iPhone READY line" if not ready else
                f"no iPhone READY line before the RESTORE step (the first, at {hms(ready[0])}, came after it)")
        return None, f"{none} (a capture gap?), but {min(seen)[1]}, before the RESTORE step"
    return False, None  # the step was shown and no sign of a session came before it


def blind_gap(gs, ge, lo, hi, unlock):
    """Whether a relay gap [gs, ge] can hide a front line between lo (the first unlock; in an older log without the
    lock-screen step, the last process start before the READY when it is later) and
    hi (the READY): it overlaps them and is not the restart gap's tail (begun before the first unlock, back at most
    RESTART_GAP_AFTER_UNLOCK_S after it: the seconds the capture always loses after a restart)."""
    return ge > lo and gs <= hi and not (gs < unlock and ge <= unlock + RESTART_GAP_AFTER_UNLOCK_S)


def restart_gap_pass(shown, unlock, t1, io, gw, gaps):
    """B9/B13 read through the restart gap (review round 4, F9): the capture always loses the seconds after the first
    unlock, when a fast relaunch would be READY. True, with this basis, only when no iPhone READY line came before the
    step, the relay's gap began before the first unlock and was back at most RESTART_GAP_AFTER_UNLOCK_S after it, the
    gateway's authenticated READY lies in that gap, and the iPhone's first authenticated 'SYNTH recv' after the gap,
    before the step, has an app place other than front, with no process start, front or background line and no other
    gap between the gap's end and it. An opening and leaving of the app inside those few seconds stays unseen, as
    for a READY line (the owner is told not to open the app)."""
    if unlock is None:
        return None
    gap = next(((gs, ge) for gs, ge in gaps if gs <= unlock < ge <= unlock + RESTART_GAP_AFTER_UNLOCK_S), None)
    if gap is None:
        return None
    gs, ge = gap
    g = next((t for t, x in gw if gs <= t <= ge and (m := READY.match(x)) and m.group(1) == "authenticated"), None)
    r = next(((t, m) for t, x in io if ge <= t < min(shown, t1) and (m := RECV.match(x)) and m.group(3) == "true"), None)
    if g is None or r is None or r[1].group(4) == "front":
        return None
    if any(ge <= t <= r[0] and (PROCESS.match(x) or APP.match(x) or front_line(x)) for t, x in io):
        return None
    if any(g2 != gap and g2[1] > ge and g2[0] <= r[0] for g2 in gaps):
        return None
    return (f"read through the restart gap: the iPhone relay was down from about {hms(gs)} to {hms(ge)} across the first "
            f"unlock, the gateway's authenticated READY at {hms(g)} (gateway clock) lies in it, and the authenticated "
            f"'SYNTH recv' at {hms(r[0])} (app={r[1].group(4)}) came before the RESTORE step with no process start, front "
            "or background line and no other gap after the gap's end")


def relay_gaps(status, t_end):
    """The iPhone relay's gaps from the capture's notes, Mac clock in whole seconds: from a down note (a 'silent for N
    s' one N s earlier) to the next 'back after N s' (N s before it without a down note); one still open runs to
    t_end."""
    gaps, start = [], None
    for t, x in status:
        if m := RELAY_DOWN.match(x):
            if start is None:
                start = t - int(m.group(1) or 0)
        elif m := RELAY_BACK.match(x):
            gaps.append((t - int(m.group(1)) if start is None else start, t))
            start = None
    if start is not None:
        gaps.append((start, t_end))
    return gaps


def scan_outcome(t, lines, rel):
    """One "LK1 BLE SCANNING" after an iPhone restart: the scan's first report and how long it took, the transport's
    "LK1 BLE FOUND (…)" (it holds the gateway until the driver asks for the connect) or "LK1 BLE CONNECTING (…)" (a
    refreshed connect starts at the scan's first report, with no FOUND line), as logged; both null when the next
    SCANNING or the occurrence's end came first."""
    out = {"at": hms(t), **rel(t), "first_report": None, "first_report_after_s": None}
    for t2, x in lines:
        if t2 <= t:
            continue
        if SCANNING.match(x):
            break
        if FOUND.match(x) or CONNECT_ISSUED.match(x):
            out["first_report"], out["first_report_after_s"] = x.removeprefix("LK1 BLE "), round(t2 - t, 1)
            break
    return out


def front_line(x):
    """An iPhone line that shows the app on screen: started in front, came to the front ("LK1 app front", also "…
    (became active)"), became active (DIAG1), or a connect refreshed because it came to the front."""
    if (m := PROCESS.match(x)) or (m := APP.match(x)):
        return m.group(1) == "front"
    if APP_ACTIVE.match(x):
        return True
    return bool((m := REFRESHED.match(x)) and m.group(1) == "asked by the app")


def connect_outcome(t, detail, lines, rel):
    """One "LK1 BLE CONNECTING (…)" after an iPhone restart: its detail, start delay and what came first after it."""
    delay = START_DELAY.search(detail or "")
    out = {"at": hms(t), "detail": detail, "start_delay_ms": None if not delay else int(delay.group(1)), **rel(t),
           "outcome": None, "outcome_after_s": None}
    for t2, x in lines:
        if t2 <= t:
            continue
        if m := CONNECT_FAILED.match(x):
            what = m.group(1).lower()
        elif RESTORED_ENDED.match(x):
            what = "restored ended"
        else:
            what = next((name for rx, name in CONNECT_OUTCOMES if rx.match(x)), None)
        if what:
            out["outcome"], out["outcome_after_s"] = what, round(t2 - t, 1)
            break
    return out


def link_up_before(t, lines):
    """Whether a link-up line came between the last connect issued before t and t; None without such a connect."""
    issued = max((t0 for t0, x in lines if t0 < t and CONNECT_ISSUED.match(x)), default=None)
    return None if issued is None else any(issued < t0 < t and LINK_UP.match(x) for t0, x in lines)


def report(log_dir, stamp):
    d = Path(log_dir)
    io = read(d / f"lt1-ios-{stamp}.log", IOS)
    gw = read(d / f"lt1-android-{stamp}.log", AND)
    act = read(d / f"lk1-bg-{stamp}.log", ACT)
    status = read(d / f"lt1-ios-{stamp}.status", STATUS)
    gaps = relay_gaps(status, max([t for t, _ in io + act + status], default=0) + 1)
    line_gaps = capture_line_gaps(read_with_pids(d / f"lt1-ios-{stamp}.log"))
    result = {"report_version": REPORT_VERSION, "report_version_note": REPORT_VERSION_NOTE, "stamp": stamp,
              "clock_basis": CLOCK_BASIS, "capture_line_gaps_basis": CAPTURE_LINE_GAPS_BASIS, "baseline_delay_ms": None,
              "states": [], "checks": {}}
    unauth = 0
    unauth_events = 0
    stopped_gateway = []  # per B12 occurrence with a "stopped" line: did the stopped gateway stay down?
    rows = []
    seen = {}
    restart_pass = {}  # B9/B13 occurrence key -> ready_before_restore_step (the pass signal; reported, not a check)
    windows = []  # every occurrence's [SETUP step or start, end): a capture line gap that overlaps none is outside
    for sid, title, t0, t1, setup in states(act):
        seen[sid] = seen.get(sid, 0) + 1
        key = sid if seen[sid] == 1 else f"{sid}#{seen[sid]}"
        w0 = t0 if setup is None else setup
        windows.append((w0, t1))
        p_io = phone(within(io, t0, t1))
        p_gw = phone(within(gw, t0, t1))
        ev, after, refusals = events(sid, t0, t1, act, gw, io)
        unauth += p_io["unauthenticated_lines"] + p_gw["unauthenticated_lines"]
        unauth_events += sum(1 for e in ev + ([after] if after else []) if e.get("received") and not e.get("authenticated"))
        row = {
            "state": sid, "key": key, "title": title,
            "iphone": {"ble": p_io["ble"], "down_states": p_io["down"], "transitions": p_io["transitions"],
                       "authenticated_ready": p_io["ready_authenticated"],
                       "new_sessions_epochs": p_io["sessions"], "handshakes": p_io["modes"], "app": p_io["app"],
                       "process_starts": p_io["process_starts"], "late_timers": p_io["late_timers"]},
            "gateway": {"central": p_gw["central"], "down_states": p_gw["down"], "authenticated_ready": p_gw["ready_authenticated"],
                        "new_sessions_epochs": p_gw["sessions"], "handshakes": p_gw["modes"], "probe_misses": p_gw["probe_misses"],
                        "boot_starts": p_gw["boot_starts"], "synthetic_refusals": refusals},
            "events": ev,
            "events_received": sum(1 for e in ev if e["received"]), "events_sent": sum(1 for e in ev if e["sent"]),
            "events_capture_lost": sum(1 for e in ev if e["received"] is None),
            "after_restore_event": after,
            "during_setup": None,
            "capture_notes": [f"{hms(t)} {x}" for t, x in status if w0 <= t < t1],
            "capture_checks": [f"{hms(t)} {m.group(2)}" for t, x in act if t0 <= t < t1 and (m := CAPTURE_CHECK.match(x))
                               and m.group(1) == sid],
            "capture_line_gaps": [g for s, t, g in line_gaps if overlaps(s, t, w0, t1)],
            "ended_by_the_owner": next((m.group(2) for t, x in act if t0 <= t < t1 and (m := STEP_ENDED.match(x))
                                        and m.group(1) == sid), None),
        }
        if setup is not None:
            s_io, s_gw = phone(within(io, setup, t0)), phone(within(gw, setup, t0))
            unauth += s_io["unauthenticated_lines"] + s_gw["unauthenticated_lines"]
            row["during_setup"] = {"seconds": round(t0 - setup, 1), "iphone_ble": s_io["ble"],
                                   "iphone_down_states": s_io["down"], "gateway_central": s_gw["central"],
                                   "gateway_down_states": s_gw["down"]}
        if sid == GATEWAY_RESTART:
            row["gateway_restart"] = gateway_restart(sid, t0, t1, act, gw)
        if sid in ADAPTER_STATES:
            row["gateway_adapter"] = gateway_adapter(w0, t1, gw)
            row["gateway_adapter"] |= restore_trigger_order(sid, w0, t0, t1, act, gw)
        if sid == STOP_WHILE_OFF:
            row["stop_while_off"] = s = stop_while_off(w0, t1, gw, io)
            if s["stopped"]:
                stopped_gateway.append(not s["while_stopped"])
        if sid in IPHONE_RESTARTS:
            row["iphone_restart"] = iphone_restart(sid, t0, t1, w0, act, io, gw, gaps, line_gaps)
            restart_pass[key] = row["iphone_restart"]["ready_before_restore_step"]
        rows.append(row)
    base = median([e["delay_send_to_receive_ms"] for r in rows if r["state"] == BASELINE
                   for e in r["events"] + ([r["after_restore_event"]] if r["after_restore_event"] else [])
                   if "delay_send_to_receive_ms" in e])
    result["baseline_delay_ms"] = base
    for r in rows:
        for e in r["events"] + ([r["after_restore_event"]] if r["after_restore_event"] else []):
            if "delay_send_to_receive_ms" in e:
                e["delay_raw_ms"] = e.pop("delay_send_to_receive_ms")
                e["delay_baseline_corrected_ms"] = None if base is None else round(e["delay_raw_ms"] - base)
    result["states"] = rows
    # The start step's, between states, after the run: lines lost where no state looks (EV-B04-BG-3: the start step
    # lost the restored connect's RECONNECTING lines).
    result["capture_line_gaps_outside_states"] = [g for s, t, g in line_gaps
                                                  if not any(overlaps(s, t, lo, hi) for lo, hi in windows)]
    if restart_pass:
        result["iphone_restart_pass"] = {"criterion": IPHONE_RESTART_PASS, "ready_judged": VERDICT_READY,
                                         "occurrences": restart_pass}
    dup = duplicates(io)
    result["checks"] = {"no_unauthenticated_session": unauth == 0,
                        "events_only_over_authenticated_sessions": unauth_events == 0,
                        "no_event_received_twice": dup == 0}
    # A failed check, not an observation: whether events arrive depends on iOS and the radio, which the run observes;
    # a gateway the person stopped is our own state machine, and nothing outside it can make it reopen its GATT server,
    # advertise, accept a central or finish a handshake before its next start. Only gateway lines are compared (one
    # clock). Present only when a B12 occurrence has the "stopped" line (the owner did the step), so older logs keep
    # their three checks.
    if stopped_gateway:
        result["checks"]["stopped_gateway_stays_down"] = all(stopped_gateway)
    return result


def capture_check(log_dir, stamp):
    """--capture-check: one line when the last trigger (after a silence or after the restore) of the state still open in
    the run's log has an event that is received null (match_event: the gateway logged its Pong, the iPhone capture has
    no "SYNTH recv" for it), else None. Times and fixed text only."""
    d = Path(log_dir)
    act = read(d / f"lk1-bg-{stamp}.log", ACT)
    st = states(act)
    if not st or st[-1][3] != float("inf"):
        return None  # no state open: the run is between states or ended
    sid, _, t0, t1, _ = st[-1]
    gw = read(d / f"lt1-android-{stamp}.log", AND)
    ev, after, _ = events(sid, t0, t1, act, gw, read(d / f"lt1-ios-{stamp}.log", IOS))
    last = max(((t, x) for t, x in act if t0 <= t and x.startswith(sid + " ")
                and (TRIGGER.match(x) or RESTORE_TRIGGER.match(x))), default=None)
    if last is None:
        return None
    e = after if RESTORE_TRIGGER.match(last[1]) else (ev[-1] if ev else None)
    if e is None or e.get("received") is not None:
        return None
    sends = [(t, int(m.group(1))) for t, x in gw if (m := SENT.match(x))]
    send = next(((t, seq) for t, seq in sends if t >= last[0]), None)
    ack = None if not send else next((t for t, x in gw if t >= send[0] and (m := ACKED.match(x))
                                      and int(m.group(1)) == send[1]), None)
    when = "" if ack is None else f" at {hms(ack)} (gateway clock)"
    return (f"the gateway's probe Pong came{when}, {e.get('gateway_ack')}, but no 'LK1 SYNTH recv' for this event is "
            "in the iPhone capture (lost in the capture or not logged)")


# ---------------------------------------------------------------- self test (synthetic log lines only)

def _write(d, ios, gw, act, status=None):
    p = Path(d)
    (p / "lt1-ios-T.log").write_text(ios)
    (p / "lt1-android-T.log").write_text(gw)
    (p / "lk1-bg-T.log").write_text(act)
    if status is not None:
        (p / "lt1-ios-T.status").write_text(status)
    return report(d, "T")


I = "Dec  5 {} SimCompanion(SimCompanion)[101] <Notice>: {}"
G = "12-05 {} I/SCLinkTest( 900): {}"
ASK = "Did a 'Test event' notification show on the iPhone within 15 s?"


def _lines(fmt, rows):
    return "\n".join(fmt.format(t, x) for t, x in rows) + "\n"


def _self_test_old_format():
    ios = _lines(I, [
        ("10:00:00.100", "LK1 process start: app=front protected_data=yes"),
        ("10:00:01.000", "LK1 BLE SCANNING"),
        ("10:00:02.000", "LK1 Noise RECONNECT as initiator"),
        ("10:00:02.500", "LK1 READY v1.1 send_limit=66560 B authenticated session=1"),
        ("10:00:30.150", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=front gw_session_ms=28000"),
        ("10:00:30.160", "LK1 SYNTH notification posted seq=1 ok=true"),
        ("10:00:50.000", "LK1 app background state=READY"),
        ("10:01:10.400", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=background gw_session_ms=68000"),
        ("10:01:10.410", "LK1 SYNTH notification posted seq=1 ok=true"),
        ("10:06:25.300", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=locked-protected-data gw_session_ms=383000"),
        ("10:06:25.320", "LK1 SYNTH notification not posted seq=1: authorization=denied"),
        ("10:10:00.000", "LK1 state RECONNECTING"),
        ("10:12:00.000", "LK1 BLE CONNECTING (RSSI -60 dBm)"),
        ("10:12:01.000", "LK1 Noise RECONNECT as initiator"),
        ("10:12:01.500", "LK1 READY v1.1 send_limit=66560 B authenticated session=2"),
        ("10:21:00.000", "LK1 Noise RECONNECT as initiator"),
        ("10:21:00.500", "LK1 READY v1.1 send_limit=66560 B authenticated session=3"),
        ("10:22:10.250", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=locked-protected-data gw_session_ms=70000"),
    ])
    gw = _lines(G, [
        ("10:00:02.600", "LK1 READY v1.1 send_limit=66560 B authenticated session=1"),
        ("10:00:30.100", "SYNTH sent seq=1 t=100 session_ms=28000"),  # the line before device run 20261205-125741
        ("10:01:10.300", "SYNTH queued seq=1 t=123456 session_ms=68000"),
        ("10:01:10.420", "SYNTH acked seq=1 after_ms=120"),
        ("10:06:25.100", "SYNTH queued seq=1 t=438256 session_ms=383000"),
        ("10:06:25.400", "SYNTH acked seq=1 after_ms=300"),
        ("10:10:00.000", "central disconnected"),
        ("10:10:20.000", "LK1 no Pong within 10000 ms: link quality dropped"),
        ("10:11:10.000", "SYNTH refused: no authenticated READY session"),
        ("10:12:01.600", "LK1 READY v1.1 send_limit=66560 B authenticated session=2"),
        ("10:20:40.000", "start: after boot, pairing stored and Bluetooth permissions granted: starting the LK1 session service"),
        ("10:21:00.600", "LK1 READY v1.1 send_limit=66560 B authenticated session=1"),
        ("10:22:10.100", "SYNTH queued seq=1 t=70000 session_ms=70000"),
        ("10:22:20.100", "SYNTH not acknowledged seq=1: no Pong by the probe deadline (after_ms=10000)"),
    ])
    act = """\
10:00:05.000 B0 start baseline: iPhone app open on screen
10:00:30.000 B0 trigger after 60 s silence rc=0
10:00:45.000 B0 owner: Did a 'Test event' notification show on the iPhone within 15 s? -> y
10:00:48.000 B0 end
10:00:49.000 B1 start iPhone app in the background, screen on
10:01:10.000 B1 trigger after 60 s silence rc=0
10:01:25.000 B1 owner: Did a 'Test event' notification show on the iPhone within 15 s? -> y
10:02:00.000 B1 end
10:05:00.000 B2 start iPhone locked
10:06:25.000 B2 trigger after 60 s silence rc=0
10:06:40.000 B2 owner: Did a 'Test event' notification show on the iPhone within 15 s? -> n
10:07:00.000 B2 end
10:09:00.000 B3 start gateway carried out of range, then back
10:11:10.000 B3 trigger after 60 s silence rc=0
10:11:25.000 B3 owner: Did a 'Test event' notification show on the iPhone within 15 s? -> n
10:13:00.000 B3 end
10:20:00.000 B10 start gateway restart
10:20:00.100 B10 gateway adb reboot
10:20:35.000 B10 gateway sys.boot_completed=1 gateway_clock=10:20:30
10:22:10.000 B10 trigger after 60 s silence rc=0
10:22:25.000 B10 owner: Did a 'Test event' notification show on the iPhone within 15 s? -> y
10:23:00.000 B10 end
"""
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, ios, gw, act)
    s = {x["state"]: x for x in r["states"]}
    assert list(s) == ["B0", "B1", "B2", "B3", "B10"], list(s)
    assert [x["key"] for x in r["states"]] == list(s), r["states"]
    assert r["baseline_delay_ms"] == 50 and "two device clocks" in r["clock_basis"], r["baseline_delay_ms"]
    e0 = s["B0"]["events"][0]
    assert e0["app"] == "front" and e0["delay_raw_ms"] == 50 and e0["delay_baseline_corrected_ms"] == 0, e0
    assert e0["sent"] and e0["gateway_ack"] is None, e0  # an old "SYNTH sent" line still counts as the send
    e1 = s["B1"]["events"][0]
    assert e1["sent"] and e1["received"] and e1["app"] == "background" and e1["notification"] == "posted", e1
    assert e1["gateway_ack"] == "acked after 120 ms", e1
    assert e1["delay_raw_ms"] == 100 and e1["delay_baseline_corrected_ms"] == 50 and e1["owner_saw_notification"] == "y", e1
    e2 = s["B2"]["events"][0]
    assert e2["app"] == "locked-protected-data" and e2["notification"] == "not posted: authorization=denied", e2
    assert e2["delay_raw_ms"] == 200 and e2["delay_baseline_corrected_ms"] == 150, e2
    e3 = s["B3"]["events"][0]
    assert not e3["sent"] and not e3["received"], e3
    assert s["B3"]["gateway"]["synthetic_refusals"] == ["SYNTH refused: no authenticated READY session"]
    assert s["B3"]["gateway"]["probe_misses"] == 1 and s["B3"]["gateway"]["central"] == ["disconnected"]
    assert s["B3"]["iphone"]["new_sessions_epochs"] == [2] and s["B3"]["iphone"]["handshakes"] == ["RECONNECT"]
    g = s["B10"]["gateway_restart"]
    assert g["after_boot_start_gateway_clock"] is not None and g["ready_before_first_trigger"] is True, g
    assert g["boot_completed_to_ready_s"] == 30.6, g
    assert s["B10"]["events"][0]["received"], s["B10"]["events"]
    assert s["B10"]["events"][0]["gateway_ack"] == "not acknowledged: no Pong by the probe deadline, after 10000 ms", s["B10"]["events"]
    # "start: after boot skipped: …" starts nothing: B10 measures from the line that starts the session service only.
    boot_line = G.format("10:20:40.000", "start: after boot, pairing stored and Bluetooth permissions granted: "
                                         "starting the LK1 session service")
    skipped = G.format("10:20:38.000", "start: after boot skipped: Bluetooth permissions not granted")
    for variant, want in ((gw.replace(boot_line, skipped + "\n" + boot_line), g["after_boot_start_gateway_clock"]),
                          (gw.replace(boot_line, skipped), None)):
        with tempfile.TemporaryDirectory() as d:
            rb = _write(d, ios, variant, act)
        gb = {x["state"]: x for x in rb["states"]}["B10"]["gateway_restart"]
        assert gb["after_boot_start_gateway_clock"] == want, (gb, want)
    assert s["B3"]["events"][0]["gateway_ack"] is None, s["B3"]["events"]
    # Older logs: no restore, setup or capture lines, so none of the newer sections says anything.
    assert all(x["after_restore_event"] is None and x["during_setup"] is None and x["capture_notes"] == []
               for x in r["states"]), r["states"]
    assert set(r["checks"]) == {"no_unauthenticated_session", "events_only_over_authenticated_sessions",
                                "no_event_received_twice"}, r["checks"]
    assert all(r["checks"].values()), r["checks"]
    # The same gw_session_ms twice in one iPhone session is a duplicate (seq is always 1, so seq cannot tell).
    dup_ios = ios + I.format("10:22:11.000", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=locked-protected-data gw_session_ms=70000") + "\n"
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, dup_ios, gw, act)
    assert not r["checks"]["no_event_received_twice"], r["checks"]
    # The same gw_session_ms in a new session (B10's 70000 vs none before) is not a duplicate: checked above.
    # A READY that comes only after the trigger reached the gateway fails the B10 ordering.
    late_gw = gw.replace("10:21:00.600 I/SCLinkTest( 900): LK1 READY", "10:22:10.200 I/SCLinkTest( 900): LK1 READY")
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, ios, late_gw, act)
    assert {x["state"]: x for x in r["states"]}["B10"]["gateway_restart"]["ready_before_first_trigger"] is False
    # An event over an unauthenticated session, and an unauthenticated READY, fail the checks.
    bad_ios = (ios.replace("authenticated=true app=background", "authenticated=false app=background")
               .replace("B authenticated session=2", "B UNAUTHENTICATED session=2"))
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, bad_ios, gw, act)
    assert not r["checks"]["events_only_over_authenticated_sessions"]
    assert not r["checks"]["no_unauthenticated_session"]
    # The other reasons: the first form of the missed-Pong line (wait not known) and a session that ended, as logged.
    for logged, reported in [("no Pong within 10000 ms", "no Pong by the probe deadline (wait not logged)"),
                             ("session ended before the Pong", "session ended before the Pong")]:
        other_gw = gw.replace("no Pong by the probe deadline (after_ms=10000)", logged)
        with tempfile.TemporaryDirectory() as d:
            r = _write(d, ios, other_gw, act)
        b10 = {x["state"]: x for x in r["states"]}["B10"]["events"][0]
        assert b10["gateway_ack"] == f"not acknowledged: {reported}", b10
    # Without a baseline the corrected delays are null, the raw ones stay.
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, ios, gw, act.replace(" B0 ", " B9 "))
    assert r["baseline_delay_ms"] is None
    assert all(e.get("delay_baseline_corrected_ms") is None for x in r["states"] for e in x["events"] if e.get("received"))


def _self_test_20261205_like():
    """A log set shaped like device run 20261205-125741: one state per run invocation, coordinator triggers and notes in
    the action log, answers the report cannot pair, B10 before B9, the iPhone's start line lost in a relay gap. Older
    format throughout: it must read as before (no restore or setup sections, three checks)."""
    act = """\
13:00:30.733 background run start silences=[60 300] states=[B0 B1 B2]
13:00:40.308 B0 start baseline: iPhone app open on screen
13:00:40.367 B0 waiting 60 s of silence
13:01:40.628 B0 trigger after 60 s silence rc=0
13:02:18.569 B0 owner: Did a 'Test event' notification show on the iPhone within 15 s? -> y
13:02:18.628 B0 waiting 300 s of silence
13:07:18.857 B0 trigger after 300 s silence rc=0
13:07:41.305 B0 owner: Did a 'Test event' notification show on the iPhone within 15 s? -> y
13:07:52.551 B0 end
13:24:32.022 background run end
13:24:38.898 background run start silences=[60] states=[B3]
13:27:36.850 B3 start gateway carried out of range, then back
13:27:36.910 B3 waiting 60 s of silence
13:28:37.003 B3 trigger after 60 s silence rc=1
13:33:43.287 B3 owner: Did a 'Test event' notification show on the iPhone within 15 s? -> n
13:36:35.619 B3 trigger after 0 s silence rc=0 (coordinator, after the gateway came back and adb was reconnected)
13:37:18.945 B3 trigger after 0 s silence rc=0 (coordinator, second trigger after the return: the first one was followed by a link drop)
13:38:26.152 B3 owner: Did a 'Test event' notification show on the iPhone within 15 s? -> y (asked by the coordinator for the second trigger after the return)
13:38:26.910 B3 end
13:38:26.969 background run end
13:38:39.464 background run start silences=[60] states=[B4]
13:39:53.603 B4 start gateway Bluetooth off, then on (its quick settings)
13:39:53.666 B4 waiting 60 s of silence
13:40:53.893 B4 trigger after 60 s silence rc=0
13:42:49.228 B4 owner: Did a 'Test event' notification show on the iPhone within 15 s? -> n
13:47:33.409 B4 trigger after 39 s silence rc=0 (manual, after the gateway session was restarted by hand)
13:50:22.046 B4 owner answer for the 13:47:33 manual trigger: 'Test event' notification shown on the locked iPhone -> y (owner: it came as soon as it was sent)
13:50:22.825 B4 end
13:50:22.866 background run end
14:34:27.211 background run start silences=[60] states=[B10]
14:34:38.615 B10 start gateway restart
14:34:38.656 B10 gateway adb reboot
14:35:22.214 B10 gateway sys.boot_completed=1 gateway_clock=14:35:22
14:39:58.453 B10 owner: gateway unlocked once after boot gateway_clock=14:39:58
14:39:58.492 B10 waiting 60 s of silence
14:40:58.722 B10 trigger after 60 s silence rc=0
14:42:31.688 B10 owner: Did a 'Test event' notification show on the iPhone within 15 s? -> y
14:42:46.180 B10 end
14:42:46.221 background run end
14:42:47.989 background run start silences=[60] states=[B9]
14:44:24.966 B9 start iPhone restart
14:44:25.003 B9 waiting 60 s of silence
14:45:25.221 B9 trigger after 60 s silence rc=0
14:46:00.102 B9 owner: Did a 'Test event' notification show on the iPhone within 15 s? -> n
14:47:28.455 B9 trigger after 50 s silence rc=0 (manual, after the owner opened the app from the home screen)
14:47:38.144 B9 end
14:47:38.188 background run end
"""
    ios = _lines(I, [
        ("13:00:00.000", "LK1 READY v1.1 send_limit=66560 B authenticated session=1"),
        ("13:01:40.700", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=front gw_session_ms=60000"),
        ("13:01:40.710", "LK1 SYNTH notification posted seq=1 ok=true"),
        ("13:07:18.950", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=front gw_session_ms=360000"),
        ("13:07:18.960", "LK1 SYNTH notification posted seq=1 ok=true"),
        ("13:35:20.000", "LK1 READY v1.1 send_limit=66560 B authenticated session=2"),
        ("13:36:35.745", "LK1 BLE FAILED (gateway service invalidated)"),
        ("13:36:38.830", "LK1 READY v1.1 send_limit=66560 B authenticated session=3"),
        ("13:37:19.024", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=locked-protected-data gw_session_ms=40000"),
        ("13:37:19.030", "LK1 SYNTH notification posted seq=1 ok=true"),
        ("13:39:36.000", "LK1 BLE DISCONNECTED"),
        ("13:46:54.300", "LK1 READY v1.1 send_limit=66560 B authenticated session=4"),
        ("13:47:33.550", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=locked-protected-data gw_session_ms=39352"),
        ("13:47:33.560", "LK1 SYNTH notification posted seq=1 ok=true"),
        ("14:40:14.700", "LK1 READY v1.1 send_limit=66560 B authenticated session=5"),
        ("14:40:58.790", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=locked-protected-data gw_session_ms=51000"),
        ("14:40:58.800", "LK1 SYNTH notification posted seq=1 ok=true"),
        # B9 as logged (evidence/EV-B04-BG-1/ios-bg.txt): no "LK1 app front" line when the owner opened the app, only
        # DIAG1's app-active line; the receipt says locked-protected-data.
        ("14:45:57.736", "LK1 BLE CONNECTING (RSSI -66 dBm)"),
        ("14:45:57.738", "LK1 DISCOVERING -> CONNECTING on peerFound"),
        ("14:45:57.739", "LK1 state CONNECTING"),
        ("14:46:17.413", "LK1 CONNECTING -> RECONNECTING on timeout"),
        ("14:46:17.538", "LK1 state RECONNECTING"),
        ("14:46:35.722", "LK1 BLE CONNECTING (RSSI -67 dBm)"),
        ("14:46:35.985", "DIAG1 facts ios=27.2 bt_auth=allowedAlways bt_power=notObserved simulator=false trigger=app-active"),
        ("14:46:37.144", "LK1 BLE SUBSCRIBING"),
        ("14:46:37.413", "LK1 RECONNECTING -> AUTHENTICATING on reconnectSucceeded"),
        ("14:46:37.417", "LK1 Noise RECONNECT as initiator"),
        ("14:46:37.834", "LK1 NEGOTIATING -> READY on negotiated"),
        ("14:46:37.835", "LK1 READY v1.1 send_limit=66560 B authenticated session=1 after 139762 ms"),
        ("14:47:28.525", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=locked-protected-data gw_session_ms=50906"),
        ("14:47:28.564", "LK1 SYNTH notification posted seq=1 ok=true"),
    ])
    gw = _lines(G, [
        ("13:01:40.668", "SYNTH sent seq=1 t=1 session_ms=60000"),
        ("13:07:18.918", "SYNTH sent seq=1 t=2 session_ms=360000"),
        ("13:36:35.699", "SYNTH sent seq=1 t=3 session_ms=75000"),
        ("13:36:35.783", "central disconnected"),
        ("13:37:19.000", "SYNTH sent seq=1 t=4 session_ms=40000"),
        ("13:40:53.966", "error: notifyCharacteristicChanged returned 28"),
        ("13:40:53.981", "SYNTH sent seq=1 t=9820893 session_ms=255336"),
        ("13:46:47.989", "stopped"),
        ("13:46:50.720", "start: GATT server, LK1 session, Noise handshake (stored gateway key, pairing PAIRED)"),
        ("13:46:50.779", "advertising service"),
        ("13:46:52.887", "central connected (connection 1)"),
        ("13:46:54.238", "LK1 READY v1.1 send_limit=66560 B authenticated session=1"),
        ("13:47:33.503", "SYNTH sent seq=1 t=10220416 session_ms=39352"),
        ("14:40:07.512", "start: after boot, pairing stored and Bluetooth permissions granted: starting the LK1 session service"),
        ("14:40:14.655", "LK1 READY v1.1 send_limit=66560 B authenticated session=1"),
        ("14:40:58.796", "SYNTH sent seq=1 t=5 session_ms=51000"),
        ("14:45:25.294", "SYNTH refused: no authenticated READY session"),
        ("14:46:35.980", "central connected (connection 2)"),
        ("14:46:37.779", "LK1 READY v1.1 send_limit=66560 B authenticated session=2"),
        ("14:47:28.529", "SYNTH sent seq=1 t=757558 session_ms=50906"),
    ])
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, ios, gw, act)
    assert [x["key"] for x in r["states"]] == ["B0", "B3", "B4", "B10", "B9"], [x["key"] for x in r["states"]]
    s = {x["key"]: x for x in r["states"]}
    assert set(r["checks"]) == {"no_unauthenticated_session", "events_only_over_authenticated_sessions",
                                "no_event_received_twice"} and all(r["checks"].values()), r["checks"]
    assert r["baseline_delay_ms"] == 32.0, r["baseline_delay_ms"]
    # B3: the automatic trigger could not reach the gateway; the coordinator's two triggers stay silence-type events
    # (as before): the first was lost in the link drop, the second received; the coordinator's answer pairs by order.
    b3 = s["B3"]["events"]
    assert [(e["silence_s"], e["sent"], e["received"]) for e in b3] == [(60, False, False), (0, True, False), (0, True, True)], b3
    assert [e["owner_saw_notification"] for e in b3] == ["n", None, None], b3  # the coordinator's answer line has words after it
    assert s["B3"]["after_restore_event"] is None and s["B3"]["during_setup"] is None
    # B4: the old build logged none of the adapter lines; the Stop/Start by hand shows in the sequence; the manual
    # answer line is not one the report pairs (owner_saw null, as before).
    b4 = s["B4"]
    assert [(e["sent"], e["received"], e["owner_saw_notification"]) for e in b4["events"]] == [(True, False, "n"), (True, True, None)], b4["events"]
    a = b4["gateway_adapter"]
    assert a["closed_central"] == [] and a["opened_again_attempts"] == [] and a["advertising_after_adapter_on"] is None, a
    assert a["sequence"] == ["13:46:47.989 stopped", "13:46:50.720 start (LK1 session)", "13:46:50.779 advertising",
                             "13:46:52.887 central connected", "13:46:54.238 READY"], a
    assert a["adapter_on_to_advertising_s"] is None and a["ready_before_restore_trigger"] is None, a  # older log
    assert "stop_while_off" not in b4 and set(r["checks"]) == {"no_unauthenticated_session",
                                                              "events_only_over_authenticated_sessions",
                                                              "no_event_received_twice"}
    g = s["B10"]["gateway_restart"]
    assert g["ready_before_first_trigger"] is True and g["boot_completed_to_ready_s"] == 292.7, g
    # B9 of the older format: no owner steps, no process start line (relay gap); the READY after the person opened the
    # app is found from the state's start. The app was in front by DIAG1's app-active line (no "LK1 app front" line),
    # and both the READY and the first event came after the RESTORE prompt (older log: right after the last answer,
    # 14:46:00.102): the owner opened the app, iOS did not deliver after the restart (F5): the pass signal is false.
    # The event's own place says locked-protected-data (the owner locked it again); before_restore_step tells it apart.
    b9 = s["B9"]["iphone_restart"]
    assert b9["lock_screen_after_boot"] is None and b9["first_unlock"] is None and b9["first_process_start"] is None, b9
    assert b9["restore_step_shown"] == "14:46:00.102" and b9["restore_step_basis"].startswith("the last silence answer"), b9
    fr = b9["first_authenticated_ready"]
    assert fr["at"] == "14:46:37.835" and fr["app"] == "front" and fr["after_first_unlock_s"] is None, fr
    assert fr["after_restore_step_s"] == 37.7, fr
    assert b9["first_event_received"]["at"] == "14:47:28.525", b9
    assert b9["first_event_received"]["app"] == "locked-protected-data", b9
    assert b9["ready_before_restore_step"] is False and b9["first_event_before_restore_step"] is False, b9
    assert r["iphone_restart_pass"]["occurrences"] == {"B9": False}, r.get("iphone_restart_pass")
    assert "READY" in r["iphone_restart_pass"]["criterion"] and "iphone_restart_pass" not in r["checks"], r
    # F5 as corrected in review: the background connect issued at 14:45:57.736 stayed pending without a link up; the
    # next connect line came 38.0 s later (most likely issued after the owner opened the app; an inference, the capture
    # has no line for the back-off's scan, so the first may have been replaced at about 20 s); that one was up 1.4 s
    # later (SUBSCRIBING: its DISCOVERING_GATT line is not in the log). The old build logged no FOUND and no refresh.
    assert b9["first_found"] is None and b9["refreshes"] == [], b9
    assert [(c["at"], c["start_delay_ms"], c["outcome"], c["outcome_after_s"], c["after_restore_step_s"])
            for c in b9["connects"]] == [("14:45:57.736", None, "replaced", 38.0, -2.4),
                                         ("14:46:35.722", None, "link up", 1.4, 35.6)], b9["connects"]
    assert b9["first_link_up"] == {"at": "14:46:37.144", "line": "SUBSCRIBING", "after_lock_screen_s": None,
                                   "after_first_unlock_s": None, "after_restore_step_s": 37.0}, b9
    # The CONNECTING timeout, 20.4 s before the READY, before any link up: it fired late and ended nothing (the
    # connect stayed pending); a diagnostic, not the criterion.
    assert b9["connect_timeouts"] == [{"at": "14:46:17.413", "transition": "CONNECTING -> RECONNECTING on timeout",
                                       "after_lock_screen_s": None, "after_first_unlock_s": None,
                                       "after_restore_step_s": 17.3, "after_first_authenticated_ready_s": -20.4,
                                       "link_up_before_it": False}], b9
    assert "CONNECTING -> RECONNECTING on timeout" in s["B9"]["iphone"]["transitions"], s["B9"]["iphone"]
    assert s["B9"]["iphone"]["down_states"] == ["RECONNECTING"], s["B9"]["iphone"]
    assert [(e["sent"], e["received"]) for e in s["B9"]["events"]] == [(False, False), (True, True)], s["B9"]["events"]


def _self_test_new_format():
    """Runs from this version on: setup lines, the trigger after the restore, the B4 variants, timed B9 (twice) and
    B13, a restore skipped, a run with --no-restore-trigger, and the capture's notes."""
    act = f"""\
11:00:00.000 background run start silences=[60] states=[B0 B1 B2 B4 B11 B12 B9 B9 B13] restore_trigger=on
11:00:01.000 B0 setup baseline: iPhone app open on screen
11:00:05.000 B0 start baseline: iPhone app open on screen
11:00:05.050 B0 waiting 60 s of silence
11:01:05.000 B0 trigger after 60 s silence rc=0
11:01:20.000 B0 owner: {ASK} -> y
11:01:20.500 B0 restore step shown
11:01:30.000 B0 restore done
11:01:30.100 B0 trigger after restore rc=0
11:01:45.000 B0 owner (after restore): {ASK} -> y
11:01:46.000 B0 end
11:01:47.000 B1 setup iPhone app in the background, screen on
11:01:48.000 B1 skipped by the owner
11:01:50.000 B1 setup iPhone app in the background, screen on
11:01:52.000 B1 start iPhone app in the background, screen on
11:02:52.000 B1 trigger after 60 s silence rc=0
11:03:07.000 B1 owner: {ASK} -> y
11:03:07.500 B1 restore step shown
11:03:10.000 B1 restore done
11:03:11.000 B1 end
11:03:12.000 B2 setup iPhone locked
11:03:20.000 B2 start iPhone locked
11:04:20.000 B2 trigger after 60 s silence rc=0
11:04:35.000 B2 owner: {ASK} -> y
11:04:35.500 B2 restore step shown
11:04:40.000 B2 restore skipped by the owner
11:04:41.000 B2 end
11:05:00.000 B4 setup gateway Bluetooth off, then on (its quick settings)
11:05:20.000 B4 start gateway Bluetooth off, then on (its quick settings)
11:05:20.050 B4 waiting 60 s of silence
11:06:20.000 B4 trigger after 60 s silence rc=0
11:06:35.000 B4 owner: {ASK} -> n
11:06:35.500 B4 restore step shown
11:07:50.000 B4 restore done
11:07:50.100 B4 trigger after restore rc=0
11:08:05.000 B4 owner (after restore): {ASK} -> y
11:08:06.000 B4 end
11:09:00.000 B11 setup gateway Bluetooth off, then on, with no iPhone connected
11:09:50.000 B11 start gateway Bluetooth off, then on, with no iPhone connected
11:09:50.050 B11 waiting 60 s of silence
11:10:50.000 B11 trigger after 60 s silence rc=0
11:11:05.000 B11 owner: {ASK} -> n
11:11:05.500 B11 restore step shown
11:11:30.000 B11 restore done
11:11:30.100 B11 trigger after restore rc=0
11:11:45.000 B11 owner (after restore): {ASK} -> n
11:11:46.000 B11 end
11:12:00.000 B12 setup gateway Stop pressed while its Bluetooth is off, Bluetooth on, then Start
11:12:40.000 B12 start gateway Stop pressed while its Bluetooth is off, Bluetooth on, then Start
11:12:40.050 B12 waiting 60 s of silence
11:13:40.000 B12 trigger after 60 s silence rc=0
11:13:55.000 B12 owner: {ASK} -> n
11:13:55.500 B12 restore step shown
11:15:10.000 B12 restore done
11:15:10.100 B12 trigger after restore rc=0
11:15:25.000 B12 owner (after restore): {ASK} -> y
11:15:26.000 B12 end
11:16:00.000 B9 setup iPhone restart
11:17:30.000 B9 start iPhone restart
11:17:30.010 B9 iPhone lock screen after boot (owner)
11:17:30.020 B9 waiting 120 s before the first unlock
11:19:30.110 B9 iPhone first unlock (owner)
11:19:30.150 B9 waiting 60 s of silence
11:20:30.200 B9 trigger after 60 s silence rc=0
11:20:45.000 B9 owner: {ASK} -> y
11:20:45.500 B9 restore step shown
11:21:00.000 B9 restore done
11:21:00.100 B9 trigger after restore rc=0
11:21:15.000 B9 owner (after restore): {ASK} -> y
11:21:16.000 B9 end
11:22:00.000 B9 setup iPhone restart
11:23:00.000 B9 start iPhone restart
11:23:00.010 B9 iPhone lock screen after boot (owner)
11:23:00.020 B9 waiting 120 s before the first unlock
11:25:00.000 B9 iPhone first unlock (owner)
11:25:00.050 B9 waiting 60 s of silence
11:26:00.000 B9 trigger after 60 s silence rc=0
11:26:15.000 B9 owner: {ASK} -> n
11:26:15.500 B9 restore step shown
11:26:40.000 B9 restore done
11:26:40.100 B9 trigger after restore rc=0
11:26:55.000 B9 owner (after restore): {ASK} -> y
11:26:56.000 B9 end
11:30:00.000 B13 setup iPhone restart with the gateway out of range; gateway back after the first unlock
11:31:00.000 B13 start iPhone restart with the gateway out of range; gateway back after the first unlock
11:31:00.010 B13 iPhone lock screen after boot (owner)
11:31:00.020 B13 waiting 120 s before the first unlock
11:33:00.000 B13 iPhone first unlock (owner)
11:33:30.000 B13 gateway back next to the iPhone (owner)
11:33:30.050 B13 waiting 60 s of silence
11:34:30.000 B13 trigger after 60 s silence rc=0
11:34:45.000 B13 owner: {ASK} -> y
11:34:45.500 B13 restore step shown
11:35:00.000 B13 restore done
11:35:00.100 B13 trigger after restore rc=0
11:35:15.000 B13 owner (after restore): {ASK} -> y
11:35:16.000 B13 end
11:35:17.000 background run end
"""
    R = "LK1 READY v1.1 send_limit=66560 B authenticated session={}"
    ios = _lines(I, [
        ("10:59:00.000", R.format(1)),
        ("11:01:05.140", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=front gw_session_ms=60000"),
        ("11:01:05.150", "LK1 SYNTH notification posted seq=1 ok=true"),
        ("11:01:30.260", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=front gw_session_ms=85000"),
        ("11:01:30.270", "LK1 SYNTH notification posted seq=1 ok=true"),
        ("11:02:52.200", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=background gw_session_ms=167000"),
        ("11:04:20.200", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=locked-protected-data gw_session_ms=255000"),
        # B4: the drop during the setup, the reconnect after ON, the event after the restore.
        ("11:05:10.100", "LK1 BLE DISCONNECTED"),
        ("11:07:22.000", "LK1 Noise RECONNECT as initiator"),
        ("11:07:22.500", R.format(2)),
        ("11:07:50.300", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=locked-protected-data gw_session_ms=28000"),
        ("11:07:50.310", "LK1 SYNTH notification posted seq=1 ok=true"),
        # B11: the iPhone's Stop and Start; the event after the restore is lost (sent, never received).
        ("11:09:05.000", "LK1 stopped"),
        ("11:11:20.000", "LK1 start: session with the Noise handshake (stored companion key, pairing PAIRED)"),
        ("11:11:22.050", R.format(3)),
        # B12: READY only after the gateway's Start; the event after the restore arrives.
        ("11:14:13.080", R.format(4)),
        ("11:15:10.260", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=front gw_session_ms=57000"),
        ("11:15:10.270", "LK1 SYNTH notification posted seq=1 ok=true"),
        # B9 #1: relaunched in the background after the first unlock; READY and the first event before the restore.
        ("11:19:31.000", "LK1 process start: app=background protected_data=yes"),
        ("11:19:42.000", R.format(1)),
        ("11:20:30.350", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=locked-protected-data gw_session_ms=48000"),
        ("11:20:30.360", "LK1 SYNTH notification posted seq=1 ok=true"),
        ("11:20:58.000", "LK1 app front state=READY"),
        ("11:21:00.250", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=front gw_session_ms=78000"),
        # B9 #2: no start line (relay gap), a CONNECTING timeout with no connect line before it (an older build's
        # connect deadline), no READY until the person opened the app.
        ("11:25:30.000", "LK1 CONNECTING -> RECONNECTING on timeout"),
        ("11:26:30.000", "LK1 app front state=RECONNECTING"),
        ("11:26:32.000", R.format(1)),
        ("11:26:40.260", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=front gw_session_ms=8000"),
        # B13: relaunched with no gateway in range; READY 10 s after it is back.
        ("11:33:01.000", "LK1 process start: app=background protected_data=yes"),
        ("11:33:40.000", R.format(1)),
        ("11:34:30.300", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=locked-protected-data gw_session_ms=50000"),
        ("11:35:00.300", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=locked-protected-data gw_session_ms=80000"),
    ])
    gw = _lines(G, [
        ("10:59:00.100", R.format(1)),
        ("11:01:05.100", "SYNTH queued seq=1 t=1 session_ms=60000"),
        ("11:01:30.200", "SYNTH queued seq=1 t=2 session_ms=85000"),
        ("11:02:52.100", "SYNTH queued seq=1 t=3 session_ms=167000"),
        ("11:04:20.100", "SYNTH queued seq=1 t=4 session_ms=255000"),
        # B4
        ("11:05:10.000", "adapter off: link lost, GATT server closed (central=yes)"),
        ("11:05:10.010", "central disconnected"),
        ("11:06:20.080", "SYNTH refused: no authenticated READY session"),
        ("11:07:19.000", "adapter on: GATT server opened again"),
        ("11:07:19.500", "advertising service"),
        ("11:07:21.000", "central connected (connection 1)"),
        ("11:07:22.400", R.format(2)),
        ("11:07:50.200", "SYNTH queued seq=1 t=5 session_ms=28000"),
        ("11:07:50.400", "SYNTH acked seq=1 after_ms=200"),
        # B11
        ("11:09:06.000", "central disconnected"),
        ("11:09:06.100", "advertising service"),
        ("11:09:30.000", "adapter off: link lost, GATT server closed (central=no)"),
        ("11:10:50.050", "SYNTH refused: no authenticated READY session"),
        # ON at the RESTORE step (off through the silence, as in B4), advertising before the iPhone's Start.
        ("11:10:58.000", "adapter on: GATT server not opened (addService refused; attempt 1 of 4), next attempt in 1000 ms"),
        ("11:10:59.000", "adapter on: GATT server opened again (attempt 2 of 4)"),
        ("11:10:59.300", "advertising service"),
        ("11:11:21.000", "central connected (connection 1)"),
        ("11:11:22.000", R.format(3)),
        ("11:11:30.200", "SYNTH queued seq=1 t=6 session_ms=8000"),
        ("11:11:40.200", "SYNTH not acknowledged seq=1: no Pong by the probe deadline (after_ms=10000)"),
        # B12
        ("11:12:10.000", "adapter off: link lost, GATT server closed (central=yes)"),
        ("11:12:10.010", "central disconnected"),
        ("11:12:20.000", "stopped"),
        ("11:13:40.050", "SYNTH refused: no LK1 session running"),
        ("11:14:10.000", "start: GATT server, LK1 session, Noise handshake (stored gateway key, pairing PAIRED)"),
        ("11:14:10.050", "advertising service"),
        ("11:14:12.000", "central connected (connection 1)"),
        ("11:14:13.000", R.format(1)),
        ("11:15:10.200", "SYNTH queued seq=1 t=7 session_ms=57000"),
        # B9 #1
        ("11:19:41.900", R.format(2)),
        ("11:20:30.300", "SYNTH queued seq=1 t=8 session_ms=48000"),
        ("11:21:00.200", "SYNTH queued seq=1 t=9 session_ms=78000"),
        # B9 #2
        ("11:26:00.050", "SYNTH refused: no authenticated READY session"),
        ("11:26:31.900", R.format(3)),
        ("11:26:40.200", "SYNTH queued seq=1 t=10 session_ms=8000"),
        # B13: the iPhone connects while the owner is still on the way back (2 s before the Enter).
        ("11:33:28.000", "central connected (connection 1)"),
        ("11:33:39.900", R.format(4)),
        ("11:34:30.250", "SYNTH queued seq=1 t=11 session_ms=50000"),
        ("11:35:00.250", "SYNTH queued seq=1 t=12 session_ms=80000"),
    ])
    status = """\
Dec  5 11:30:20 capture: android: gateway not on adb (rebooting, unplugged or not yet connected), no logcat until it is back
Dec  5 11:30:40 capture: iPhone relay ended (iPhone off, restarting or unplugged, or the relay quit); starting it again every 2 s until the iPhone answers
Dec  5 11:31:20 capture: iPhone relay back after 40 s (lines of that gap are not recoverable)
Dec  5 11:33:35 capture: android: gateway rebooted or offline, logcat restarted (back on adb: lines since the last captured one)
"""
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, ios, gw, act, status)
    keys = [x["key"] for x in r["states"]]
    assert keys == ["B0", "B1", "B2", "B4", "B11", "B12", "B9", "B9#2", "B13"], keys
    s = {x["key"]: x for x in r["states"]}
    assert all(r["checks"].values()) and r["checks"].get("stopped_gateway_stays_down") is True, r["checks"]
    # The baseline takes B0's after-restore event too (same place: the app on screen): median of 40 and 60 ms.
    assert r["baseline_delay_ms"] == 50, r["baseline_delay_ms"]
    a0 = s["B0"]["after_restore_event"]
    assert a0["restore"] == "done" and a0["triggered"] and a0["trigger_rc"] == 0 and a0["received"], a0
    assert a0["delay_raw_ms"] == 60 and a0["delay_baseline_corrected_ms"] == 10 and a0["owner_saw_notification"] == "y", a0
    assert s["B0"]["events"][0]["owner_saw_notification"] == "y" and len(s["B0"]["events"]) == 1, s["B0"]["events"]
    # A skipped setup does not count as this occurrence's setup; --no-restore-trigger and a skipped restore.
    assert s["B1"]["during_setup"]["seconds"] == 2.0, s["B1"]["during_setup"]
    assert s["B1"]["after_restore_event"] == {"restore": "done", "triggered": False}, s["B1"]["after_restore_event"]
    assert s["B2"]["after_restore_event"] == {"restore": "skipped by the owner", "triggered": False}
    # B4: the drop happened during the setup; refused while off; reopened, advertised, reconnected; delivered after.
    b4 = s["B4"]
    assert b4["during_setup"]["iphone_ble"] == ["DISCONNECTED"] and b4["during_setup"]["gateway_central"] == ["disconnected"], b4
    assert not b4["events"][0]["sent"] and b4["events"][0]["owner_saw_notification"] == "n", b4["events"]
    a = b4["gateway_adapter"]
    assert a["closed_central"] == ["yes"] and a["opened_again_attempts"] == [1] and a["advertising_after_adapter_on"], a
    assert a["sequence"] == ["11:05:10.000 adapter off (central=yes)", "11:05:10.010 central disconnected",
                             "11:07:19.000 adapter on: opened again", "11:07:19.500 advertising",
                             "11:07:21.000 central connected", "11:07:22.400 READY"], a
    # The F1 recovery: advertising 0.5 s and READY 3.4 s after the reopen; READY before the restore trigger's line.
    assert a["adapter_on_to_advertising_s"] == 0.5 and a["adapter_on_to_first_ready_s"] == 3.4, a
    assert a["restore_trigger_gateway_clock"] == "11:07:50.200" and a["ready_before_restore_trigger"] is True, a
    e = b4["after_restore_event"]
    assert e["received"] and e["gateway_ack"] == "acked after 200 ms" and e["delay_raw_ms"] == 100, e
    assert e["delay_baseline_corrected_ms"] == 50 and e["notification"] == "posted" and e["owner_saw_notification"] == "y", e
    # B11: no central at off, one refused reopen then attempt 2, advertising with no central; the after-restore event
    # is missing (queued, never received): reported, not a failed check.
    a = s["B11"]["gateway_adapter"]
    assert a["closed_central"] == ["no"] and a["opened_again_attempts"] == [2], a
    assert a["not_opened"] == ["addService refused; attempt 1 of 4"] and not a["manual_recovery_needed"], a
    assert a["advertising_after_adapter_on"] is True and a["advertising_not_started"] == [], a
    assert a["adapter_on_to_advertising_s"] == 0.3 and a["adapter_on_to_first_ready_s"] == 23.0, a  # READY after Start
    assert a["ready_before_restore_trigger"] is True, a
    e = s["B11"]["after_restore_event"]
    assert e["triggered"] and e["sent"] and not e["received"] and e["owner_saw_notification"] == "n", e
    assert e["gateway_ack"] == "not acknowledged: no Pong by the probe deadline, after 10000 ms", e
    assert "delay_raw_ms" not in e and not s["B11"]["events"][0]["sent"], e
    # B12: stopped while off, nothing while stopped, READY only after Start; refused silence, delivered after restore.
    w = s["B12"]["stop_while_off"]
    assert w["stopped"] and w["bluetooth_off_before_stop"] and w["start_after_stop"] and w["while_stopped"] == [], w
    assert w["gateway_first_ready_after_start_s"] == 3.0 and w["iphone_first_ready_after_start_s"] == 3.1, w
    assert w["ready_only_after_start"] is True and w["iphone_ready_while_stopped"] == 0, w
    assert w["starts_after_stop"] == [{"at": "11:14:10.000", "kind": "LK1 session", "after_stop_s": 110.0}], w
    assert w["echo_start_after_stop"] is None and w["lk1_start_after_stop"] == {"at": "11:14:10.000",
                                                                                 "after_stop_s": 110.0}, w
    assert s["B12"]["gateway"]["synthetic_refusals"] == ["SYNTH refused: no LK1 session running"], s["B12"]["gateway"]
    assert not s["B12"]["events"][0]["sent"] and s["B12"]["after_restore_event"]["received"], s["B12"]
    assert s["B12"]["after_restore_event"]["app"] == "front", s["B12"]["after_restore_event"]
    a = s["B12"]["gateway_adapter"]  # no reopen while stopped; READY (after Start) before the restore trigger
    assert a["adapter_on_to_advertising_s"] is None and a["ready_before_restore_trigger"] is True, a
    # B9 #1: lock screen -> first unlock 120.1 s; process start, READY (background) and first event after them.
    b9 = s["B9"]["iphone_restart"]
    assert b9["lock_screen_after_boot"] == "11:17:30.010" and b9["lock_screen_to_first_unlock_s"] == 120.1, b9
    assert b9["first_process_start"] == {"at": "11:19:31.000", "app": "background", "protected_data": "yes",
                                         "after_lock_screen_s": 121.0, "after_first_unlock_s": 0.9,
                                         "after_restore_step_s": -74.5}, b9
    assert b9["first_authenticated_ready"] == {"at": "11:19:42.000", "session": 1, "app": "background", "two_sided": True,
                                               "after_lock_screen_s": 132.0, "after_first_unlock_s": 11.9,
                                               "after_restore_step_s": -63.5}, b9
    # READY and the first event before the owner was asked to open the app: iOS relaunched it, not the owner.
    assert b9["restore_step_shown"] == "11:20:45.500" and b9["restore_step_basis"] == "logged", b9
    assert b9["ready_before_restore_step"] is True and b9["first_event_before_restore_step"] is True, b9
    assert b9["first_event_received"]["after_first_unlock_s"] == 60.2, b9
    assert b9["first_event_received"]["app"] == "locked-protected-data", b9
    assert "gateway_back" not in b9, b9
    assert s["B9"]["events"][0]["received"] and s["B9"]["after_restore_event"]["app"] == "front"
    # B9 #2 is its own occurrence: no start line, READY only once the person opened the app.
    b9b = s["B9#2"]["iphone_restart"]
    assert b9b["first_process_start"] is None and b9b["first_authenticated_ready"]["app"] == "front", b9b
    assert b9b["first_authenticated_ready"]["after_first_unlock_s"] == 92.0, b9b
    assert b9b["first_authenticated_ready"]["after_restore_step_s"] == 16.5, b9b
    assert b9b["ready_before_restore_step"] is False and b9b["first_event_before_restore_step"] is False, b9b
    assert [(c["after_first_unlock_s"], c["after_first_authenticated_ready_s"], c["link_up_before_it"])
            for c in b9b["connect_timeouts"]] == [(30.0, -62.0, None)], b9b
    assert r["iphone_restart_pass"]["occurrences"] == {"B9": True, "B9#2": False, "B13": True}, r["iphone_restart_pass"]
    assert b9["connect_timeouts"] == [] and s["B13"]["iphone_restart"]["connect_timeouts"] == [], b9
    # The same without the app line (a capture gap or a build that logs none): the place is unknown, the order with
    # the RESTORE step still says the owner opened it.
    no_app = ios.replace(I.format("11:26:30.000", "LK1 app front state=RECONNECTING") + "\n", "")
    with tempfile.TemporaryDirectory() as d:
        r2 = _write(d, no_app, gw, act, status)
    b9c = {x["key"]: x for x in r2["states"]}["B9#2"]["iphone_restart"]
    assert b9c["first_authenticated_ready"]["app"] is None and b9c["ready_before_restore_step"] is False, b9c
    assert not s["B9#2"]["events"][0]["sent"] and s["B9#2"]["events"][0]["owner_saw_notification"] == "n"
    assert s["B9#2"]["after_restore_event"]["received"], s["B9#2"]["after_restore_event"]
    # B13: the gateway back after the first unlock; READY 10 s later in the background; the capture's notes.
    b13 = s["B13"]["iphone_restart"]
    assert b13["gateway_back"] == "11:33:30.000" and b13["ready_before_restore_step"] is True, b13
    assert b13["first_authenticated_ready"]["after_gateway_back_s"] == 10.0, b13
    assert b13["first_authenticated_ready"]["app"] == "background", b13
    assert b13["first_process_start"]["after_gateway_back_s"] == -29.0, b13
    assert b13["gateway_first_central"] == {"at": "11:33:28.000", "after_lock_screen_s": 148.0, "after_first_unlock_s": 28.0,
                                            "after_restore_step_s": -77.5, "after_gateway_back_s": -2.0,
                                            "iphone_ready_after_it_s": 12.0}, b13
    assert "its arrival" in b13["clock_basis"] and "gateway_first_central" not in b9 and "arrival" not in b9["clock_basis"]
    assert len(s["B13"]["capture_notes"]) == 4 and s["B13"]["capture_notes"][2].startswith("11:31:20.000 iPhone relay back"), s["B13"]
    assert all(x["capture_notes"] == [] for x in r["states"] if x["state"] != "B13")

    # The stopped gateway that comes back by itself before Start (it reopens, advertises, accepts the iPhone and
    # reaches READY): a failed check, and the occurrence shows what it did.
    wrong_gw = gw.replace(G.format("11:13:40.050", "SYNTH refused: no LK1 session running"), "\n".join([
        G.format("11:12:30.000", "adapter on: GATT server opened again"),
        G.format("11:12:30.400", "advertising service"),
        G.format("11:12:32.000", "central connected (connection 1)"),
        G.format("11:12:33.000", R.format(1)),
        G.format("11:13:40.050", "SYNTH queued seq=1 t=99 session_ms=67000")]))
    wrong_ios = ios.replace(I.format("11:14:13.080", R.format(4)),
                            I.format("11:12:33.100", R.format(4)) + "\n" + I.format("11:14:13.080", R.format(5)))
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, wrong_ios, wrong_gw, act, status)
    s = {x["key"]: x for x in r["states"]}
    assert r["checks"]["stopped_gateway_stays_down"] is False, r["checks"]
    w = s["B12"]["stop_while_off"]
    assert w["while_stopped"] == ["adapter on: opened again", "advertising", "central connected", "READY"], w
    assert w["ready_only_after_start"] is False and w["iphone_ready_while_stopped"] == 1, w
    assert s["B12"]["events"][0]["sent"], s["B12"]["events"]  # the silence event now found a session: reported
    # B12 without the gateway's "stopped" (the owner did not tap Stop): no check, the occurrence says so.
    no_stop_gw = gw.replace(G.format("11:12:20.000", "stopped") + "\n", "")
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, ios, no_stop_gw, act, status)
    assert "stopped_gateway_stays_down" not in r["checks"], r["checks"]
    assert {x["key"]: x for x in r["states"]}["B12"]["stop_while_off"]["stopped"] is False
    # The gateway that gave up at ON (four refused tries): the manual recovery is reported, no advertising.
    gave_up_gw = gw.replace("adapter on: GATT server opened again (attempt 2 of 4)",
                            "error: adapter on: GATT server not opened (openGattServer returned null; attempt 4 of 4): "
                            "Stop/Start is the manual recovery").replace(
        "11:10:59.300 I/SCLinkTest( 900): advertising service", "11:10:59.300 I/SCLinkTest( 900): advertising not started: Bluetooth is OFF")
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, ios, gave_up_gw, act, status)
    a = {x["key"]: x for x in r["states"]}["B11"]["gateway_adapter"]
    assert a["manual_recovery_needed"] and a["opened_again_attempts"] == [] and a["advertising_after_adapter_on"] is None, a
    assert a["not_opened"] == ["addService refused; attempt 1 of 4", "openGattServer returned null; attempt 4 of 4"], a
    assert a["advertising_not_started"] == ["Bluetooth is OFF"], a
    assert ("11:10:59.000 adapter on: not opened (openGattServer returned null; attempt 4 of 4), Stop/Start needed"
            in a["sequence"]), a
    assert a["adapter_on_to_advertising_s"] is None and a["adapter_on_to_first_ready_s"] is None, a
    # B4's gateway READY only after the restore trigger reached it: the trigger came before the recovery.
    late_gw = gw.replace(G.format("11:07:22.400", R.format(2)) + "\n", "").replace(
        G.format("11:07:50.400", "SYNTH acked seq=1 after_ms=200"),
        G.format("11:07:50.400", "SYNTH acked seq=1 after_ms=200") + "\n" + G.format("11:07:58.000", R.format(2)))
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, ios, late_gw, act, status)
    a = {x["key"]: x for x in r["states"]}["B4"]["gateway_adapter"]
    assert a["ready_before_restore_trigger"] is False and a["adapter_on_to_first_ready_s"] == 39.0, a
    # Start pressed with the adapter off: the gateway's error, counted.
    start_line = G.format("11:14:10.000", "start: GATT server")
    off_gw = gw.replace(start_line, G.format("11:14:05.000", "error: Bluetooth is off") + "\n" + start_line)
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, ios, off_gw, act, status)
    assert {x["key"]: x for x in r["states"]}["B12"]["gateway_adapter"]["start_refused_bluetooth_off"] == 1
    # The answer after the restore is never taken for a silence question, and the after-restore send is never taken
    # for a silence trigger whose own send is missing (B12's silence trigger was refused).
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, ios, gw, act.replace("11:13:55.000 B12 owner: ", "11:13:55.000 B12 note: "), status)
    b12 = {x["key"]: x for x in r["states"]}["B12"]
    assert b12["events"][0]["owner_saw_notification"] is None and not b12["events"][0]["sent"], b12["events"]
    assert b12["after_restore_event"]["owner_saw_notification"] == "y", b12["after_restore_event"]
    # An unauthenticated event after the restore fails the check like any other.
    bad_ios = ios.replace(
        "11:15:10.260 SimCompanion(SimCompanion)[101] <Notice>: LK1 SYNTH recv seq=1 state=READY authenticated=true",
        "11:15:10.260 SimCompanion(SimCompanion)[101] <Notice>: LK1 SYNTH recv seq=1 state=READY authenticated=false")
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, bad_ios, gw, act, status)
    assert not r["checks"]["events_only_over_authenticated_sessions"], r["checks"]
    # An unauthenticated line during a setup is not missed.
    bad_setup_gw = gw.replace("11:05:10.010 I/SCLinkTest( 900): central disconnected",
                              "11:05:10.010 I/SCLinkTest( 900): start: GATT server, unauthenticated LK1 session test")
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, ios, bad_setup_gw, act, status)
    assert not r["checks"]["no_unauthenticated_session"], r["checks"]


def _self_test_step_skipped():
    """An "s" at the FIRST UNLOCK or GATEWAY BACK step ends the state: nothing is taken as unlocked or back."""
    act = """\
12:00:00.000 B9 setup iPhone restart
12:01:00.000 B9 start iPhone restart
12:01:00.010 B9 iPhone lock screen after boot (owner)
12:01:00.020 B9 waiting 120 s before the first unlock
12:03:05.000 B9 first unlock skipped by the owner: state ended
12:03:05.010 B9 end
12:04:00.000 B13 setup iPhone restart with the gateway out of range; gateway back after the first unlock
12:05:00.000 B13 start iPhone restart with the gateway out of range; gateway back after the first unlock
12:05:00.010 B13 iPhone lock screen after boot (owner)
12:07:00.000 B13 iPhone first unlock (owner)
12:09:00.000 B13 gateway back skipped by the owner: state ended
12:09:00.010 B13 end
"""
    ios = _lines(I, [("12:07:01.000", "LK1 process start: app=background protected_data=yes")])
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, ios, "", act)
    s = {x["key"]: x for x in r["states"]}
    assert s["B9"]["ended_by_the_owner"] == "first unlock" and s["B9"]["events"] == [], s["B9"]
    b9 = s["B9"]["iphone_restart"]
    assert b9["first_unlock"] is None and b9["lock_screen_to_first_unlock_s"] is None, b9
    assert s["B13"]["ended_by_the_owner"] == "gateway back", s["B13"]
    b13 = s["B13"]["iphone_restart"]
    assert b13["first_unlock"] == "12:07:00.000" and b13["gateway_back"] is None, b13
    assert b13["gateway_first_central"] is None, b13
    assert b13["first_process_start"]["after_first_unlock_s"] == 1.0, b13
    # No RESTORE step shown: the pass signal is unknown (null), in the occurrence and in the summary.
    assert b9["ready_before_restore_step"] is None and b13["ready_before_restore_step"] is None, (b9, b13)
    assert r["iphone_restart_pass"]["occurrences"] == {"B9": None, "B13": None}, r["iphone_restart_pass"]
    assert b9["connects"] == [] and b9["first_link_up"] is None and b9["refreshes"] == [], b9


def _self_test_pending_work():
    """B9/B13 with the iPhone's pending-work lines (LINK.md 5.1): FOUND, connects with a start delay, refreshes (by the
    driver's timer and when the app comes to the front), link up; the pass signal true, false after the owner opened
    the app, and false with no READY at all; a GATT setup timeout after link up."""
    act = f"""\
12:00:00.000 B9 setup iPhone restart
12:01:00.000 B9 start iPhone restart
12:01:00.010 B9 iPhone lock screen after boot (owner)
12:01:00.020 B9 waiting 120 s before the first unlock
12:03:00.000 B9 iPhone first unlock (owner)
12:03:00.050 B9 waiting 60 s of silence
12:04:00.000 B9 trigger after 60 s silence rc=0
12:04:15.000 B9 owner: {ASK} -> y
12:04:15.500 B9 restore step shown
12:04:30.000 B9 restore done
12:04:31.000 B9 end
12:05:00.000 B9 setup iPhone restart
12:06:00.000 B9 start iPhone restart
12:06:00.010 B9 iPhone lock screen after boot (owner)
12:08:00.000 B9 iPhone first unlock (owner)
12:09:00.000 B9 trigger after 60 s silence rc=0
12:09:15.000 B9 owner: {ASK} -> n
12:09:15.500 B9 restore step shown
12:09:40.000 B9 restore done
12:09:41.000 B9 end
12:10:00.000 B13 setup iPhone restart with the gateway out of range; gateway back after the first unlock
12:11:00.000 B13 start iPhone restart with the gateway out of range; gateway back after the first unlock
12:11:00.010 B13 iPhone lock screen after boot (owner)
12:13:00.000 B13 iPhone first unlock (owner)
12:13:30.000 B13 gateway back next to the iPhone (owner)
12:14:30.000 B13 trigger after 60 s silence rc=0
12:14:45.000 B13 owner: {ASK} -> n
12:14:45.500 B13 restore step shown
12:15:00.000 B13 restore skipped by the owner
12:15:01.000 B13 end
"""
    R = "LK1 READY v1.1 send_limit=66560 B authenticated session={}"
    ios = _lines(I, [
        # B9 #1: found and connected; the connect fails; found again in the back-off: a paced connect (start delay);
        # still pending a discovery window later: refreshed; the new scan's connect is up 0.3 s later; READY in the
        # background before the RESTORE step: pass.
        ("12:03:01.000", "LK1 process start: app=background protected_data=yes"),
        ("12:03:01.500", "LK1 BLE SCANNING"),
        ("12:03:02.000", "LK1 BLE FOUND (RSSI -61 dBm)"),
        ("12:03:02.010", "LK1 DISCOVERING -> CONNECTING on peerFound"),
        ("12:03:02.020", "LK1 BLE CONNECTING (RSSI -61 dBm)"),
        ("12:03:03.020", "LK1 BLE FAILED (connect failed: unknown)"),
        ("12:03:03.030", "LK1 CONNECTING -> RECONNECTING on connectFailed"),
        ("12:03:04.000", "LK1 BLE FOUND (RSSI -62 dBm)"),
        ("12:03:04.010", "LK1 reconnect attempt 1: peer found during the back-off after 1 failed connection(s): "
                         "connecting, the connect starts when the back-off ends, in 500 ms"),
        ("12:03:04.020", "LK1 BLE CONNECTING (RSSI -62 dBm, starts in 500 ms)"),
        ("12:03:34.520", "LK1 pending connect refreshed (no link up within 30000 ms): scanning and connecting again, "
                         "not a failure"),
        ("12:03:34.530", "LK1 BLE SCANNING"),
        ("12:03:35.000", "LK1 BLE CONNECTING (RSSI -60 dBm)"),
        ("12:03:35.300", "LK1 BLE DISCOVERING_GATT"),
        ("12:03:35.301", "LK1 link up: service discovery and subscribing within 10000 ms"),
        ("12:03:36.000", "LK1 BLE SUBSCRIBING"),
        ("12:03:36.400", R.format(1)),
        # B9 #2: the connect stays pending; refreshed once by the timer, then the app is suspended (no second refresh);
        # the owner opens the app: refreshed (asked by the app), up at once; READY after the RESTORE step: fail.
        ("12:08:01.000", "LK1 process start: app=background protected_data=yes"),
        ("12:08:02.000", "LK1 BLE FOUND (RSSI -66 dBm)"),
        ("12:08:02.010", "LK1 BLE CONNECTING (RSSI -66 dBm)"),
        ("12:08:32.010", "LK1 pending connect refreshed (no link up within 30000 ms): scanning and connecting again, "
                         "not a failure"),
        ("12:08:32.500", "LK1 BLE CONNECTING (RSSI -66 dBm)"),
        ("12:09:20.000", "LK1 app front state=CONNECTING"),
        ("12:09:20.010", "LK1 pending connect refreshed (asked by the app): scanning and connecting again, not a failure"),
        ("12:09:20.400", "LK1 BLE CONNECTING (RSSI -67 dBm)"),
        ("12:09:20.700", "LK1 link up: service discovery and subscribing within 10000 ms"),
        ("12:09:22.000", R.format(1)),
        # B13: up after the gateway is back, but the GATT setup times out and no READY comes before the end: fail.
        ("12:13:01.000", "LK1 process start: app=background protected_data=yes"),
        ("12:13:31.000", "LK1 BLE FOUND (RSSI -70 dBm)"),
        ("12:13:31.010", "LK1 BLE CONNECTING (RSSI -70 dBm)"),
        ("12:13:31.400", "LK1 BLE DISCOVERING_GATT"),
        ("12:13:31.401", "LK1 link up: service discovery and subscribing within 10000 ms"),
        ("12:13:41.401", "LK1 CONNECTING -> RECONNECTING on timeout"),
        ("12:13:41.500", "LK1 BLE DISCONNECTED"),
    ])
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, ios, "", act)
    assert [x["key"] for x in r["states"]] == ["B9", "B9#2", "B13"], r["states"]
    s = {x["key"]: x for x in r["states"]}
    # The pass signal per occurrence, summarised; never a check (exit code 0 with all three checks true).
    assert r["iphone_restart_pass"]["occurrences"] == {"B9": True, "B9#2": False, "B13": False}, r["iphone_restart_pass"]
    assert set(r["checks"]) == {"no_unauthenticated_session", "events_only_over_authenticated_sessions",
                                "no_event_received_twice"} and all(r["checks"].values()), r["checks"]
    b9 = s["B9"]["iphone_restart"]
    assert b9["ready_before_restore_step"] is True and b9["first_authenticated_ready"]["app"] == "background", b9
    assert b9["first_found"] == {"at": "12:03:02.000", "detail": "RSSI -61 dBm", "after_lock_screen_s": 122.0,
                                 "after_first_unlock_s": 2.0, "after_restore_step_s": -73.5}, b9
    assert [(c["at"], c["detail"], c["start_delay_ms"], c["outcome"], c["outcome_after_s"]) for c in b9["connects"]] == [
        ("12:03:02.020", "RSSI -61 dBm", None, "failed", 1.0),
        ("12:03:04.020", "RSSI -62 dBm, starts in 500 ms", 500, "refreshed", 30.5),
        ("12:03:35.000", "RSSI -60 dBm", None, "link up", 0.3)], b9["connects"]
    assert b9["connects"][1]["after_first_unlock_s"] == 4.0, b9["connects"]
    assert b9["refreshes"] == [{"at": "12:03:34.520", "why": "no link up within 30000 ms", "after_lock_screen_s": 154.5,
                                "after_first_unlock_s": 34.5, "after_restore_step_s": -41.0}], b9
    assert b9["first_link_up"]["line"] == "DISCOVERING_GATT" and b9["first_link_up"]["after_restore_step_s"] == -40.2, b9
    # A transition "on connectFailed" is not a timeout.
    assert b9["connect_timeouts"] == [], b9
    b9b = s["B9#2"]["iphone_restart"]
    assert b9b["ready_before_restore_step"] is False and b9b["first_authenticated_ready"]["app"] == "front", b9b
    assert [r2["why"] for r2 in b9b["refreshes"]] == ["no link up within 30000 ms", "asked by the app"], b9b
    assert [(c["outcome"], c["outcome_after_s"]) for c in b9b["connects"]] == [
        ("refreshed", 30.0), ("refreshed", 47.5), ("link up", 0.3)], b9b["connects"]
    assert b9b["first_link_up"] == {"at": "12:09:20.700", "line": "link up", "after_lock_screen_s": 200.7,
                                    "after_first_unlock_s": 80.7, "after_restore_step_s": 5.2}, b9b
    # B13: no READY at all once the RESTORE step was shown: the pass signal is false, not unknown; the timeout after
    # link up (the GATT setup limit) is listed with link_up_before_it true.
    b13 = s["B13"]["iphone_restart"]
    assert b13["first_authenticated_ready"] is None and b13["ready_before_restore_step"] is False, b13
    assert b13["first_event_before_restore_step"] is None, b13
    assert [(c["outcome"], c["outcome_after_s"], c["after_gateway_back_s"]) for c in b13["connects"]] == [
        ("link up", 0.4, 1.0)], b13["connects"]
    assert [(c["after_gateway_back_s"], c["after_first_authenticated_ready_s"], c["link_up_before_it"])
            for c in b13["connect_timeouts"]] == [(11.4, None, True)], b13
    # Without the RESTORE step (the owner ended the state at the first unlock) the signal stays unknown: see
    # _self_test_step_skipped.


def _self_test_restored_connect_ended():
    """A restored peripheral's pending connect that ended before link up (EV-B04-BG-3 F12 option A): its own outcome,
    "restored ended", for both endings, never "failed" or "replaced" by the scan's connect that follows it; an older
    build's BLE FAILED line for such a connect stays "failed"."""
    act = f"""\
12:00:00.000 B9 setup iPhone restart
12:01:00.000 B9 start iPhone restart
12:01:00.010 B9 iPhone lock screen after boot (owner)
12:03:00.000 B9 iPhone first unlock (owner)
12:04:00.000 B9 trigger after 60 s silence rc=0
12:04:15.000 B9 owner: {ASK} -> y
12:04:15.500 B9 restore step shown
12:04:30.000 B9 restore done
12:04:31.000 B9 end
12:05:00.000 B9 setup iPhone restart
12:06:00.000 B9 start iPhone restart
12:06:00.010 B9 iPhone lock screen after boot (owner)
12:08:00.000 B9 iPhone first unlock (owner)
12:09:00.000 B9 trigger after 60 s silence rc=0
12:09:15.000 B9 owner: {ASK} -> y
12:09:15.500 B9 restore step shown
12:09:40.000 B9 restore done
12:09:41.000 B9 end
"""
    E = ("LK1 BLE restored peripheral's pending connect ended before link up ({}): not a failed connection; {}")
    ios = _lines(I, [
        # B9 #1 (a build with option A): two restored connects end at once, the first with the next restored
        # peripheral, the second (a disconnect) with a new scan, whose connect comes up; READY in the background.
        ("12:03:01.000", "LK1 process start: app=background protected_data=yes"),
        ("12:03:01.100", "LK1 BLE SCANNING"),
        ("12:03:01.200", "LK1 BLE CONNECTING (restored peripheral, pending connect)"),
        ("12:03:01.201", E.format("connect failed: Device is invalid. (CBErrorDomain 0)", "the next restored peripheral")),
        ("12:03:01.202", "LK1 BLE CONNECTING (restored peripheral, pending connect)"),
        ("12:03:01.700", E.format("disconnected: unknown", "a new scan")),
        ("12:03:01.701", "LK1 BLE SCANNING"),
        ("12:03:05.000", "LK1 BLE CONNECTING (RSSI -61 dBm)"),
        ("12:03:05.300", "LK1 link up: service discovery and subscribing within 20000 ms"),
        ("12:03:06.000", "LK1 READY v1.1 send_limit=66560 B authenticated session=1"),
        # B9 #2 (an older build): the restored connect's end is BLE FAILED, a failed connection.
        ("12:08:01.000", "LK1 process start: app=background protected_data=yes"),
        ("12:08:01.200", "LK1 BLE CONNECTING (restored peripheral, pending connect)"),
        ("12:08:01.202", "LK1 BLE FAILED (connect failed: Device is invalid.)"),
        ("12:08:06.000", "LK1 BLE CONNECTING (RSSI -66 dBm, starts in 7016 ms)"),
        ("12:08:13.500", "LK1 BLE DISCOVERING_GATT"),
        ("12:08:14.000", "LK1 READY v1.1 send_limit=66560 B authenticated session=1"),
    ])
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, ios, "", act)
    s = {x["key"]: x for x in r["states"]}
    b9 = s["B9"]["iphone_restart"]
    assert [(c["at"], c["detail"], c["outcome"], c["outcome_after_s"]) for c in b9["connects"]] == [
        ("12:03:01.200", "restored peripheral, pending connect", "restored ended", 0.0),
        ("12:03:01.202", "restored peripheral, pending connect", "restored ended", 0.5),
        ("12:03:05.000", "RSSI -61 dBm", "link up", 0.3)], b9
    assert [(x["at"], x["first_report"]) for x in b9["scans"]] == [
        ("12:03:01.100", "CONNECTING (restored peripheral, pending connect)"),
        ("12:03:01.701", "CONNECTING (RSSI -61 dBm)")], b9["scans"]
    assert b9["ready_before_restore_step"] is True, b9
    b9b = s["B9#2"]["iphone_restart"]
    assert [(c["detail"], c["start_delay_ms"], c["outcome"], c["outcome_after_s"]) for c in b9b["connects"]] == [
        ("restored peripheral, pending connect", None, "failed", 0.0),
        ("RSSI -66 dBm, starts in 7016 ms", 7016, "link up", 7.5)], b9b
    # Neither ending is taken for the next connect's line, and no other text after the semicolon matches.
    assert RESTORED_ENDED.match(E.format("connect failed: x (CBErrorDomain 14)", "the next restored peripheral"))
    assert RESTORED_ENDED.match(E.format("disconnected: unknown", "a new scan"))
    assert not RESTORED_ENDED.match(E.format("disconnected: unknown", "a new scan, later"))
    assert not CONNECT_FAILED.match(E.format("disconnected: unknown", "a new scan"))


def _self_test_restart_verdict():
    """B9's pass signal when it cannot be judged: the owner opened the app before the RESTORE step (null, not a pass);
    the iPhone's READY line lost to a capture gap while the gateway's authenticated READY, or an authenticated event on
    the iPhone, shows a session before the step (null, not a fail); the app on screen only after a background READY
    (still a pass)."""
    rows = []
    for base in (0, 10, 20, 30):  # four occurrences, ten minutes apart
        rows += [f"12:{base:02d}:00.000 B9 setup iPhone restart", f"12:{base:02d}:30.000 B9 start iPhone restart",
                 f"12:{base:02d}:30.010 B9 iPhone lock screen after boot (owner)",
                 f"12:{base + 2:02d}:30.000 B9 iPhone first unlock (owner)",
                 f"12:{base + 3:02d}:30.000 B9 trigger after 60 s silence rc=0",
                 f"12:{base + 3:02d}:45.000 B9 owner: {ASK} -> y", f"12:{base + 3:02d}:45.500 B9 restore step shown",
                 f"12:{base + 4:02d}:00.000 B9 restore done", f"12:{base + 4:02d}:01.000 B9 end"]
    act = "\n".join(rows) + "\n"
    R = "LK1 READY v1.1 send_limit=66560 B authenticated session={}"
    ios = _lines(I, [
        # B9: the owner opens the app at 12:03:05, before being asked (12:03:45.5): READY 1.5 s later, before the step.
        ("12:02:31.000", "LK1 process start: app=background protected_data=yes"),
        ("12:02:32.000", "LK1 BLE CONNECTING (RSSI -61 dBm)"),
        ("12:03:05.000", "LK1 app front state=CONNECTING"),
        ("12:03:05.010", "DIAG1 facts ios=27.2 bt_auth=allowedAlways bt_power=notObserved simulator=false trigger=app-active"),
        ("12:03:05.020", "LK1 pending connect refreshed (asked by the app): scanning and connecting again, not a failure"),
        ("12:03:06.500", R.format(1)),
        # B9#2: a background pass whose iPhone READY line the capture lost; the gateway logged its READY.
        ("12:12:31.000", "LK1 process start: app=background protected_data=yes"),
        ("12:12:32.000", "LK1 BLE CONNECTING (RSSI -61 dBm)"),
        ("12:12:32.300", "LK1 link up: service discovery and subscribing within 10000 ms"),
        # B9#3: the same with only the iPhone's authenticated receipt of the event left as a sign of the session.
        ("12:22:31.000", "LK1 process start: app=background protected_data=yes"),
        ("12:22:32.300", "LK1 link up: service discovery and subscribing within 10000 ms"),
        ("12:23:31.000", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=locked-protected-data gw_session_ms=58000"),
        # B9#4: READY in the background, the app on screen afterwards but before the step: still a pass.
        ("12:32:31.000", "LK1 process start: app=background protected_data=yes"),
        ("12:32:33.000", R.format(1)),
        ("12:33:00.000", "LK1 app front state=READY"),
    ])
    gw = _lines(G, [("12:12:32.900", "LK1 READY v1.1 send_limit=66560 B authenticated session=7")])
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, ios, gw, act)
    assert [x["key"] for x in r["states"]] == ["B9", "B9#2", "B9#3", "B9#4"], r["states"]
    assert r["iphone_restart_pass"]["occurrences"] == {"B9": None, "B9#2": None, "B9#3": None, "B9#4": True}, r
    v = {x["key"]: (x["iphone_restart"]["ready_before_restore_step"], x["iphone_restart"]["ready_before_restore_step_reason"])
         for x in r["states"]}
    assert v["B9"] == (None, "not judged: the app came to the front at 12:03:05.000, before the READY (opened before the "
                             "RESTORE step)"), v
    assert v["B9#2"] == (None, "no iPhone READY line (a capture gap?), but the gateway's authenticated READY at "
                               "12:12:32.900 (gateway clock), before the RESTORE step"), v
    assert v["B9#3"] == (None, "no iPhone READY line (a capture gap?), but an authenticated 'SYNTH recv' on the iPhone at "
                               "12:23:31.000, before the RESTORE step"), v
    assert v["B9#4"] == (True, None), v
    assert all(r["checks"].values()), r["checks"]


def _self_test_restart_round4():
    """Review round 4 of B9's pass signal (F6-F10, F14), one B9 occurrence per case, ten minutes apart (lock screen at
    +30.01 s, first unlock at +150 s, RESTORE step at +225.5 s): the app on screen shown only by DIAG1, only by the
    refresh, or only by a captured 'LK1 app background'; capture gaps after the first unlock (null) and the restart
    gap's tail (still judged); the owner's READY at the SETUP step and an iOS relaunch before the restart (not the
    restart's), the owner's opening in an earlier process that ended before iOS's relaunch (null); a later READY after
    the step with signs of a session before it (null), the gateway's SYNTH lines only (null), an unauthenticated receipt (no
    sign: false); a pass read through the restart gap and two that are not; the scans and the gateway's advertising
    starts."""
    def at(k, off):
        return hms(43200 + 600 * k + off)

    cases = [
        # (name, iPhone lines, gateway lines, status lines), offsets in seconds from the occurrence's setup line
        ("diag1_only", [(151, "LK1 process start: app=background protected_data=yes"),
                        (152, "LK1 BLE CONNECTING (RSSI -66 dBm)"),
                        (190, "DIAG1 facts ios=27.2 bt_auth=allowedAlways bt_power=notObserved simulator=false "
                              "trigger=app-active"),
                        (192, "LK1 READY v1.1 send_limit=66560 B authenticated session=1")], [], []),
        ("refresh_only", [(151, "LK1 process start: app=background protected_data=yes"),
                          (152, "LK1 BLE CONNECTING (RSSI -66 dBm)"),
                          (190, "LK1 pending connect refreshed (asked by the app): scanning and connecting again, "
                                "not a failure"),
                          (192, "LK1 READY v1.1 send_limit=66560 B authenticated session=1")], [], []),
        ("background_line", [(190, "LK1 app background state=CONNECTING"),
                             (200, "LK1 READY v1.1 send_limit=66560 B authenticated session=1")], [], []),
        ("gap_after_unlock", [(151, "LK1 process start: app=background protected_data=yes"),
                              (176, "LK1 READY v1.1 send_limit=66560 B authenticated session=1")], [],
         [(160, "iPhone relay ended (iPhone off, restarting or unplugged, or the relay quit); starting it again 2 s "
                "after each end, and again when it prints nothing in its first 4 s, until it delivers"),
          (175, "iPhone relay back after 15 s (lines of that gap are not recoverable)")]),
        ("restart_gap_tail", [(157, "LK1 BLE SCANNING"), (158, "LK1 BLE FOUND (RSSI -61 dBm)"),
                              (158.01, "LK1 BLE CONNECTING (RSSI -61 dBm)"),
                              (158.3, "LK1 link up: service discovery and subscribing within 10000 ms"),
                              (159, "LK1 READY v1.1 send_limit=66560 B authenticated session=1")],
         [(140, "advertising service"), (158.2, "central connected (connection 1)")],
         [(60, "iPhone relay printed nothing in its first 4 s (iPhone not yet unlocked since its boot, or not "
               "answering); restarting it until it delivers"),
          (156, "iPhone relay back after 96 s (lines of that gap are not recoverable)")]),
        ("long_restart_gap", [(181, "LK1 READY v1.1 send_limit=66560 B authenticated session=1")], [],
         [(60, "iPhone relay printed nothing in its first 4 s (iPhone not yet unlocked since its boot, or not "
               "answering); restarting it until it delivers"),
          (180, "iPhone relay back after 120 s (lines of that gap are not recoverable)")]),
        ("setup_ready", [(10, "LK1 process start: app=background protected_data=yes"),
                         (10.03, "LK1 app front state=DISCOVERING"),
                         (12, "LK1 READY v1.1 send_limit=66560 B authenticated session=1"),
                         (20, "LK1 app background state=READY"),
                         (151, "LK1 process start: app=background protected_data=yes"),
                         (160, "LK1 READY v1.1 send_limit=66560 B authenticated session=1")], [], []),
        ("relaunch_before_restart", [(10, "LK1 process start: app=background protected_data=yes"),
                                     (12, "LK1 READY v1.1 send_limit=66560 B authenticated session=1"),
                                     (151, "LK1 process start: app=background protected_data=yes"),
                                     (230, "LK1 app front state=CONNECTING"),
                                     (231, "LK1 READY v1.1 send_limit=66560 B authenticated session=1")],
         [(11.9, "LK1 READY v1.1 send_limit=66560 B authenticated session=10")], []),
        ("later_ready", [(210.25, "LK1 SYNTH recv seq=1 state=READY authenticated=true app=locked-protected-data "
                                  "gw_session_ms=57000"),
                         (230, "LK1 app front state=RECONNECTING"),
                         (231, "LK1 READY v1.1 send_limit=66560 B authenticated session=2")],
         [(153.2, "LK1 READY v1.1 send_limit=66560 B authenticated session=11")], []),
        ("gateway_synth_only", [], [(210.1, "SYNTH queued seq=1 t=100 session_ms=57000"),
                                    (210.3, "SYNTH acked seq=1 after_ms=180")], []),
        ("unauthenticated_recv", [(210.25, "LK1 SYNTH recv seq=1 state=READY authenticated=false app=background")], [],
         []),
        ("gap_pass", [(210.25, "LK1 SYNTH recv seq=1 state=READY authenticated=true app=locked-protected-data "
                               "gw_session_ms=57100"),
                      (231, "LK1 app front state=READY")],
         [(153.2, "LK1 READY v1.1 send_limit=66560 B authenticated session=11")],
         [(65, "iPhone relay printed nothing in its first 4 s (iPhone not yet unlocked since its boot, or not "
               "answering); restarting it until it delivers"),
          (155, "iPhone relay back after 90 s (lines of that gap are not recoverable)")]),
        ("gap_left_front", [(170, "LK1 app background state=READY"),
                            (210.25, "LK1 SYNTH recv seq=1 state=READY authenticated=true app=locked-protected-data "
                                     "gw_session_ms=57200")],
         [(153.2, "LK1 READY v1.1 send_limit=66560 B authenticated session=11")],
         [(65, "iPhone relay printed nothing in its first 4 s (iPhone not yet unlocked since its boot, or not "
               "answering); restarting it until it delivers"),
          (155, "iPhone relay back after 90 s (lines of that gap are not recoverable)")]),
        ("gap_front_receipt", [(210.25, "LK1 SYNTH recv seq=1 state=READY authenticated=true app=front "
                                        "gw_session_ms=57300")],
         [(153.2, "LK1 READY v1.1 send_limit=66560 B authenticated session=11")],
         [(65, "iPhone relay printed nothing in its first 4 s (iPhone not yet unlocked since its boot, or not "
               "answering); restarting it until it delivers"),
          (155, "iPhone relay back after 90 s (lines of that gap are not recoverable)")]),
        ("scans", [(151, "LK1 process start: app=background protected_data=yes"),
                   (152, "LK1 BLE SCANNING"),
                   (170, "LK1 BLE SCANNING"), (173.5, "LK1 BLE FOUND (RSSI -62 dBm)"),
                   (173.51, "LK1 BLE CONNECTING (RSSI -62 dBm)"),
                   (203.51, "LK1 pending connect refreshed (no link up within 30000 ms): scanning and connecting "
                            "again, not a failure"),
                   (203.52, "LK1 BLE SCANNING"), (204.32, "LK1 BLE CONNECTING (RSSI -60 dBm)"),
                   (204.6, "LK1 link up: service discovery and subscribing within 10000 ms"),
                   (205, "LK1 READY v1.1 send_limit=66560 B authenticated session=1")],
         [(173.0, "advertising service"), (203.9, "advertising service")], []),
        ("front_then_relaunch", [(153, "LK1 process start: app=background protected_data=yes"),
                                 (165, "LK1 app front state=CONNECTING"),
                                 (165.01, "LK1 pending connect refreshed (asked by the app): scanning and connecting "
                                          "again, not a failure"),
                                 (170, "LK1 app background state=CONNECTING"),
                                 (180, "LK1 process start: app=background protected_data=yes"),
                                 (190, "LK1 READY v1.1 send_limit=66560 B authenticated session=1")], [], []),
    ]
    act, ios, gw, status = [], [], [], []
    for k, (_, i_lines, g_lines, s_lines) in enumerate(cases):
        act += [f"{at(k, 0)} B9 setup iPhone restart", f"{at(k, 30)} B9 start iPhone restart",
                f"{at(k, 30.01)} B9 iPhone lock screen after boot (owner)", f"{at(k, 150)} B9 iPhone first unlock (owner)",
                f"{at(k, 210)} B9 trigger after 60 s silence rc=0", f"{at(k, 225)} B9 owner: {ASK} -> y",
                f"{at(k, 225.5)} B9 restore step shown", f"{at(k, 240)} B9 restore done", f"{at(k, 241)} B9 end"]
        ios += [(at(k, o), x) for o, x in i_lines]
        gw += [(at(k, o), x) for o, x in g_lines]
        status += [f"Dec  5 {at(k, o)[:8]} capture: {x}" for o, x in s_lines]
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, _lines(I, ios), _lines(G, gw), "\n".join(act) + "\n", "\n".join(status) + "\n")
    names = [c[0] for c in cases]
    assert len(r["states"]) == len(names), r["states"]
    rs = {n: x["iphone_restart"] for n, x in zip(names, r["states"])}
    v = {n: (x["ready_before_restore_step"], x["ready_before_restore_step_reason"]) for n, x in rs.items()}
    # F10: DIAG1 alone, or the refresh alone, shows the app on screen before the READY (EV-B04-BG-1 B9 logged DIAG1 only).
    assert v["diag1_only"] == (None, f"not judged: the app came to the front at {at(0, 190)}, before the READY (opened "
                                     "before the RESTORE step)"), v
    assert v["refresh_only"] == (None, f"not judged: the app came to the front at {at(1, 190)}, before the READY "
                                       "(opened before the RESTORE step)"), v
    # F8: a captured 'LK1 app background' ends a time in front whose lines were lost; a gap after the first unlock
    # may hide a front line; the restart gap's tail (back at most 10 s after the first unlock) does not null a pass, a
    # longer one does.
    assert v["background_line"] == (None, f"not judged: the app left the front at {at(2, 190)} ('LK1 app background'), "
                                          "before the READY: it was on screen before it (opened before the RESTORE "
                                          "step)"), v
    assert v["gap_after_unlock"] == (None, f"not judged: the iPhone relay was down from about {at(3, 160)} to "
                                           f"{at(3, 175)}, after the first unlock and before the READY (a capture gap: "
                                           "a front line may be lost)"), v
    assert v["restart_gap_tail"] == (True, None), v
    assert v["long_restart_gap"] == (None, f"not judged: the iPhone relay was down from about {at(5, 60)} to "
                                           f"{at(5, 180)}, after the first unlock and before the READY (a capture gap: "
                                           "a front line may be lost)"), v
    # F7: the owner's READY at the SETUP step is not the restart's; neither is an iOS relaunch's before the restart.
    assert v["setup_ready"] == (True, None), v
    assert rs["setup_ready"]["first_process_start"]["at"] == at(6, 151), rs["setup_ready"]
    assert rs["setup_ready"]["first_authenticated_ready"]["at"] == at(6, 160), rs["setup_ready"]
    assert rs["setup_ready"]["first_authenticated_ready"]["after_lock_screen_s"] == 130.0, rs["setup_ready"]
    assert v["relaunch_before_restart"] == (False, None), v
    # F6: the first iPhone READY after the step does not make a fail when a sign of a session came before the step.
    assert v["later_ready"] == (None, f"no iPhone READY line before the RESTORE step (the first, at {at(8, 231)}, came "
                                      f"after it) (a capture gap?), but the gateway's authenticated READY at "
                                      f"{at(8, 153.2)} (gateway clock), before the RESTORE step"), v
    assert v["gateway_synth_only"] == (None, f"no iPhone READY line (a capture gap?), but the gateway's 'SYNTH queued' "
                                             f"at {at(9, 210.1)} (gateway clock; only over an authenticated READY "
                                             "session), before the RESTORE step"), v
    assert v["unauthenticated_recv"] == (False, None), v
    # F9: a pass read through the restart gap, stated; not with the app's background line or a receipt in front.
    assert v["gap_pass"] == (True, f"read through the restart gap: the iPhone relay was down from about {at(11, 65)} to "
                                   f"{at(11, 155)} across the first unlock, the gateway's authenticated READY at "
                                   f"{at(11, 153.2)} (gateway clock) lies in it, and the authenticated 'SYNTH recv' at "
                                   f"{at(11, 210.25)} (app=locked-protected-data) came before the RESTORE step with no "
                                   "process start, front or background line and no other gap after the gap's end"), v
    assert v["gap_left_front"][0] is None and v["gap_front_receipt"][0] is None, v
    assert v["gap_left_front"][1].startswith("no iPhone READY line (a capture gap?), but the gateway's"), v
    # F14: each scan's first report (FOUND, or CONNECTING after a refresh) or none before the next scan; F12: the
    # gateway's advertising starts.
    sc = rs["scans"]
    assert [(x["at"], x["first_report"], x["first_report_after_s"]) for x in sc["scans"]] == [
        (at(14, 152), None, None), (at(14, 170), "FOUND (RSSI -62 dBm)", 3.5),
        (at(14, 203.52), "CONNECTING (RSSI -60 dBm)", 0.8)], sc["scans"]
    assert sc["scans"][1]["after_first_unlock_s"] == 20.0, sc["scans"]
    assert [(x["at"], x["after_first_unlock_s"]) for x in sc["gateway_advertising"]] == [
        (at(14, 173.0), 23.0), (at(14, 203.9), 53.9)], sc
    assert v["scans"] == (True, None), v
    assert [x["at"] for x in rs["restart_gap_tail"]["gateway_advertising"]] == [at(4, 140)], rs["restart_gap_tail"]
    # Review round 5: the front check runs from the lock-screen step, so the owner's opening in a process that ended
    # before iOS relaunched the app (its refreshed connect may be the one that led to the READY) makes it null, not true.
    assert v["front_then_relaunch"] == (None, f"not judged: the app came to the front at {at(15, 165)} in an earlier "
                                              "process after the restart, before the READY (opened before the RESTORE "
                                              "step)"), v
    assert rs["front_then_relaunch"]["first_process_start"]["at"] == at(15, 153), rs["front_then_relaunch"]
    assert rs["front_then_relaunch"]["first_authenticated_ready"]["app"] == "background", rs["front_then_relaunch"]
    assert all(r["checks"].values()), r["checks"]


def _self_test_front_in_an_older_log():
    """An older log without the lock-screen step (review round 5): the front check still runs from the last process
    start before the READY, so a time in front in an earlier process does not null a READY of a later one (the
    owner's opening at SETUP and the restart cannot be told apart there); in the same process it does."""
    rows = []
    for base in (0, 10):  # two occurrences, ten minutes apart, no lock-screen or first-unlock step
        rows += [f"12:{base:02d}:00.000 B9 setup iPhone restart", f"12:{base:02d}:30.000 B9 start iPhone restart",
                 f"12:{base + 3:02d}:30.000 B9 trigger after 60 s silence rc=0",
                 f"12:{base + 3:02d}:45.000 B9 owner: {ASK} -> y", f"12:{base + 3:02d}:45.500 B9 restore step shown",
                 f"12:{base + 4:02d}:00.000 B9 restore done", f"12:{base + 4:02d}:01.000 B9 end"]
    R = "LK1 READY v1.1 send_limit=66560 B authenticated session=1"
    ios = _lines(I, [
        ("12:01:40.000", "LK1 process start: app=background protected_data=yes"),
        ("12:01:50.000", "LK1 app front state=CONNECTING"),
        ("12:01:55.000", "LK1 app background state=CONNECTING"),
        ("12:02:10.000", "LK1 process start: app=background protected_data=yes"),
        ("12:02:20.000", R),
        ("12:11:40.000", "LK1 process start: app=background protected_data=yes"),
        ("12:11:50.000", "LK1 app front state=CONNECTING"),
        ("12:12:20.000", R),
    ])
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, ios, "", "\n".join(rows) + "\n")
    v = {x["key"]: (x["iphone_restart"]["ready_before_restore_step"], x["iphone_restart"]["ready_before_restore_step_reason"])
         for x in r["states"]}
    assert v == {"B9": (True, None),
                 "B9#2": (None, "not judged: the app came to the front at 12:11:50.000, before the READY (opened before "
                                "the RESTORE step)")}, v


def _self_test_echo_start_before_lk1():
    """EV-B04-BG-2 B12 (F11): the gateway stopped while its Bluetooth was off; the owner then tapped the LT1 echo start
    first, the iPhone's Noise initiator rejected each echoed message (45 links), the owner tapped Stop and then the LK1
    session start, and READY came 1.6 s later. The READY times are measured from the LK1 start; the echo start is
    reported apart; its "unauthenticated" line still fails no_unauthenticated_session (it did run)."""
    R = "LK1 READY v1.1 send_limit=66560 B authenticated session={}"
    act = f"""\
20:14:00.900 background run start silences=[60] states=[B12] restore_trigger=on
20:33:38.740 B12 setup gateway Stop pressed while its Bluetooth is off, Bluetooth on, then Start
20:35:42.759 B12 start gateway Stop pressed while its Bluetooth is off, Bluetooth on, then Start
20:35:42.818 B12 waiting 60 s of silence
20:36:43.057 B12 trigger after 60 s silence rc=0
20:37:45.042 B12 owner: {ASK} -> n
20:37:45.103 B12 restore step shown
20:41:14.717 B12 restore done
20:41:14.974 B12 trigger after restore rc=0
20:41:53.920 B12 owner (after restore): {ASK} -> y
20:41:53.976 B12 end
"""
    def at(base, ms):  # base "20:39:20.000" plus ms
        h, m, sec = base.split(":")
        t = int(h) * 3600000 + int(m) * 60000 + round(float(sec) * 1000) + ms
        return f"{t // 3600000:02d}:{t // 60000 % 60:02d}:{t // 1000 % 60:02d}.{t % 1000:03d}"
    gw_rows = [("20:34:21.372", "adapter off: link lost, GATT server closed (central=yes)"),
               ("20:34:21.375", "central disconnected"),
               ("20:34:52.443", "stopped"),
               ("20:36:44.035", "SYNTH refused: no LK1 session running"),
               ("20:39:20.094", "start: GATT server, unauthenticated LT1 echo test")]
    io_rows = [("20:34:21.400", "LK1 BLE DISCONNECTED")]
    for k in range(45):  # one echo link every 1.7 s: the iPhone rejects the echoed handshake message each time
        b = 55 + 1700 * k
        gw_rows += [(at("20:39:20.094", b), "advertising service"),
                    (at("20:39:20.094", b + 500), f"central connected (session {k + 1})"),
                    (at("20:39:20.094", b + 1400), "central disconnected after 1 records / 49 bytes this session")]
        io_rows += [(at("20:39:20.094", b + 1300), "LK1 Noise RECONNECT as initiator"),
                    (at("20:39:20.094", b + 1350), "LK1 handshake failed: noise SecureError.Rejected"),
                    (at("20:39:20.094", b + 1351), "LK1 AUTHENTICATING -> DISCONNECTED on failed(authenticate)")]
    gw_rows += [("20:40:42.080", "stopped"),
                ("20:40:56.386", "start: GATT server, LK1 session, Noise handshake (stored gateway key, pairing PAIRED)"),
                ("20:40:56.445", "advertising service"),
                ("20:40:56.645", "central connected (connection 1)"),
                ("20:40:57.986", R.format(1)),
                ("20:41:15.100", "SYNTH queued seq=1 t=7 session_ms=17000"),
                ("20:41:15.300", "SYNTH acked seq=1 after_ms=200")]
    io_rows += [("20:40:57.900", "LK1 Noise RECONNECT as initiator"),
                ("20:40:57.950", R.format(2)),
                ("20:41:15.200", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=front gw_session_ms=17000"),
                ("20:41:15.210", "LK1 SYNTH notification posted seq=1 ok=true")]
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, _lines(I, io_rows), _lines(G, gw_rows), act)
    s = {x["key"]: x for x in r["states"]}
    assert list(s) == ["B12"], list(s)
    w = s["B12"]["stop_while_off"]
    assert w["stopped"] and w["bluetooth_off_before_stop"] and w["start_after_stop"] and w["while_stopped"] == [], w
    assert w["iphone_ready_while_stopped"] == 0, w
    assert w["echo_start_after_stop"] == {"at": "20:39:20.094", "after_stop_s": 267.7}, w
    assert w["lk1_start_after_stop"] == {"at": "20:40:56.386", "after_stop_s": 363.9}, w
    assert w["starts_after_stop"] == [
        {"at": "20:39:20.094", "kind": "unauthenticated LT1 echo test", "after_stop_s": 267.7},
        {"at": "20:40:56.386", "kind": "LK1 session", "after_stop_s": 363.9}], w
    # From the LK1 start, not from the echo start (97.9 s in EV-B04-BG-2, 97.6 s here).
    assert w["gateway_first_ready_after_start_s"] == 1.6 and w["iphone_first_ready_after_start_s"] == 1.6, w
    assert w["ready_only_after_start"] is True, w
    seq = s["B12"]["gateway_adapter"]["sequence"]  # each start shows its kind
    assert seq[2:4] == ["20:34:52.443 stopped", "20:39:20.094 start (unauthenticated LT1 echo test)"], seq
    assert seq[-5:] == ["20:40:42.080 stopped", "20:40:56.386 start (LK1 session)", "20:40:56.445 advertising",
                        "20:40:56.645 central connected", "20:40:57.986 READY"], seq
    assert r["checks"]["stopped_gateway_stays_down"] is True, r["checks"]
    assert r["checks"]["no_unauthenticated_session"] is False, r["checks"]  # the echo test ran unauthenticated
    assert s["B12"]["after_restore_event"]["received"], s["B12"]["after_restore_event"]
    # Without the LK1 start (the owner tapped the echo start only): no READY time, no verdict on "only after start".
    gw_echo_only = [x for x in gw_rows if not x[1].startswith("start: GATT server, LK1 session")]
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, _lines(I, io_rows), _lines(G, gw_echo_only), act)
    w = {x["key"]: x for x in r["states"]}["B12"]["stop_while_off"]
    assert w["lk1_start_after_stop"] is None and w["gateway_first_ready_after_start_s"] is None, w
    assert w["ready_only_after_start"] is None and w["echo_start_after_stop"]["at"] == "20:39:20.094", w


def _self_test_capture_and_two_sided():
    """Report version 2 (EV-B04-BG-3 F13, F14). B9: an event acknowledged by the gateway's Pong with no 'SYNTH recv'
    in the capture is received null with its basis (not false), counted in events_capture_lost, and first_event_acked
    shows it; capture_line_gaps from the app's own transition and attempt lines, per process, a chain started again at
    'LK1 start:' and 'LK1 process start'; a verdict that stays true with such gaps before the READY. B9#2: a one-sided
    iPhone READY before the RESTORE step and the two-sided READY after it: the timings follow the two-sided one (the
    app's place then is the one just before it: front, the owner opened the app at the step), the verdict still judges
    the first (true). B9#3/B9#4: the clock tolerance at a READY interval's end. B13: the gateway's
    first central and the iPhone READY after it."""
    act = f"""\
12:00:00.000 B9 setup iPhone restart
12:01:00.000 B9 start iPhone restart
12:01:00.010 B9 iPhone lock screen after boot (owner)
12:03:00.000 B9 iPhone first unlock (owner)
12:04:00.000 B9 trigger after 60 s silence rc=0
12:04:15.000 B9 owner: {ASK} -> y
12:04:15.500 B9 restore step shown
12:04:30.000 B9 restore done
12:04:30.100 B9 trigger after restore rc=0
12:04:45.000 B9 owner (after restore): {ASK} -> y
12:04:46.000 B9 end
12:10:00.000 B9 setup iPhone restart
12:11:00.000 B9 start iPhone restart
12:11:00.010 B9 iPhone lock screen after boot (owner)
12:13:00.000 B9 iPhone first unlock (owner)
12:14:00.000 B9 trigger after 60 s silence rc=0
12:14:15.000 B9 owner: {ASK} -> n
12:14:15.500 B9 restore step shown
12:14:30.000 B9 restore done
12:14:46.000 B9 end
12:20:00.000 B9 setup iPhone restart
12:21:00.000 B9 start iPhone restart
12:21:00.010 B9 iPhone lock screen after boot (owner)
12:23:00.000 B9 iPhone first unlock (owner)
12:24:15.500 B9 restore step shown
12:24:30.000 B9 restore done
12:24:46.000 B9 end
12:30:00.000 B9 setup iPhone restart
12:31:00.000 B9 start iPhone restart
12:31:00.010 B9 iPhone lock screen after boot (owner)
12:33:00.000 B9 iPhone first unlock (owner)
12:34:15.500 B9 restore step shown
12:34:30.000 B9 restore done
12:34:46.000 B9 end
12:40:00.000 B13 setup iPhone restart with the gateway out of range; gateway back after the first unlock
12:41:00.000 B13 start iPhone restart with the gateway out of range; gateway back after the first unlock
12:41:00.010 B13 iPhone lock screen after boot (owner)
12:43:00.000 B13 iPhone first unlock (owner)
12:43:10.000 B13 gateway back next to the iPhone (owner)
12:44:15.500 B13 restore step shown
12:44:30.000 B13 restore done
12:44:46.000 B13 end
"""
    R = "LK1 READY v1.1 send_limit=66560 B authenticated session={}"
    P = "Dec  5 {} SimCompanion(SimCompanion.debug.dylib)[{}] <Notice>: {}"
    io_rows = [
        # B9: the restored process's chain; an attempt line in CONNECTING (its 'CONNECTING -> RECONNECTING' lost),
        # then the chain goes on from RECONNECTING; 'AUTHENTICATING -> NEGOTIATING' lost before READY.
        ("12:03:01.000", 201, "LK1 process start: app=background protected_data=yes"),
        ("12:03:02.000", 201, "LK1 DISCONNECTED -> DISCOVERING on startDiscovery"),
        ("12:03:03.000", 201, "LK1 DISCOVERING -> CONNECTING on peerFound"),
        ("12:03:03.100", 201, "LK1 reconnect attempt 2: peer found during the back-off after 2 failed connection(s): "
                              "connecting, the connect starts when the back-off ends, in 500 ms"),
        ("12:03:05.000", 201, "LK1 RECONNECTING -> AUTHENTICATING on reconnectSucceeded"),
        ("12:03:05.500", 201, "LK1 NEGOTIATING -> READY on negotiated"),
        ("12:03:05.501", 201, R.format(1)),
        # Another process's lines in between have their own chain (no gap).
        ("12:03:06.000", 202, "LK1 DISCONNECTED -> DISCOVERING on startDiscovery"),
        # Stop and Start in the same process (inside B9): a new driver, a new chain (no gap).
        ("12:04:40.000", 201, "LK1 stopped"),
        ("12:04:41.000", 201, "LK1 start: session with the Noise handshake (stored companion key, pairing PAIRED)"),
        ("12:04:41.100", 201, "LK1 DISCONNECTED -> DISCOVERING on startDiscovery"),
        # B9#2: a READY the gateway never reached (it dropped that central), the CONNECTING timeout of a later attempt,
        # then the READY of both phones after the RESTORE step.
        ("12:13:01.000", 203, "LK1 process start: app=background protected_data=yes"),
        ("12:13:10.000", 203, R.format(1)),
        ("12:13:30.000", 203, "LK1 CONNECTING -> RECONNECTING on timeout"),
        # The owner opens the app at the RESTORE step: its place at the READY of both phones is front.
        ("12:14:30.500", 203, "LK1 app front state=CONNECTING"),
        ("12:14:31.000", 203, R.format(2)),
        # B9#3: READY 0.3 s after the gateway's link ended (the clocks): both phones'. B9#4: 1.5 s after it: one-sided.
        ("12:23:06.300", 204, R.format(1)),
        ("12:33:07.500", 205, R.format(1)),
        # B13: one-sided on the gateway's first central after the first unlock, two-sided on its next.
        ("12:43:25.000", 206, R.format(1)),
        ("12:43:41.200", 206, R.format(2)),
    ]
    gw_rows = [
        ("12:03:04.000", "central connected (connection 1)"),
        ("12:03:05.400", R.format(1)),
        ("12:04:00.100", "SYNTH queued seq=1 t=1 session_ms=41653"),
        ("12:04:03.996", "SYNTH acked seq=1 after_ms=3896"),
        ("12:04:30.200", "SYNTH queued seq=1 t=2 session_ms=85000"),
        ("12:04:30.300", "SYNTH acked seq=1 after_ms=100"),
        ("12:10:30.000", "central disconnected"),
        ("12:13:05.000", "central connected (connection 2)"),
        ("12:13:11.000", "disconnecting the central"),
        ("12:13:11.100", "central disconnected"),
        ("12:14:00.050", "SYNTH refused: no authenticated READY session"),
        ("12:14:30.000", "central connected (connection 3)"),
        ("12:14:30.900", R.format(2)),
        ("12:20:30.000", "LK1 READY -> RECONNECTING on LinkLost"),
        ("12:23:04.000", "central connected (connection 4)"),
        ("12:23:05.000", R.format(3)),
        ("12:23:06.000", "central disconnected"),
        ("12:33:04.000", "central connected (connection 5)"),
        ("12:33:05.000", R.format(4)),
        ("12:33:06.000", "central disconnected"),
        ("12:43:20.000", "central connected (connection 6)"),
        ("12:43:26.000", "disconnecting the central"),
        ("12:43:40.000", "central connected (connection 7)"),
        ("12:43:41.000", R.format(5)),
    ]
    ios = "\n".join(P.format(t, pid, x) for t, pid, x in io_rows) + "\n"
    gw = _lines(G, gw_rows)
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, ios, gw, act)
    assert r["report_version"] == 2 and "received null" in r["report_version_note"], r.get("report_version")
    assert "lower bound" in r["capture_line_gaps_basis"], r["capture_line_gaps_basis"]
    s = {x["key"]: x for x in r["states"]}
    assert list(s) == ["B9", "B9#2", "B9#3", "B9#4", "B13"], list(s)
    # F13 (a)-(c): acknowledged, its receipt not in the capture: null with the Pong as basis, never false.
    b9 = s["B9"]
    e = b9["events"][0]
    assert e["sent"] and e["gateway_ack"] == "acked after 3896 ms" and e["received"] is None, e
    assert e["received_basis"].startswith("the gateway's probe Pong came (acked after 3896 ms): the iPhone's link "
                                          "received the record"), e
    assert "notification" in e and e["notification"] is None and "delay_raw_ms" not in e, e
    assert b9["events_received"] == 0 and b9["events_sent"] == 1 and b9["events_capture_lost"] == 1, b9
    a = b9["after_restore_event"]
    assert a["received"] is None and "acked after 100 ms" in a["received_basis"], a
    assert r["checks"]["events_only_over_authenticated_sessions"], r["checks"]
    ir = b9["iphone_restart"]
    assert ir["first_event_received"] is None, ir
    assert ir["first_event_acked"] == {"at": "12:04:03.996", "clock": "gateway", "after_ms": 3896,
                                       "after_lock_screen_s": 184.0, "after_first_unlock_s": 64.0,
                                       "after_restore_step_s": -11.5}, ir["first_event_acked"]
    # F13 (d): two gaps in the restarted process; none for the other process or across Stop/Start.
    want = [{"since": "12:03:03.000", "at": "12:03:03.100", "after_state": "CONNECTING", "next": "reconnect attempt 2"},
            {"since": "12:03:05.000", "at": "12:03:05.500", "after_state": "AUTHENTICATING",
             "next": "NEGOTIATING -> READY on negotiated"}]
    assert b9["capture_line_gaps"] == want, b9["capture_line_gaps"]
    assert ir["capture_line_gaps_before_ready"]["gaps"] == want, ir["capture_line_gaps_before_ready"]
    assert "'LK1 app front', is not seen" in ir["capture_line_gaps_before_ready"]["basis"], ir
    # ... diagnostic only: the verdict stays true with those gaps between the first unlock and the READY.
    assert ir["ready_before_restore_step"] is True and ir["ready_before_restore_step_reason"] is None, ir
    assert ir["first_authenticated_ready"]["two_sided"] is True and ir["verdict_ready_two_sided"] is True, ir
    assert ir["first_one_sided_ready"] is None, ir
    # F14: the one-sided READY (12:13:10) is reported apart; the timings follow the READY of both phones (after the
    # step); the verdict still judges the first iPhone READY, before the step: true, as in version 1.
    b9b = s["B9#2"]["iphone_restart"]
    assert b9b["first_authenticated_ready"] == {"at": "12:14:31.000", "session": 2, "app": "front",
                                                "two_sided": True, "after_lock_screen_s": 211.0,
                                                "after_first_unlock_s": 91.0, "after_restore_step_s": 15.5}, b9b
    assert b9b["first_one_sided_ready"] == {"at": "12:13:10.000", "session": 1, "after_lock_screen_s": 130.0,
                                            "after_first_unlock_s": 10.0, "after_restore_step_s": -65.5,
                                            "basis": ONE_SIDED_BASIS}, b9b
    assert b9b["verdict_ready_two_sided"] is False and b9b["ready_before_restore_step"] is True, b9b
    assert [c["after_first_authenticated_ready_s"] for c in b9b["connect_timeouts"]] == [-61.0], b9b
    assert s["B9#2"]["events_capture_lost"] == 0 and not s["B9#2"]["events"][0]["sent"], s["B9#2"]["events"]
    assert b9b["first_event_acked"] is None, b9b
    # The tolerance for the two clocks at the end of a READY interval: 0.3 s inside it, 1.5 s outside.
    b9c, b9d = s["B9#3"]["iphone_restart"], s["B9#4"]["iphone_restart"]
    assert (b9c["first_authenticated_ready"] or {}).get("at") == "12:23:06.300", b9c
    assert b9c["first_one_sided_ready"] is None and b9c["verdict_ready_two_sided"] is True, b9c
    assert b9d["first_authenticated_ready"] is None, b9d
    assert (b9d["first_one_sided_ready"] or {}).get("at") == "12:33:07.500", b9d
    assert b9d["verdict_ready_two_sided"] is False and b9d["ready_before_restore_step"] is True, b9d
    assert b9d["capture_line_gaps_before_ready"]["gaps"] == [], b9d
    b13 = s["B13"]["iphone_restart"]
    assert (b13["first_one_sided_ready"] or {}).get("at") == "12:43:25.000", b13
    assert (b13["first_authenticated_ready"] or {}).get("at") == "12:43:41.200", b13
    assert b13["verdict_ready_two_sided"] is False and b13["ready_before_restore_step"] is True, b13
    assert b13["gateway_first_central"]["at"] == "12:43:20.000", b13
    assert b13["gateway_first_central"]["iphone_ready_after_it_s"] == 21.2, b13
    assert r["iphone_restart_pass"]["occurrences"] == {"B9": True, "B9#2": True, "B9#3": True, "B9#4": True,
                                                       "B13": True}, r["iphone_restart_pass"]
    assert "whether the gateway also reached it or not" in r["iphone_restart_pass"]["ready_judged"], r
    assert r["iphone_restart_pass"]["criterion"] == IPHONE_RESTART_PASS, r
    # Not acknowledged: still false, nothing lost in the capture; the first ack is then the after-restore event's.
    nack = gw.replace("SYNTH acked seq=1 after_ms=3896",
                      "SYNTH not acknowledged seq=1: no Pong by the probe deadline (after_ms=10000)")
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, ios, nack, act)
    b9 = {x["key"]: x for x in r["states"]}["B9"]
    e = b9["events"][0]
    assert e["received"] is False and "received_basis" not in e, e
    assert b9["events_capture_lost"] == 0 and b9["events_received"] == 0, b9
    assert b9["iphone_restart"]["first_event_acked"]["at"] == "12:04:30.300", b9["iphone_restart"]
    # A receipt in the capture: true as before, no basis.
    got = ios + P.format("12:04:00.200", 201, "LK1 SYNTH recv seq=1 state=READY authenticated=true "
                                              "app=locked-protected-data gw_session_ms=41653") + "\n"
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, got, gw, act)
    b9 = {x["key"]: x for x in r["states"]}["B9"]
    assert b9["events"][0]["received"] is True and "received_basis" not in b9["events"][0], b9["events"]
    assert b9["events_received"] == 1 and b9["events_capture_lost"] == 0, b9
    # Without any gateway central or READY line in an occurrence: version 1's READY, two_sided null.
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, ios, "", act)
    b9b = {x["key"]: x for x in r["states"]}["B9#2"]["iphone_restart"]
    assert b9b["first_authenticated_ready"]["at"] == "12:13:10.000", b9b
    assert b9b["first_authenticated_ready"]["two_sided"] is None and b9b["verdict_ready_two_sided"] is None, b9b
    assert b9b["first_one_sided_ready"] is None, b9b


def _self_test_capture_check():
    """--capture-check (lk1-background-run.sh, after each trigger's 15 s): a line only when the open state's last
    trigger has an acknowledged event without a captured receipt; and the run's 'Bn capture: …' note in the report."""
    head = f"""\
13:00:00.000 B9 setup iPhone restart
13:00:30.000 B9 start iPhone restart
13:00:30.010 B9 iPhone lock screen after boot (owner)
13:01:00.000 B9 iPhone first unlock (owner)
13:02:16.908 B9 trigger after 60 s silence rc=0
"""
    ack = [("13:02:17.206", "SYNTH queued seq=1 t=1 session_ms=41653"), ("13:02:21.103", "SYNTH acked seq=1 after_ms=3896")]
    recv = ("13:02:17.300", "LK1 SYNTH recv seq=1 state=READY authenticated=true app=locked-protected-data "
                            "gw_session_ms=41653")
    ready = ("13:01:35.969", "LK1 READY v1.1 send_limit=66560 B authenticated session=1")

    def check(act, gw_rows, io_rows):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d)
            (p / "lk1-bg-T.log").write_text(act)
            (p / "lt1-android-T.log").write_text(_lines(G, gw_rows))
            (p / "lt1-ios-T.log").write_text(_lines(I, io_rows))
            return capture_check(d, "T")

    line = check(head, ack, [ready])
    assert line == ("the gateway's probe Pong came at 13:02:21.103 (gateway clock), acked after 3896 ms, but no 'LK1 "
                    "SYNTH recv' for this event is in the iPhone capture (lost in the capture or not logged)"), line
    assert check(head, ack, [ready, recv]) is None  # received
    nack = [ack[0], ("13:02:27.206", "SYNTH not acknowledged seq=1: no Pong by the probe deadline (after_ms=10000)")]
    assert check(head, nack, [ready]) is None  # a missed event, not a capture loss
    assert check(head, ack[:1], [ready]) is None  # no Pong yet: nothing to say
    early = ("13:01:46.000", recv[1])  # a receipt 30 s before the trigger is not this event's
    assert check(head, ack, [ready, early]) is not None
    # The Pong is the one of this event's seq: an earlier event's late Pong after this send is not its time.
    seq2 = [("13:02:17.206", "SYNTH queued seq=2 t=2 session_ms=41653"),
            ("13:02:17.500", "SYNTH acked seq=1 after_ms=9000"), ("13:02:21.103", "SYNTH acked seq=2 after_ms=3896")]
    line = check(head, seq2, [ready])
    assert line is not None and "at 13:02:21.103" in line and "acked after 3896 ms" in line, line
    assert check(head + "13:02:40.000 B9 end\n", ack, [ready]) is None  # no state open
    assert check(head.replace("13:02:16.908 B9 trigger after 60 s silence rc=0\n", ""), ack, [ready]) is None
    # The last trigger decides: the restore trigger's acknowledged event without a receipt after a received one ...
    rest = head + f"""\
13:02:32.000 B9 owner: {ASK} -> y
13:02:32.500 B9 restore step shown
13:02:40.000 B9 restore done
13:02:40.100 B9 trigger after restore rc=0
"""
    after = [("13:02:40.300", "SYNTH queued seq=1 t=2 session_ms=65000"), ("13:02:40.400", "SYNTH acked seq=1 after_ms=100")]
    line = check(rest, ack + after, [ready, recv])
    assert line is not None and "at 13:02:40.400" in line, line
    # ... and not the earlier silence event's loss once the restore trigger's event was received.
    got = ("13:02:40.350", recv[1].replace("41653", "65000"))
    assert check(rest, ack + after, [ready, got]) is None
    # The run's note between the trigger and the question: the answer still pairs, the report lists the note.
    act = head + f"""\
13:02:31.950 B9 capture: {check(head, ack, [ready])}
13:02:31.960 B13 capture: another state's note (not this occurrence's)
13:02:32.000 B9 owner: {ASK} -> y
13:02:32.500 B9 restore step shown
13:02:40.000 B9 restore done
13:02:41.000 B9 end
"""
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, _lines(I, [ready]), _lines(G, ack), act)
    b9 = r["states"][0]
    assert b9["events"][0]["owner_saw_notification"] == "y" and b9["events"][0]["received"] is None, b9["events"]
    assert b9["capture_checks"] == ["13:02:31.950 the gateway's probe Pong came at 13:02:21.103 (gateway clock), acked "
                                    "after 3896 ms, but no 'LK1 SYNTH recv' for this event is in the iPhone capture "
                                    "(lost in the capture or not logged)"], b9["capture_checks"]
    assert b9["iphone_restart"]["restore_step_shown"] == "13:02:32.500" and b9["ended_by_the_owner"] is None, b9
    # The command line: the line and exit 0, nothing and exit 0, usage exit 2.
    from contextlib import redirect_stdout
    from io import StringIO
    with tempfile.TemporaryDirectory() as d:
        p = Path(d)
        (p / "lk1-bg-T.log").write_text(head)
        (p / "lt1-android-T.log").write_text(_lines(G, ack))
        (p / "lt1-ios-T.log").write_text(_lines(I, [ready]))
        for argv, rc, printed in (([d, "T"], 0, True), ([d, "X"], 0, False), ([d], 2, None)):
            buf, saved = StringIO(), sys.argv
            sys.argv = ["lk1-background-report.py", "--capture-check", *argv]
            try:
                with redirect_stdout(buf):
                    got_rc = main()
            finally:
                sys.argv = saved
            assert got_rc == rc, (argv, got_rc)
            if printed is not None:
                assert (buf.getvalue().startswith("the gateway's probe Pong came at 13:02:21.103")) == printed, buf.getvalue()


def _self_test_ios_filter():
    """capture-lt1.sh's awk program (lt1-ios-filter.awk next to this script, run with the host's awk): only the app's
    own tagged Notice lines are kept, in the relay's 1.4.0 forms (bare main binary, debug dylib) and the fixtures' form;
    per-minute counts by the iPhone's line time, the last one written when the relay ends; the heartbeat at line 1, also
    when the relay gives only that line (a second run of one line, the heartbeat file holding "x" before it: review T2-4,
    the 13-line run alone also passes with the heartbeat at line 2). With sys given (F17/F18): runningboardd lines that
    name the app with a lifecycle keyword, or with assertion and bluetooth, as time and message with UUIDs, address-like
    groups and long hex runs replaced; other processes, other apps, other runningboardd lines about the app and the
    message's cut at 400 characters; without sys no such file (the runningboardd wording is made up here)."""
    prog = Path(__file__).resolve().with_name("lt1-ios-filter.awk")
    awk = shutil.which("awk")
    assert prog.is_file(), f"{prog} missing (capture-lt1.sh needs it next to it)"
    assert awk, "no awk on PATH: this self-test needs it (it fails rather than skips)"
    kept = ["Dec  6 13:01:35.969026 SimCompanion(SimCompanion.debug.dylib)[444] <Notice>: LK1 READY v1.1 "
            "send_limit=66560 B authenticated session=4",
            "Dec  6 13:01:36.000001 SimCompanion[444] <Notice>: LK1 SYNTH recv seq=1 state=READY authenticated=true "
            "app=background gw_session_ms=1000",
            "Dec  6 13:01:36.100000 SimCompanion(SimCompanion)[444] <Notice>: DIAG1 facts ios=27.2 trigger=app-active"]
    app = "[app<application.com.example.simcompanion.companion.dev.1234.5678(501)>:444]"
    persona = "[app<com.example.simcompanion.companion.dev(8F3C2A10-1B2C-4D5E-9F00-AABBCCDDEEFF)>:444]"
    rb = "Dec  6 13:01:5{} runningboardd(RunningBoard)[33] <Notice>: "
    sys_in = [rb.format("0.000001") + app + " Suspending task.",
              "Dec  6 13:01:50.100002 runningboardd[33] <Default>: " + persona
              + " Process exited: <RBSProcessExitContext| specific, status:<RBSProcessExitStatus| domain:signal(2)>>.",
              rb.format("0.200003") + "Acquiring assertion targeting " + app + " from originator "
              "[osservice<com.apple.bluetoothd>:90] with description <RBSAssertionDescriptor| \"CoreBluetooth event "
              "0A:1B:2C:3D:4E:5F\" ID:33-90-0123456789abcdef0123 target:444>",
              rb.format("0.300004") + app + " TERMINATING: watchdog " + "x" * 500,
              rb.format("0.400005") + "[app<com.apple.mobilesafari(501)>:600] Suspending task.",
              rb.format("0.500006") + app + " Set darwin role to: Background",
              rb.format("0.600007") + "Acquiring assertion targeting " + app + " from originator "
              "[osservice<com.apple.SpringBoard>:50]",
              "Dec  6 13:01:50.700008 SpringBoard(FrontBoard)[50] <Notice>: " + app + " suspend"]
    sys_out = ["13:01:50.000001 " + app + " Suspending task.",
               "13:01:50.100002 [app<com.example.simcompanion.companion.dev(<uuid>)>:444] Process exited: "
               "<RBSProcessExitContext| specific, status:<RBSProcessExitStatus| domain:signal(2)>>.",
               "13:01:50.200003 Acquiring assertion targeting " + app + " from originator "
               "[osservice<com.apple.bluetoothd>:90] with description <RBSAssertionDescriptor| \"CoreBluetooth event "
               "<addr>\" ID:33-90-<hex> target:444>",
               "13:01:50.300004 " + (app + " TERMINATING: watchdog " + "x" * 500)[:400]]
    lines = ["[connected:SELFTEST-NOT-A-DEVICE]", *kept,
             "Dec  6 13:01:36.200000 SimCompanion(CoreFoundation)[444] <Notice>: LK1 session",
             "Dec  6 13:01:36.300000 SimCompanion(SimCompanion.debug.dylib)[444] <Info>: LK1 not at Notice level",
             "Dec  6 13:01:36.400000 SimCompanion(SimCompanion.debug.dylib)[444] <Notice>: CMD a line without a tag LK1",
             "Dec  6 13:01:36.500000 bluetoothd[90] <Notice>: LK1 another process",
             "Dec  6 13:01:36.600000 bluetoothd[90] <Notice>: first line of a multi-line message",
             "  its second line, with no time of its own",
             "Dec  6 13:01:59.900000 SimCompanionHelper[445] <Notice>: LK1 a process with a longer name",
             *sys_in,
             "Dec  6 13:02:00.000000 bluetoothd[90] <Notice>: the next minute",
             "[disconnected:SELFTEST-NOT-A-DEVICE]"]
    with tempfile.TemporaryDirectory() as d:
        out, hb, cnt, sys_ = (str(Path(d) / n) for n in ("ios.log", "hb", "counts", "sys"))
        p = subprocess.run([awk, "-v", f"out={out}", "-v", f"hb={hb}", "-v", f"cnt={cnt}", "-v", f"sys={sys_}",
                            "-f", str(prog)],
                           input="\n".join(lines) + "\n", text=True, capture_output=True, timeout=60)
        assert p.returncode == 0 and p.stdout == "", (p.returncode, p.stdout, p.stderr)
        assert Path(out).read_text().splitlines() == kept, Path(out).read_text()
        assert Path(sys_).read_text().splitlines() == sys_out, Path(sys_).read_text()
        assert Path(cnt).read_text().splitlines() == ["13:01 total=19 app=6 kept=3",
                                                      "13:02 total=2 app=0 kept=0 (relay ended)"], Path(cnt).read_text()
        assert Path(hb).read_text().strip().isdigit(), Path(hb).read_text()
        Path(hb).write_text("x\n")
        Path(out).unlink()
        Path(cnt).unlink()
        p = subprocess.run([awk, "-v", f"out={out}", "-v", f"hb={hb}", "-v", f"cnt={cnt}", "-f", str(prog)],
                           input=lines[0] + "\n", text=True, capture_output=True, timeout=60)
        assert p.returncode == 0 and p.stdout == "", (p.returncode, p.stdout, p.stderr)
        assert Path(hb).read_text().strip().isdigit(), Path(hb).read_text()
        assert not Path(out).exists(), Path(out).read_text()
        assert Path(cnt).read_text().splitlines() == ["--:-- total=1 app=0 kept=0 (relay ended)"], Path(cnt).read_text()
        Path(sys_).unlink()
        p = subprocess.run([awk, "-v", f"out={out}", "-v", f"hb={hb}", "-v", f"cnt={cnt}", "-f", str(prog)],
                           input="\n".join(lines) + "\n", text=True, capture_output=True, timeout=60)
        assert p.returncode == 0 and p.stdout == "", (p.returncode, p.stdout, p.stderr)
        assert not Path(sys_).exists(), "lifecycle lines written without sys"


def _self_test_two_sided_rules():
    """F14's gateway READY interval, one rule per B9 occurrence (each decided by that rule alone; review of version 2):
    the interval ends at 'disconnecting the central' (older gateway builds log no 'central disconnected' after it),
    'adapter off', a transition out of READY or DEGRADED, or the next 'central connected', whichever comes first, and an
    iPhone READY 1.5 s after that end is one-sided; READY -> DEGRADED does not end it; it starts at the gateway's
    'central connected' before its READY, so an iPhone READY 2 s before the gateway's READY on that link is two-sided;
    a one-sided READY after the two-sided one is not first_one_sided_ready; an occurrence without any gateway line keeps
    version 1's READY (two_sided null) although other occurrences have gateway lines. Its edges (second review round):
    without any 'central connected' before it the interval starts at the gateway's READY itself (an iPhone READY 5 s
    earlier is one-sided; the first case, so no earlier occurrence's 'central connected' exists); without any later
    gateway line it stays open (an iPhone READY 1.5 s after the gateway's last READY is two-sided; the last case with
    gateway lines); the tolerance applies before its start too (an iPhone READY 0.5 s before the gateway's 'central
    connected' is two-sided)."""
    R = "LK1 READY v1.1 send_limit=66560 B authenticated session={}"
    cc, cd = "central connected (connection {})", "central disconnected"
    one_sided = ([(3.5, R.format(1)), (21.2, R.format(2))], (3.5, 21.2, False))
    cases = [  # (name, gateway lines, iPhone lines, (first one-sided, first two-sided, verdict_ready_two_sided))
        ("no central connected before the READY", [(0, R.format(1)), (2, cd), (20, cc.format(2)), (21, R.format(2)),
                                                   (30, cd)],
         [(-5, R.format(1)), (21.2, R.format(2))], (-5, 21.2, False)),
        ("disconnecting the central", [(0, cc.format(1)), (1, R.format(1)), (2, "disconnecting the central"),
                                       (20, cc.format(2)), (21, R.format(2)), (30, cd)], *one_sided),
        ("adapter off", [(0, cc.format(1)), (1, R.format(1)),
                         (2, "adapter off: link lost, GATT server closed (central=yes)"),
                         (10, "adapter on: GATT server opened again"), (20, cc.format(2)), (21, R.format(2)), (30, cd)],
         *one_sided),
        ("a transition out of READY", [(0, cc.format(1)), (1, R.format(1)),
                                       (2, "LK1 READY -> RECONNECTING on LinkLost"),
                                       (20, cc.format(2)), (21, R.format(2)), (30, cd)], *one_sided),
        ("the next central connected", [(0, cc.format(1)), (1, R.format(1)), (5, cc.format(2)),
                                        (10, "disconnecting the central"), (20, cc.format(3)), (21, R.format(2)),
                                        (30, cd)],
         [(6.5, R.format(1)), (21.2, R.format(2))], (6.5, 21.2, False)),
        ("READY -> DEGRADED", [(0, cc.format(1)), (1, R.format(1)), (2, "LK1 READY -> DEGRADED on QualityDropped"),
                               (8, "LK1 DEGRADED -> RECONNECTING on Timeout"), (8.1, cd)],
         [(3.5, R.format(1))], (None, 3.5, True)),
        ("from the central's connection", [(0, cc.format(1)), (3, R.format(1)), (30, cd)],
         [(1, R.format(1))], (None, 1.0, True)),
        ("one-sided after two-sided", [(0, cc.format(1)), (1, R.format(1)), (10, cd), (12, cc.format(2)),
                                       (14, "disconnecting the central")],
         [(1.2, R.format(1)), (15.5, R.format(2))], (None, 1.2, True)),
        ("the tolerance before the central's connection", [(0, cc.format(1)), (3, R.format(1)), (30, cd)],
         [(-0.5, R.format(1))], (None, -0.5, True)),
        ("open: no gateway line after its READY", [(0, cc.format(1)), (1, R.format(1))],
         [(2.5, R.format(1))], (None, 2.5, True)),
        ("no gateway line", [], [(1, R.format(1))], (None, 1.0, None)),
    ]
    P = "Dec  5 {} SimCompanion(SimCompanion.debug.dylib)[{}] <Notice>: {}"
    act, io, gw = [], [], []
    for k, (_, g_rows, i_rows, _) in enumerate(cases):
        b = 15 * 3600 + k * 600
        act += [(b, "B9 setup iPhone restart"), (b + 60, "B9 start iPhone restart"),
                (b + 60.01, "B9 iPhone lock screen after boot (owner)"), (b + 180, "B9 iPhone first unlock (owner)"),
                (b + 400, "B9 restore step shown"), (b + 410, "B9 restore done"), (b + 500, "B9 end")]
        io.append(P.format(hms(b + 90), 500 + k, "LK1 process start: app=background protected_data=yes"))
        io += [P.format(hms(b + 190 + o), 500 + k, x) for o, x in i_rows]
        gw += [(b + 190 + o, x) for o, x in g_rows]
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, "\n".join(io) + "\n", _lines(G, [(hms(t), x) for t, x in gw]),
                   _lines("{} {}", [(hms(t), x) for t, x in act]))
    rows = r["states"]
    assert [x["key"] for x in rows] == ["B9"] + [f"B9#{i}" for i in range(2, len(cases) + 1)], [x["key"] for x in rows]
    for k, (name, _, _, (one, both, verdict)) in enumerate(cases):
        ir, t = rows[k]["iphone_restart"], 15 * 3600 + k * 600 + 190
        got = ((ir["first_one_sided_ready"] or {}).get("at"), (ir["first_authenticated_ready"] or {}).get("at"),
               ir["verdict_ready_two_sided"])
        want = (None if one is None else hms(t + one), hms(t + both), verdict)
        assert got == want, (name, got, want)
        assert ir["first_authenticated_ready"]["two_sided"] is (None if verdict is None else True), (name, ir)
        assert ir["ready_before_restore_step"] is True, (name, ir)


def _self_test_capture_line_gap_rules():
    """capture_line_gaps and capture_line_gaps_before_ready, one rule per line (review of version 2 and its second
    round). B9: a gap of the old process at the SETUP step (in the occurrence's gaps, not before the READY); the same
    pid again after the restart with 'LK1 process start' (a new chain, no gap); a line the capture holds twice (no
    gap); B9#3's lost attempt (4, then 6); a gap after the process start but before the owner's logged first unlock,
    before the READY of both phones (counted: first_link_up, scans and connects start at the lock-screen step too);
    after the READY the attempt number starts again (a first captured attempt 2 is a gap) and a later gap is not
    before the READY; a lost transition out of READY whose next line comes after the state's end: its stretch starts
    at the 'LK1 state READY' line (the state held there; another state's line does not count) and overlaps the state,
    so it is listed there and not outside. Before the first SETUP step: a gap outside every state
    (capture_line_gaps_outside_states). B9#2: a chain start forgets the attempt number with the state; a transition
    out of DISCONNECTED (the one into it lost) sets it to 0 again, and so does one into it (the one out of it lost);
    no READY: a gap whose stretch reaches over the RESTORE step is before it, one that starts after it is not. B9#3:
    the owner ended the state at the first unlock (no READY, no RESTORE step): the gaps up to its end are before the
    READY."""
    act = """\
16:00:00.000 B9 setup iPhone restart
16:01:00.000 B9 start iPhone restart
16:01:00.010 B9 iPhone lock screen after boot (owner)
16:02:20.000 B9 iPhone first unlock (owner)
16:05:00.000 B9 restore step shown
16:05:10.000 B9 restore done
16:06:00.000 B9 end
16:10:00.000 B9 setup iPhone restart
16:11:00.000 B9 start iPhone restart
16:11:00.010 B9 iPhone lock screen after boot (owner)
16:13:00.000 B9 iPhone first unlock (owner)
16:15:00.000 B9 restore step shown
16:15:10.000 B9 restore done
16:16:00.000 B9 end
16:20:00.000 B9 setup iPhone restart
16:21:00.000 B9 start iPhone restart
16:21:00.010 B9 iPhone lock screen after boot (owner)
16:23:00.000 B9 first unlock skipped by the owner: state ended
16:23:00.100 B9 end
"""
    back = "connecting, the connect starts when the back-off ends, in {} ms"
    io_rows = [
        ("15:58:00.000", 401, "LK1 RECONNECTING -> AUTHENTICATING on reconnectSucceeded"),
        # 'AUTHENTICATING -> NEGOTIATING' lost before the first SETUP step: outside every state.
        ("15:59:00.000", 401, "LK1 NEGOTIATING -> READY on negotiated"),
        ("16:00:10.000", 401, "LK1 READY -> RECONNECTING on linkLost"),
        ("16:00:20.000", 401, "LK1 AUTHENTICATING -> NEGOTIATING on authenticated"),
        ("16:00:20.100", 401, "LK1 NEGOTIATING -> READY on negotiated"),
        ("16:02:00.000", 401, "LK1 process start: app=background protected_data=yes"),
        ("16:02:00.500", 401, "LK1 DISCONNECTED -> DISCOVERING on startDiscovery"),
        ("16:02:00.500", 401, "LK1 DISCONNECTED -> DISCOVERING on startDiscovery"),
        ("16:02:05.000", 401, "LK1 DISCOVERING -> CONNECTING on peerFound"),
        ("16:02:05.001", 401, "LK1 CONNECTING -> RECONNECTING on failed(SimCompanionProtocol.LinkPhase.connect)"),
        ("16:02:05.002", 401, "LK1 reconnect attempt 1/6 in 494 ms"),
        ("16:02:05.300", 401, "LK1 reconnect attempt 1: peer found during the back-off after 1 failed connection(s): "
                              + back.format(491)),
        ("16:02:05.400", 401, "LK1 reconnect attempt 1: connect failed"),
        ("16:02:05.401", 401, "LK1 reconnect attempt 2/6 in 902 ms"),
        ("16:02:05.402", 401, "LK1 reconnect attempt 2: connect failed"),
        ("16:02:05.403", 401, "LK1 reconnect attempt 3/6 in 1749 ms"),
        ("16:02:05.404", 401, "LK1 reconnect attempt 3: connect failed"),
        ("16:02:05.405", 401, "LK1 reconnect attempt 4/6 in 3032 ms"),
        ("16:02:05.500", 401, "LK1 reconnect attempt 4: peer found during the back-off after 4 failed connection(s): "
                              + back.format(3032)),
        ("16:02:10.000", 401, "LK1 reconnect attempt 6: peer found during the back-off after 6 failed connection(s): "
                              + back.format(8657)),
        ("16:02:10.001", 401, "LK1 reconnect attempt 6: connect failed"),
        ("16:02:10.002", 401, "LK1 RECONNECTING -> DISCONNECTED on reconnectExhausted"),
        ("16:02:10.003", 401, "LK1 DISCONNECTED -> DISCOVERING on startDiscovery"),
        ("16:02:12.000", 401, "LK1 AUTHENTICATING -> NEGOTIATING on authenticated"),
        ("16:02:12.100", 401, "LK1 NEGOTIATING -> READY on negotiated"),
        ("16:02:12.101", 401, "LK1 READY v1.1 send_limit=66560 B authenticated session=1"),
        ("16:04:00.000", 401, "LK1 READY -> RECONNECTING on linkLost"),
        ("16:04:00.001", 401, "LK1 reconnect attempt 2/6 in 800 ms"),
        ("16:04:02.000", 401, "LK1 AUTHENTICATING -> NEGOTIATING on authenticated"),
        ("16:04:02.100", 401, "LK1 NEGOTIATING -> READY on negotiated"),
        ("16:04:02.200", 401, "LK1 state READY"),
        # 'READY -> RECONNECTING' lost; the next state's own line does not show READY held (no later 'since') ...
        ("16:06:30.000", 401, "LK1 state RECONNECTING"),
        # ... and the next chain line comes after the state's end.
        ("16:07:00.000", 401, "LK1 RECONNECTING -> AUTHENTICATING on reconnectSucceeded"),
        # B9#2: the same pid again; the first captured transition leaves the attempt number unknown (no gap at 2) ...
        ("16:12:00.000", 401, "LK1 process start: app=background protected_data=yes"),
        ("16:12:02.000", 401, "LK1 CONNECTING -> RECONNECTING on timeout"),
        ("16:12:03.000", 401, "LK1 reconnect attempt 2/6 in 900 ms"),
        ("16:12:05.000", 401, "LK1 reconnect attempt 2: connect failed"),
        ("16:12:05.001", 401, "LK1 reconnect attempt 3/6 in 1700 ms"),
        # ... the exhaustion lost: out of DISCONNECTED the number is 0, so a first captured attempt 2 is a gap ...
        ("16:12:20.000", 401, "LK1 DISCONNECTED -> DISCOVERING on startDiscovery"),
        ("16:12:21.000", 401, "LK1 DISCOVERING -> CONNECTING on peerFound"),
        ("16:12:21.001", 401, "LK1 CONNECTING -> RECONNECTING on failed(SimCompanionProtocol.LinkPhase.connect)"),
        ("16:12:21.300", 401, "LK1 reconnect attempt 2/6 in 1000 ms"),
        # ... and into DISCONNECTED too, also when the line out of it is lost ...
        ("16:12:40.000", 401, "LK1 RECONNECTING -> DISCONNECTED on reconnectExhausted"),
        ("16:12:45.000", 401, "LK1 DISCOVERING -> CONNECTING on peerFound"),
        ("16:12:45.001", 401, "LK1 CONNECTING -> RECONNECTING on failed(SimCompanionProtocol.LinkPhase.connect)"),
        ("16:12:45.300", 401, "LK1 reconnect attempt 2/6 in 1000 ms"),
        # ... no READY: lines lost between 16:12:45.300 and 16:15:05 may lie before the RESTORE step (16:15:00) ...
        ("16:15:05.000", 401, "LK1 AUTHENTICATING -> NEGOTIATING on authenticated"),
        ("16:15:05.100", 401, "LK1 NEGOTIATING -> READY on negotiated"),
        ("16:15:05.200", 401, "LK1 state READY"),
        # ... lines lost after 16:15:05.200 lie after it.
        ("16:15:08.000", 401, "LK1 RECONNECTING -> AUTHENTICATING on reconnectSucceeded"),
        # B9#3, another process: ended by the owner at the first unlock, no READY and no RESTORE step.
        ("16:22:00.000", 402, "LK1 process start: app=background protected_data=no"),
        ("16:22:00.500", 402, "LK1 DISCONNECTED -> DISCOVERING on startDiscovery"),
        ("16:22:30.000", 402, "LK1 AUTHENTICATING -> NEGOTIATING on authenticated"),
    ]
    gw_rows = [("16:02:11.000", "central connected (connection 1)"),
               ("16:02:12.000", "LK1 READY v1.1 send_limit=66560 B authenticated session=1"),
               ("16:04:00.000", "central disconnected")]
    P = "Dec  5 {} SimCompanion(SimCompanion.debug.dylib)[{}] <Notice>: {}"
    with tempfile.TemporaryDirectory() as d:
        r = _write(d, "\n".join(P.format(t, pid, x) for t, pid, x in io_rows) + "\n", _lines(G, gw_rows), act)
    b9, b9b, b9c = r["states"]
    neg = "AUTHENTICATING -> NEGOTIATING on authenticated"
    succeeded = "RECONNECTING -> AUTHENTICATING on reconnectSucceeded"

    def g(since, at, after_state, nxt):
        return {"since": since, "at": at, "after_state": after_state, "next": nxt}
    outside = g("15:58:00.000", "15:59:00.000", "AUTHENTICATING", "NEGOTIATING -> READY on negotiated")
    assert r["capture_line_gaps_outside_states"] == [outside], r["capture_line_gaps_outside_states"]
    setup_gap = g("16:00:10.000", "16:00:20.000", "RECONNECTING", neg)
    lost_attempt = g("16:02:05.500", "16:02:10.000", "RECONNECTING (attempt 4)", "reconnect attempt 6")
    before_unlock = g("16:02:10.003", "16:02:12.000", "DISCOVERING", neg)
    after_ready = [g("16:04:00.000", "16:04:00.001", "RECONNECTING (attempt 0)", "reconnect attempt 2"),
                   g("16:04:00.001", "16:04:02.000", "RECONNECTING", neg)]
    after_end = g("16:04:02.200", "16:07:00.000", "READY", succeeded)
    assert b9["capture_line_gaps"] == [setup_gap, lost_attempt, before_unlock, *after_ready, after_end], \
        b9["capture_line_gaps"]
    ir = b9["iphone_restart"]
    assert ir["first_authenticated_ready"]["at"] == "16:02:12.101", ir["first_authenticated_ready"]
    assert ir["first_authenticated_ready"]["after_first_unlock_s"] == -7.9, ir["first_authenticated_ready"]
    assert ir["capture_line_gaps_before_ready"]["gaps"] == [lost_attempt, before_unlock], ir
    assert "the lock-screen step" in ir["capture_line_gaps_before_ready"]["basis"], ir
    before_step = [g("16:12:05.001", "16:12:20.000", "RECONNECTING", "DISCONNECTED -> DISCOVERING on startDiscovery"),
                   g("16:12:21.001", "16:12:21.300", "RECONNECTING (attempt 0)", "reconnect attempt 2"),
                   g("16:12:40.000", "16:12:45.000", "DISCONNECTED", "DISCOVERING -> CONNECTING on peerFound"),
                   g("16:12:45.001", "16:12:45.300", "RECONNECTING (attempt 0)", "reconnect attempt 2")]
    over_step = g("16:12:45.300", "16:15:05.000", "RECONNECTING", neg)
    after_step = g("16:15:05.200", "16:15:08.000", "READY", succeeded)
    assert b9b["capture_line_gaps"] == [*before_step, over_step, after_step], b9b["capture_line_gaps"]
    assert b9b["iphone_restart"]["first_authenticated_ready"] is None, b9b["iphone_restart"]
    assert b9b["iphone_restart"]["capture_line_gaps_before_ready"]["gaps"] == [*before_step, over_step], b9b
    first_unlock_skipped = [g("16:22:00.500", "16:22:30.000", "DISCOVERING", neg)]
    assert b9c["ended_by_the_owner"] == "first unlock" and b9c["capture_line_gaps"] == first_unlock_skipped, b9c
    ir = b9c["iphone_restart"]
    assert ir["restore_step_shown"] is None and ir["first_authenticated_ready"] is None, ir
    assert ir["capture_line_gaps_before_ready"]["gaps"] == first_unlock_skipped, ir
    assert "whole attempt lost" in r["capture_line_gaps_basis"], r["capture_line_gaps_basis"]
    assert "lie between the two" in r["capture_line_gaps_basis"], r["capture_line_gaps_basis"]


def _self_test_attempt_line_gaps():
    """capture_line_gaps on the attempt lines alone, with the lines of EV-B04-BG-3 (synthetic times): only the
    back-off's own line ('reconnect attempt N/6 in M ms') moves the number, so another attempt line with a number other
    than the last captured one means at least that attempt's back-off line was lost; the gap's since is the last chain
    line (not a later 'LK1 state' line); a complete sequence with a late attempt timer gives no gap."""
    back = "connecting, the connect starts when the back-off ends, in {} ms"
    rows = [
        # B9#1 11:53:25-11:53:46 (ios-bg.txt 107-126): attempt 3's end and 'attempt 4/6' lost.
        (10.000, "1", "LK1 NEGOTIATING -> RECONNECTING on linkLost"),
        (10.001, "1", "LK1 reconnect attempt 2/6 in 775 ms"),
        (10.002, "1", "LK1 state RECONNECTING"),
        (11.000, "1", "LK1 reconnect attempt 2: connect failed"),
        (11.001, "1", "LK1 reconnect attempt 3/6 in 1975 ms"),
        (16.000, "1", "LK1 link up: service discovery and subscribing within 10000 ms"),
        (22.000, "1", "LK1 reconnect attempt 4: peer found during the back-off after 4 failed connection(s): "
                      + back.format(1481)),
        (23.000, "1", "LK1 reconnect attempt 4: connect failed"),
        (23.001, "1", "LK1 reconnect attempt 5/6 in 7003 ms"),
        # B9#1 11:54:07-11:54:14 (163-187): attempt 2's end with 'attempt 3/6', then 'attempt 4/6' lost.
        (40.000, "2", "LK1 READY -> RECONNECTING on linkLost"),
        (40.001, "2", "LK1 reconnect attempt 1/6 in 432 ms"),
        (40.002, "2", "LK1 state RECONNECTING"),
        (42.000, "2", "LK1 RECONNECTING -> AUTHENTICATING on reconnectSucceeded"),
        (42.001, "2", "LK1 AUTHENTICATING -> RECONNECTING on linkLost"),
        (42.002, "2", "LK1 reconnect attempt 2/6 in 821 ms"),
        (42.003, "2", "LK1 state RECONNECTING"),
        (44.000, "2", "LK1 reconnect attempt 3: connect failed"),
        (46.000, "2", "LK1 reconnect attempt 4: peer found during the back-off after 3 failed connection(s): "
                      + back.format(830)),
        (46.001, "2", "LK1 reconnect attempt 4: connect failed"),
        (46.002, "2", "LK1 reconnect attempt 5/6 in 7080 ms"),
        # B9#2 12:26:26-12:26:28 (300-315): attempt 5's outcome and 'attempt 6/6' lost.
        (60.000, "3", "LK1 reconnect attempt 4/6 in 4707 ms"),
        (60.001, "3", "LK1 reconnect attempt 4: peer found during the back-off after 4 failed connection(s): "
                      + back.format(4707)),
        (60.200, "3", "LK1 reconnect attempt 4: connect failed"),
        (60.201, "3", "LK1 reconnect attempt 5/6 in 7260 ms"),
        (61.000, "3", "LK1 reconnect attempt 5: peer found during the back-off after 5 failed connection(s): "
                      + back.format(6622)),
        (61.700, "3", "LK1 reconnect attempt 6: peer found during the back-off after 6 failed connection(s): "
                      + back.format(12152)),
        (61.701, "3", "LK1 reconnect attempt 6: connect failed"),
        (61.702, "3", "LK1 RECONNECTING -> DISCONNECTED on reconnectExhausted"),
        # After READY the number is 0: an attempt 1 line without its back-off line is a gap.
        (80.000, "4", "LK1 READY -> RECONNECTING on linkLost"),
        (80.500, "4", "LK1 reconnect attempt 1: peer found during the back-off, the attempt starts now"),
        # A complete sequence (as B9#2 284-305) with a late attempt timer: no gap.
        (90.000, "5", "LK1 CONNECTING -> RECONNECTING on failed(SimCompanionProtocol.LinkPhase.connect)"),
        (90.001, "5", "LK1 reconnect attempt 1/6 in 524 ms"),
        (90.002, "5", "LK1 state RECONNECTING"),
        (90.003, "5", "LK1 reconnect attempt 1: peer found during the back-off after 1 failed connection(s): "
                      + back.format(524)),
        (90.004, "5", "LK1 reconnect attempt 1: connect failed"),
        (90.005, "5", "LK1 reconnect attempt 2/6 in 1074 ms"),
        (99.000, "5", "LK1 reconnect attempt 2: timer ran 12000 ms late: this side was paused, the attempt continues"),
        (99.001, "5", "LK1 reconnect attempt 2: attempt timed out"),
        (99.002, "5", "LK1 reconnect attempt 3/6 in 1907 ms"),
    ]
    got = [g for _, _, g in capture_line_gaps(rows)]
    want = [{"since": hms(11.001), "at": hms(22.0), "after_state": "RECONNECTING (attempt 3)",
             "next": "reconnect attempt 4"},
            {"since": hms(42.002), "at": hms(44.0), "after_state": "RECONNECTING (attempt 2)",
             "next": "reconnect attempt 3"},
            {"since": hms(44.0), "at": hms(46.0), "after_state": "RECONNECTING (attempt 3)",
             "next": "reconnect attempt 4"},
            {"since": hms(61.0), "at": hms(61.7), "after_state": "RECONNECTING (attempt 5)",
             "next": "reconnect attempt 6"},
            {"since": hms(80.0), "at": hms(80.5), "after_state": "RECONNECTING (attempt 0)",
             "next": "reconnect attempt 1"}]
    assert got == want, got
    assert [(s, t) for s, t, _ in capture_line_gaps(rows)] == [(11.001, 22.0), (42.002, 44.0), (44.0, 46.0),
                                                               (61.0, 61.7), (80.0, 80.5)]


def _self_test():
    _self_test_old_format()
    _self_test_20261205_like()
    _self_test_new_format()
    _self_test_step_skipped()
    _self_test_pending_work()
    _self_test_restored_connect_ended()
    _self_test_restart_verdict()
    _self_test_restart_round4()
    _self_test_front_in_an_older_log()
    _self_test_echo_start_before_lk1()
    _self_test_capture_and_two_sided()
    _self_test_two_sided_rules()
    _self_test_capture_line_gap_rules()
    _self_test_attempt_line_gaps()
    _self_test_capture_check()
    _self_test_ios_filter()
    print("self-test: OK (report version 2: an acknowledged event without a captured receipt is received null with "
          "its basis, events_capture_lost, first_event_acked, capture_line_gaps from the app's transition and attempt "
          "lines per process (also before the READY, never in the verdict), the first READY both phones reached and a "
          "one-sided READY apart with the verdict on the first iPhone READY, the clock tolerance, the app place bound "
          "by the two-sided READY; each rule of the gateway's READY interval alone (disconnecting the central, adapter "
          "off, a transition out of READY or DEGRADED, the next central connected; DEGRADED kept; from the central's "
          "connection, from the gateway's READY without one, open without a later gateway line, the tolerance before "
          "its start), a one-sided READY after the two-sided one, an occurrence without gateway lines; the gaps' "
          "stretches (since and at) by overlap with their windows (the SETUP step, the lock-screen step before the "
          "logged first unlock or to the state's end when the owner ended it there, the READY, the RESTORE step) and the "
          "gaps outside every state, since moved by the app's own state line, a pid reused after a process start, a "
          "line captured twice, a lost attempt by its number (0 again into or out of READY and DISCONNECTED, unknown "
          "after a chain start) and an attempt line without its back-off line, a late timer kept; --capture-check and "
          "the run's capture note (the Pong of the event's own seq, another state's note); the iPhone relay's awk "
          "filter with per-minute counts and the heartbeat of a one-line relay; "
          "B0 baseline, B1-B3, B10 boot ordering (a skipped boot start is not one), sent/queued and acked/not acknowledged lines (both "
          "missed-Pong forms), duplicate key, unauthenticated cases; a 20261205-125741-like log set in the older format; "
          "setup lines, the trigger after the restore (delivered, missing, skipped, off), B4/B11/B12 adapter lines, a "
          "stopped gateway that reconnects before Start (failed check), timed B9 twice and B13, capture notes; a "
          "state ended by the owner at its first unlock or gateway back; B9/B13 pass signal (READY before the RESTORE "
          "step) with the iPhone's FOUND, paced connects, refreshes and link up, a restored connect that ended before "
          "link up (its own outcome, either ending), null when the app was opened first "
          "or only the gateway's READY or an event shows the session; round 4: DIAG1 or the refresh alone as the app "
          "on screen, a background line, relay gaps after the first unlock and the restart gap's tail, the owner's "
          "READY at SETUP, a later READY after the step, gateway SYNTH lines, an unauthenticated receipt, a pass read "
          "through the restart gap, scans and the gateway's advertising starts; round 5: the owner's opening in an "
          "earlier process after the restart (null), an older log without the lock-screen step; B12 from the LK1 "
          "session start after an LT1 echo start, 45 rejections and a second Stop (EV-B04-BG-2), the echo start reported apart; synthetic "
          "lines only)")


def main():
    if sys.argv[1:] == ["--self-test"]:
        _self_test()
        return 0
    if sys.argv[1:2] == ["--capture-check"]:
        if len(sys.argv) != 4:
            print(__doc__.split("\n\n")[1])
            return 2
        line = capture_check(sys.argv[2], sys.argv[3])
        if line:
            print(line)
        return 0
    if len(sys.argv) != 3:
        print(__doc__.split("\n\n")[1])
        return 2
    r = report(sys.argv[1], sys.argv[2])
    print(json.dumps(r, indent=1))
    return 0 if all(r["checks"].values()) else 1


if __name__ == "__main__":
    sys.exit(main())
