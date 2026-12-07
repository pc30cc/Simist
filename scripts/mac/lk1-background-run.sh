#!/bin/zsh
# ADR-0009 device run with the owner: the companion's link in the background, locked, and after the process ends, one
# state at a time, with debug synthetic test events from the gateway (never an SMS or a call). NOT run by WS-B (no Mac,
# no phones); the coordinator runs it with the owner.
#
#   scripts/mac/lk1-background-run.sh [--states B1,B2,...] [--silences "60 300 900"] [--no-restore-trigger] [--list]
#
# Before: both phones paired (authenticated LK1 session READY before this script starts: the owner never opens the iPhone
# app at a SETUP step to check it), debug builds of WS-B (this commit or later) installed, the
# iPhone's "Allow test-event notifications (debug)" button tapped once by the owner, and capture-lt1.sh capturing
# (lt1-current names the stamp) with a window long enough for the states chosen (B9 alone takes about 25 min with the
# default silences; the capture keeps running across an iPhone restart). The script:
#   - waits for the owner at every manual step (Enter), and asks what the owner saw;
#   - never locks a screen and never sends a key event or any command to the iPhone; the owner does all iPhone actions;
#   - triggers synthetic events on the gateway only, over adb, after each configured silence and once more after the
#     owner's RESTORE step (the "new event after recovery"; --no-restore-trigger turns that one off):
#     am start --activity-single-top -n …/…MainActivity --ei sc_synthetic_event 1
#     This brings the gateway's activity to the front: the run measures the iPhone's background behaviour, not the
#     gateway's own (the lifecycle run S1/S2 did that). It never starts a gateway session. In B10 the gateway's session
#     must have started from BootReceiver before the first trigger (the report checks the order);
#   - B0 (iPhone app on screen) is the baseline: its delays estimate the cross-device clock skew for the report;
#   - B4, B11, B12 are the gateway's own Bluetooth off/on (device run 20261205-125741 finding F1): with the iPhone
#     connected, with no iPhone connected, and with the gateway app stopped while its Bluetooth is off (B4, B11 and B12
#     use one 60 s silence, whatever --silences says; B4 and B11 keep the gateway's Bluetooth off through it, from the
#     SETUP step to the RESTORE step, so they differ only by whether a central was connected at off);
#   - B9 and B13 restart the iPhone with a timed first unlock: the owner presses Enter when the lock screen shows after
#     the boot, the script counts 120 s, then asks for the one first unlock (finding F5); B13 has the gateway out of
#     range across the restart and brought back after the first unlock;
#   - a state may be given more than once (--states B9,B9,B9): each run of it is its own occurrence in the report;
#   - writes time-stamped lines to lk1-bg-$STAMP.log next to the capture logs ("Bn setup <state>" when the SETUP step is
#     shown, "Bn start <state>", "Bn trigger after Ns silence rc=R", "Bn owner: …", "Bn restore step shown" when the
#     RESTORE step is shown (the time the owner is told to open the app in B9/B13), "Bn restore done", "Bn trigger
#     after restore rc=R", "Bn owner (after restore): …", for B9/B13 "Bn iPhone lock screen after boot (owner)" and "Bn
#     iPhone first unlock (owner)", for B13 "Bn gateway back next to the iPhone (owner)" (its arrival: it may have
#     reconnected on the way, once in range; the report takes the gateway's own first "central connected" as the
#     reconnect), "Bn end"); lk1-background-report.py
#     LOG_DIR STAMP cuts the run by these lines;
#   - an "s" at a step inside a state (B9/B13 FIRST UNLOCK, B13 GATEWAY BACK, B10's gateway unlock) ends that state
#     ("Bn <step> skipped by the owner: state ended", then "Bn end"): no step that did not happen is logged as done;
#   - input typed before a prompt shows (a second Enter during the 120 s count or a silence) is thrown away, so only an
#     answer typed at the prompt counts;
#   - 15 s after each trigger, before its question, a capture check (lk1-background-report.py --capture-check, finding
#     F13 of EV-B04-BG-3): when the gateway's probe Pong came for the event but the iPhone capture has no 'LK1 SYNTH
#     recv' for it, a "Bn capture: …" line and a note for the coordinator only (do not tell the owner before the
#     answer). A note only: the run, its questions and their timing do not change, and nothing restarts the capture.
# Nothing here installs, removes or pairs anything; no key, QR or pairing state is read or written; no identifier of a
# phone is read or logged. Exit codes: 0 done, 2 usage, 3 BLOCKED (no capture / no adb device), 4 the owner stopped the run.
emulate -L zsh
set -u
HERE=${0:A:h}   # here, not in a function: zsh's $0 inside a function is the function's name
OUT=~/simist-work/logs
ADB=~/Library/Android/sdk/platform-tools/adb
PKG=com.example.simcompanion.gateway.dev
ACT=$PKG/com.example.simcompanion.gateway.MainActivity
UNLOCK_AFTER=120   # B9/B13: seconds from the lock screen after the boot to the first unlock

typeset -A TITLE SETUP RESTORE EXPECT SILENCE_FOR
TITLE=(
  B0 "baseline: iPhone app open on screen"
  B1 "iPhone app in the background, screen on"
  B2 "iPhone locked"
  B3 "gateway carried out of range, then back"
  B4 "gateway Bluetooth off, then on (its quick settings)"
  B5 "iPhone Bluetooth off, then on (Settings)"
  B6 "iPhone Bluetooth off, then on (Control Center)"
  B7 "process ended from a debug button (TN3115 crash row)"
  B8 "iPhone app force quit"
  B9 "iPhone restart"
  B10 "gateway restart"
  B11 "gateway Bluetooth off, then on, with no iPhone connected"
  B12 "gateway Stop pressed while its Bluetooth is off, Bluetooth on, then Start"
  B13 "iPhone restart with the gateway out of range; gateway back after the first unlock"
)
SETUP=(
  B0 "On the iPhone: open the SIM Companion app on the session tab and keep it on screen (READY shown)."
  B1 "On the iPhone: open the app, wait for READY, then swipe up to the home screen (screen stays on)."
  B2 "On the iPhone: open the app, wait for READY, then press the side button to lock it. Leave it locked."
  B3 "Carry the gateway phone out of range (about 30 m or behind walls; unplug its USB cable if needed) and stay there. Leave the iPhone locked in place. Do not touch the gateway's Bluetooth."
  B4 "On the iPhone: open the app, wait for READY, then lock it with the side button and leave it locked. Then turn the GATEWAY's Bluetooth off in its quick settings and leave it off (until the RESTORE step). Leave both phones where they are."
  B5 "On the iPhone: open the app, wait for READY, go to the home screen, then turn Bluetooth off in Settings > Bluetooth. Lock the iPhone."
  B6 "On the iPhone: open the app, wait for READY, go to the home screen, then turn Bluetooth off with the Control Center button. Lock the iPhone."
  B7 "On the iPhone: open the app, wait for READY, open Commands (development screen), tap 'End the process (debug: …)'. Lock the iPhone. Do not open the app again."
  B8 "On the iPhone: open the app, wait for READY, then force quit it (app switcher, swipe it up). Lock the iPhone."
  B9 "Do not open the app now to check it (it is READY from before). Restart the iPhone (side + volume, slide to power off, then on). Do NOT unlock it yet and do not open the app. Press Enter as soon as the iPhone shows its lock screen after the boot; the script then counts ${UNLOCK_AFTER} s and asks you for the first unlock."
  B10 "Nothing on the iPhone (leave it locked, app in the background). Do NOT open the gateway app at any point in this state. The script reboots the GATEWAY over adb after you press Enter (only the gateway)."
  B11 "On the iPhone: open the app on the session tab, wait for READY, then tap Stop on that tab (next to Start; do NOT tap Unpair in the Pairing section below them: since d46febd it first asks for a confirmation, and if that question appears by mistake, tap 'Keep pairing', never the red 'Unpair' in it). The iPhone's session ends: nothing on the iPhone connects or scans; its Bluetooth stays on. Keep the app on screen (if Auto-Lock locks the iPhone later, leave it). Wait about 15 s. Then turn the GATEWAY's Bluetooth off in its quick settings and leave it off (until the RESTORE step, as in B4). Do not tap Start on the iPhone yet."
  B12 "On the iPhone: open the app on the session tab, wait for READY and keep the app on screen for the whole state. On the GATEWAY: turn its Bluetooth off in its quick settings; then, with Bluetooth still off, open the gateway app's link test tab and tap Stop (in the row with the two Start buttons; do NOT tap Unpair in the Pairing card below that row: since d46febd it first asks 'Unpair the iPhone?', and if that question appears by mistake, tap 'Keep pairing', never 'Unpair' in it); then turn its Bluetooth on again. Do not tap any Start button on either phone."
  B13 "Carry the GATEWAY out of range (about 30 m or behind walls; unplug its USB cable if needed) and leave it there, its Bluetooth on and its app as it is. Back at the iPhone: restart it (side + volume, slide to power off, then on). Do NOT unlock it yet and do not open the app. Press Enter as soon as the iPhone shows its lock screen after the boot; the script then counts ${UNLOCK_AFTER} s, asks you for the first unlock, and then asks you to bring the gateway back."
)
RESTORE=(
  B0 "Nothing to restore."
  B1 "Nothing to restore (leave the app in the background) or open it if you want to see its screen."
  B2 "Unlock the iPhone (do not open the app yet)."
  B3 "Carry the gateway back next to the iPhone (plug its USB cable into the Mac again if you unplugged it), then wait about 60 s."
  B4 "Turn the gateway's Bluetooth on again in its quick settings, then wait about 60 s."
  B5 "Turn Bluetooth on again in Settings > Bluetooth, then wait about 60 s."
  B6 "Turn Bluetooth on again with the Control Center button, then wait about 60 s."
  B7 "Open the app from the home screen (a person's launch), wait for READY."
  B8 "Open the app from the home screen (a person's launch), wait for READY."
  B9 "Unlock the iPhone, open the app from the home screen (a person's launch) and wait for READY."
  B10 "Wait about 60 s more; now you may open the gateway app to look."
  B11 "Turn the GATEWAY's Bluetooth on again in its quick settings and wait about 60 s (as in B4; nothing connects, the iPhone's session is stopped). Then on the iPhone (unlock it if Auto-Lock locked it): tap Start on the session tab (not Unpair) and wait for READY; keep the app on screen."
  B12 "In the gateway app's link test tab tap 'Start LK1 session' (NOT 'Start': that one is the unauthenticated LT1 echo test, which a paired gateway refuses and greys out since c8770c7 unless a debug build was launched with the opt-in sc_link_unauthenticated; and NOT Unpair in the Pairing card below that row), then wait about 60 s with the iPhone app still on screen. Only if the echo test ran anyway (a gateway build older than c8770c7, or launched with that opt-in): tap Stop, then 'Start LK1 session'; then on the iPhone swipe up to the home screen and open the app again (each handshake rejected against the echo test delays the iPhone's next connect, up to 300 s, and from the 12th in a row on that gateway it passes the gateway over for 5 minutes at a time while it keeps scanning; while the app stays on screen that is not reset, and opening the app again resets it; the session screen shows it under the phase), wait for READY, and tell the coordinator: that B12 is void and is repeated."
  B13 "Unlock the iPhone, open the app from the home screen (a person's launch) and wait for READY."
)
EXPECT=(
  B0 "Events arrive at once and a notification shows (the iPhone shows it in front too); the delays here are the per-run baseline of the cross-device clock skew."
  B1 "ADR-0009: link stays up; events arrive while the app is suspended; a notification shows."
  B2 "ADR-0009: as B1, on the lock screen."
  B3 "Link lost while away (the gateway's probe of the trigger misses or the LE link drops); reconnect with a new RECONNECT handshake when back, without opening the app (background scan); the event after the restore arrives."
  B4 "The gateway's Bluetooth stays off from the SETUP step to the RESTORE step: the one 60 s silence with its trigger and question, about 1.5 min, as long as in B11, which differs only by having no central connected at off. Link lost at once: the gateway logs 'adapter off: link lost, GATT server closed (central=yes)'; at ON 'adapter on: GATT server opened again' (or '... (attempt N of 4)' after 'adapter on: GATT server not opened (...), next attempt in ... ms'), then 'advertising service'; the locked iPhone reconnects with a new RECONNECT handshake without opening the app, and the event after the restore arrives. Silence events while the gateway's Bluetooth is off are refused. 'adapter on: GATT server not opened (...): Stop/Start is the manual recovery' means the gateway gave up (F1 not fixed on this phone)."
  B5 "TN3115 'Bluetooth power toggled: No (note 2)' for a terminated app; an app still in memory gets the power-on update and scans again. Observation."
  B6 "TN3115 'Control Center Bluetooth button toggled: Yes (note 5)'; for a non-AccessorySetupKit app on iOS 26+ this is what the run measures."
  B7 "TN3115 'App crashed: Yes': iOS relaunches the app in the background for its Bluetooth events (pending scan/connect). Reported as a debug-button process end, not a system memory termination."
  B8 "TN3115 'App Force Quit by the user: No (note 5)': not relaunched for Bluetooth; events do not arrive until the person opens the app."
  B9 "TN3115 'Device restarted: Yes (note 4)': relaunch for Bluetooth events only after the first unlock. Pass: an authenticated READY before the RESTORE step, that is before you are asked to open the app (the report's iphone_restart.ready_before_restore_step, one per occurrence, summarised in iphone_restart_pass). F5 of run 20261205-125741, as corrected in review: the app found the gateway in the background, but its connect stayed pending without completing, at least about 20 s and most likely about 38 s until the app was opened (an inference: the capture has no line for the back-off's scan); the 10 s CONNECTING timeout did not end it. So the absence of a CONNECTING timeout is no criterion (this build has no deadline before the link is up; the report lists such timeouts as a diagnostic). Observation: the report gives lock screen -> first unlock -> first process start -> gateway found, connects issued (with any start delay) and what ended each, refreshes of a pending connect, first link up -> first authenticated READY -> first event; its scans give each BLE SCANNING -> BLE FOUND or BLE CONNECTING delay of a fresh background scan (a refreshed connect starts at the scan's first report, with no FOUND line; the delay tells the two readings of F5 apart), and gateway_advertising the gateway's advertising restarts next to the connects (whether a connect aimed at an advertisement that had just stopped is UNKNOWN, ADR-0009). At the RESTORE step note whether 'LK1 app front' (or '... (became active)') and 'pending connect refreshed (asked by the app)' follow DIAG1's app-active line (LINK.md 5.1 UNKNOWN). Do not open the app before the RESTORE step: a READY after the app came to the front, or after a capture gap past the first unlock, is not judged (null); a READY lost in the capture's restart gap is read through it only with an authenticated background event before the step (the reason says so). Planned three times (--states B9,B9,B9): B9 passes only with three true occurrences and B13 true; any false fails it; a null is repeated (one more B9), never counted."
  B10 "Gateway BootReceiver starts the session service after the first unlock ('start: after boot …') before any trigger; the iPhone reconnects with a new handshake."
  B11 "No central at off: 'adapter off: link lost, GATT server closed (central=no)' (central=yes means the iPhone was still connected: setup not met). The gateway's Bluetooth stays off as long as in B4 (the one 60 s silence, from the SETUP step to the RESTORE step), so B4 and B11 differ only by the central. At ON (the RESTORE step) 'adapter on: GATT server opened again' (or '(attempt N of 4)'), then 'advertising service' on its own before the iPhone's Start, never 'advertising not started: Bluetooth is OFF' after ON. Silence events are refused (the iPhone's session is stopped). After Start on the iPhone: central connected, a new RECONNECT handshake, READY, and the event after the restore arrives with the app on screen. The iPhone's Stop button is used rather than its Bluetooth switch: it ends the central without changing the iPhone's Bluetooth (no TN3115 power-toggle row), nothing on the iPhone scans or connects while the gateway's adapter goes off and on, and with the app on screen the reconnect after Start measures the gateway's recovery only, not iOS background rules."
  B12 "'adapter off: link lost, GATT server closed (central=yes)', then 'stopped'. Bluetooth on while stopped: nothing (no 'adapter on: ...' line, no 'advertising service', no central, no READY; the report fails a check if the gateway logs one of these between 'stopped' and its next 'start: GATT server ...'). The silence event is refused ('SYNTH refused: no LK1 session running': the adb trigger never starts a session). After 'Start LK1 session': 'start: GATT server, LK1 session ...', 'advertising service', central connected, a new RECONNECT handshake, READY; only the event after the restore (after Start) is expected to arrive. The iPhone app stays on screen, so its scan runs all the time and would connect at once to a gateway that advertised while stopped. If the echo test ran first (since c8770c7 only on a gateway launched with the debug opt-in sc_link_unauthenticated: a paired gateway refuses it otherwise), the iPhone's rejection back-off (LINK.md 5.1) delays this READY by up to 300 s, or after 12 rejections passes the gateway over until the app is opened again: see RESTORE; such a B12 is void."
  B13 "As B9, but no gateway is in range when iOS may relaunch the app: its service-filtered scan must stay pending and connect when the gateway is back, without opening the app (no deadline before the link is up). Pass as in B9: an authenticated READY before the RESTORE step (ready_before_restore_step), not the absence of a CONNECTING timeout. Observation: the report adds gateway back -> first authenticated READY and the gateway's own first central, and the BLE SCANNING -> BLE FOUND or BLE CONNECTING delay of a fresh background scan (scans). Do not open the app before the RESTORE step: a READY after the app came to the front is not judged (null)."
)
# One short silence instead of the run's list: these states hold no session during the silence (B4 and B11: the
# gateway's Bluetooth is off, and in B11 the iPhone's session is stopped too; B12: the gateway app is stopped), so the
# silence events are expected to be refused. B4 and B11 keep the gateway's Bluetooth off for the same time (this
# silence, its trigger and its question): with the run's default list B4 was off about 22 min against 10 s in B11, so a
# difference after ON could not be put down to the central alone (finding F1).
SILENCE_FOR=(
  B4 "60"
  B11 "60"
  B12 "60"
)
ORDER=(B0 B1 B2 B3 B4 B11 B12 B5 B6 B7 B8 B9 B13 B10)
SILENCES="60 300 900"
STATES=""
RESTORE_TRIGGER=1

while (( $# )); do
  case $1 in
    --states) STATES=${2:?}; shift 2 ;;
    --silences) SILENCES=${2:?}; shift 2 ;;
    --no-restore-trigger) RESTORE_TRIGGER=0; shift ;;
    --list) for b in $ORDER; do print "$b  ${TITLE[$b]}${SILENCE_FOR[$b]:+  (silence ${SILENCE_FOR[$b]} s)}"; done; exit 0 ;;
    *) print "usage: $0 [--states B1,B2,...] [--silences \"60 300 900\"] [--no-restore-trigger] [--list]"; exit 2 ;;
  esac
done
[[ -n $STATES ]] && ORDER=(${(s:,:)STATES})
for b in $ORDER; do [[ -n ${TITLE[$b]:-} ]] || { print "unknown state $b"; exit 2; }; done
for s in ${=SILENCES} ${=SILENCE_FOR}; do [[ $s == <-> ]] || { print "silences must be seconds: $s"; exit 2; }; done

[[ -f $OUT/lt1-current ]] || { print "BLOCKED: no capture (start scripts/mac/capture-lt1.sh first)"; exit 3; }
pgrep -f "logcat -v time.*-s SCLinkTest" > /dev/null || { print "BLOCKED: capture-lt1.sh is not capturing the gateway"; exit 3; }
$ADB get-state > /dev/null 2>&1 || { print "BLOCKED: no gateway on adb"; exit 3; }
STAMP=$(cat $OUT/lt1-current)
LOG=$OUT/lk1-bg-$STAMP.log

ts() { python3 -c 'import datetime; print(datetime.datetime.now().strftime("%H:%M:%S.%f")[:-3])'; }
act() { print -r -- "$(ts) $1" >> $LOG; print -r -- "$1"; }
# Throw away whole lines typed before the prompt (zsh `read -t 0` reads only what is already there: a line from a
# terminal, which in its normal mode is ready only after Enter, or from a pipe); at most 100, so an endless producer
# on stdin cannot hold the run here.
drain_input() { local junk i; for i in {1..100}; do read -t 0 -r junk || break; done; }
owner() {
  local answer
  drain_input
  print -n -- "$1 [Enter = done, s = skip this state, q = stop the run] "
  read -r answer
  case $answer in q) act "$2 owner stopped the run"; exit 4 ;; s) return 1 ;; *) return 0 ;; esac
}
ask() {
  local answer
  drain_input
  print -n -- "$2 (y/n) "
  read -r answer
  act "$1 owner: $2 -> ${answer:-?}"
}
# The question after the restore trigger: its own line, so the report never mixes it with the silence questions.
ask_after_restore() {
  local answer
  drain_input
  print -n -- "$2 (y/n) "
  read -r answer
  act "$1 owner (after restore): $2 -> ${answer:-?}"
}
trigger() {
  $ADB shell am start --activity-single-top -n $ACT --ei sc_synthetic_event 1 > /dev/null 2>&1
  act "$1 trigger after $2 s silence rc=$?"
}
restore_trigger() {
  $ADB shell am start --activity-single-top -n $ACT --ei sc_synthetic_event 1 > /dev/null 2>&1
  act "$1 trigger after restore rc=$?"
}
gw_wait_boot() {
  $ADB wait-for-device
  for i in {1..90}; do
    [[ $($ADB shell getprop sys.boot_completed 2>/dev/null | tr -d '\r') == 1 ]] && break
    sleep 2
  done
  act "$1 gateway sys.boot_completed=$($ADB shell getprop sys.boot_completed 2>/dev/null | tr -d '\r') gateway_clock=$($ADB shell date +%H:%M:%S 2>/dev/null | tr -d '\r')"
}
# Bounded wait (60 s) for the gateway on adb, e.g. after it was carried away with its USB cable unplugged (B3, B13).
gw_online() {
  local i
  for i in {1..30}; do
    [[ $($ADB get-state 2>/dev/null) == device ]] && return 0
    (( i == 1 )) && print "   waiting up to 60 s for the gateway on adb (plug its USB cable into the Mac) ..."
    sleep 2
  done
  act "$1 gateway not on adb after 60 s"
  return 1
}
# F13 of EV-B04-BG-3: the gateway logged the probe Pong after the last trigger's event, the iPhone capture has no
# receipt line for it. Prints the report's line for the coordinator and logs it ("Bn capture: …", the report's
# capture_checks); prints nothing when there is nothing to say. Never fails the run and never waits on the phones.
capture_check() {
  local r
  r=$(python3 -I $HERE/lk1-background-report.py --capture-check $OUT $STAMP 2>/dev/null) || { print '   (capture check unavailable)'; return 0; }
  [[ -n $r ]] || return 0
  print '   NOTE (coordinator only: do not tell the owner before the answer):'
  act "$1 capture: $r"
}
# B9/B13: the owner pressed Enter when the lock screen showed after the boot (the SETUP step); count, then the first unlock.
# Returns 1 when the owner skipped the first unlock (the state then ends; nothing is logged as unlocked).
iphone_first_unlock() {
  local r
  act "$1 iPhone lock screen after boot (owner)"
  act "$1 waiting $UNLOCK_AFTER s before the first unlock"
  for (( r = UNLOCK_AFTER; r > 0; r -= 10 )); do
    print -n -- "\r   first unlock in $r s   "
    sleep $(( r < 10 ? r : 10 ))
  done
  print
  owner "   FIRST UNLOCK: unlock the iPhone now (Face ID or passcode) and press Enter at once; then lock it again with the side button. Do not open the app." $1 || {
    act "$1 first unlock skipped by the owner: state ended"; return 1; }
  act "$1 iPhone first unlock (owner)"
}

act "background run start silences=[${SILENCES}] states=[${ORDER}] restore_trigger=$( (( RESTORE_TRIGGER )) && print on || print off)"
for b in $ORDER; do
  print; print "== $b: ${TITLE[$b]}"; print "   expected: ${EXPECT[$b]}"
  act "$b setup ${TITLE[$b]}"
  owner "   SETUP: ${SETUP[$b]}" $b || { act "$b skipped by the owner"; continue; }
  act "$b start ${TITLE[$b]}"
  case $b in
    B10)
      act "$b gateway adb reboot"
      $ADB reboot
      gw_wait_boot $b
      if ! owner "   Unlock the GATEWAY once (first unlock after boot), then lock it again. Do NOT open the gateway app." $b; then
        act "$b gateway unlock skipped by the owner: state ended"; act "$b end"; continue
      fi
      act "$b owner: gateway unlocked once after boot gateway_clock=$($ADB shell date +%H:%M:%S 2>/dev/null | tr -d '\r')"
      ;;
    B9|B13)
      iphone_first_unlock $b || { act "$b end"; continue; }
      if [[ $b == B13 ]]; then
        if ! owner "   GATEWAY BACK: carry the gateway back next to the iPhone now (plug its USB cable into the Mac again if you unplugged it) and press Enter when it is there (the time logged is its arrival; it may reconnect on the way, as soon as it is in range)." $b; then
          act "$b gateway back skipped by the owner: state ended"; act "$b end"; continue
        fi
        act "$b gateway back next to the iPhone (owner)"
        gw_online $b || true
      fi
      ;;
  esac
  silences=${SILENCE_FOR[$b]:-$SILENCES}
  for s in ${=silences}; do
    act "$b waiting $s s of silence"
    sleep $s
    trigger $b $s
    sleep 15
    capture_check $b
    ask $b "Did a 'Test event' notification show on the iPhone within 15 s?"
  done
  act "$b restore step shown"
  if owner "   RESTORE: ${RESTORE[$b]}" $b; then
    act "$b restore done"
    if (( RESTORE_TRIGGER )); then
      gw_online $b || true
      restore_trigger $b
      sleep 15
      capture_check $b
      ask_after_restore $b "Did a 'Test event' notification show on the iPhone within 15 s?"
    fi
  else
    act "$b restore skipped by the owner"
  fi
  act "$b end"
done
act "background run end"
print "done: scripts/mac/lk1-background-report.py $OUT $STAMP"
