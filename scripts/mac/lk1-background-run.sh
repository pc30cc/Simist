#!/bin/zsh
# ADR-0009 device run with the owner: the companion's link in the background, locked, and after the process ends, one
# state at a time, with debug synthetic test events from the gateway (never an SMS or a call). NOT run by WS-B (no Mac,
# no phones); the coordinator runs it with the owner.
#
#   scripts/mac/lk1-background-run.sh [--states B1,B2,...] [--silences "60 300 900"] [--list]
#
# Before: both phones paired (authenticated LK1 session READY), debug builds of WS-B (this commit or later) installed, the
# iPhone's "Allow test-event notifications (debug)" button tapped once by the owner, and capture-lt1.sh capturing
# (lt1-current names the stamp). The script:
#   - waits for the owner at every manual step (Enter), and asks what the owner saw;
#   - never locks a screen and never sends a key event or any command to the iPhone; the owner does all iPhone actions;
#   - triggers synthetic events on the gateway only, over adb, after each configured silence:
#     am start --activity-single-top -n …/…MainActivity --ei sc_synthetic_event 1
#     This brings the gateway's activity to the front: the run measures the iPhone's background behaviour, not the
#     gateway's own (the lifecycle run S1/S2 did that). In B10 the gateway's session must have started from
#     BootReceiver before the first trigger (the report checks the order);
#   - B0 (iPhone app on screen) is the baseline: its delays estimate the cross-device clock skew for the report;
#   - writes time-stamped lines to lk1-bg-$STAMP.log next to the capture logs ("Bn start <state>", "Bn trigger after
#     Ns silence", "Bn owner: …", "Bn end"); lk1-background-report.py LOG_DIR STAMP cuts the run by these lines.
# Nothing here installs, removes or pairs anything; no key, QR or pairing state is read or written. Exit codes: 0 done,
# 2 usage, 3 BLOCKED (no capture / no adb device), 4 the owner stopped the run.
emulate -L zsh
set -u
OUT=~/simist-work/logs
ADB=~/Library/Android/sdk/platform-tools/adb
PKG=com.example.simcompanion.gateway.dev
ACT=$PKG/com.example.simcompanion.gateway.MainActivity

typeset -A TITLE SETUP RESTORE EXPECT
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
)
SETUP=(
  B0 "On the iPhone: open the SIM Companion app on the session tab and keep it on screen (READY shown)."
  B1 "On the iPhone: open the app, wait for READY, then swipe up to the home screen (screen stays on)."
  B2 "On the iPhone: open the app, wait for READY, then press the side button to lock it. Leave it locked."
  B3 "Carry the gateway phone out of range (about 30 m or behind walls) and stay there. Leave the iPhone locked in place. Do not touch the gateway's Bluetooth."
  B4 "Turn the GATEWAY's Bluetooth off in its quick settings. Leave both phones where they are; the iPhone stays locked."
  B5 "On the iPhone: open the app, wait for READY, go to the home screen, then turn Bluetooth off in Settings > Bluetooth. Lock the iPhone."
  B6 "On the iPhone: open the app, wait for READY, go to the home screen, then turn Bluetooth off with the Control Center button. Lock the iPhone."
  B7 "On the iPhone: open the app, wait for READY, open Commands (development screen), tap 'End the process (debug: …)'. Lock the iPhone. Do not open the app again."
  B8 "On the iPhone: open the app, wait for READY, then force quit it (app switcher, swipe it up). Lock the iPhone."
  B9 "Restart the iPhone (side + volume, slide to power off, then on). Unlock it once after it starts (first unlock), then lock it again. Do not open the app."
  B10 "Nothing on the iPhone (leave it locked, app in the background). Do NOT open the gateway app at any point in this state. The script reboots the GATEWAY over adb after you press Enter (only the gateway)."
)
RESTORE=(
  B0 "Nothing to restore."
  B1 "Nothing to restore (leave the app in the background) or open it if you want to see its screen."
  B2 "Unlock the iPhone (do not open the app yet)."
  B3 "Carry the gateway back next to the iPhone, then wait about 60 s."
  B4 "Turn the gateway's Bluetooth on again in its quick settings, then wait about 60 s."
  B5 "Turn Bluetooth on again in Settings > Bluetooth, then wait about 60 s."
  B6 "Turn Bluetooth on again with the Control Center button, then wait about 60 s."
  B7 "Open the app from the home screen (a person's launch), wait for READY."
  B8 "Open the app from the home screen (a person's launch), wait for READY."
  B9 "Nothing; after this state open the app once and check it shows READY."
  B10 "Wait about 60 s more; now you may open the gateway app to look."
)
EXPECT=(
  B0 "Events arrive at once and a notification shows (the iPhone shows it in front too); the delays here are the per-run baseline of the cross-device clock skew."
  B1 "ADR-0009: link stays up; events arrive while the app is suspended; a notification shows."
  B2 "ADR-0009: as B1, on the lock screen."
  B3 "Link lost while away (the gateway's probe of the trigger misses or the LE link drops); reconnect with a new RECONNECT handshake when back, without opening the app (background scan)."
  B4 "Link lost (the gateway's GATT server stops); reconnect with a new handshake when its Bluetooth is back, without opening the app."
  B5 "TN3115 'Bluetooth power toggled: No (note 2)' for a terminated app; an app still in memory gets the power-on update and scans again. Observation."
  B6 "TN3115 'Control Center Bluetooth button toggled: Yes (note 5)'; for a non-AccessorySetupKit app on iOS 26+ this is what the run measures."
  B7 "TN3115 'App crashed: Yes': iOS relaunches the app in the background for its Bluetooth events (pending scan/connect). Reported as a debug-button process end, not a system memory termination."
  B8 "TN3115 'App Force Quit by the user: No (note 5)': not relaunched for Bluetooth; events do not arrive until the person opens the app."
  B9 "TN3115 'Device restarted: Yes (note 4)': relaunch for Bluetooth events only after the first unlock. Observation."
  B10 "Gateway BootReceiver starts the session service after the first unlock ('start: after boot …') before any trigger; the iPhone reconnects with a new handshake."
)
ORDER=(B0 B1 B2 B3 B4 B5 B6 B7 B8 B9 B10)
SILENCES="60 300 900"
STATES=""

while (( $# )); do
  case $1 in
    --states) STATES=${2:?}; shift 2 ;;
    --silences) SILENCES=${2:?}; shift 2 ;;
    --list) for b in $ORDER; do print "$b  ${TITLE[$b]}"; done; exit 0 ;;
    *) print "usage: $0 [--states B1,B2,...] [--silences \"60 300 900\"] [--list]"; exit 2 ;;
  esac
done
[[ -n $STATES ]] && ORDER=(${(s:,:)STATES})
for b in $ORDER; do [[ -n ${TITLE[$b]:-} ]] || { print "unknown state $b"; exit 2; }; done
for s in ${=SILENCES}; do [[ $s == <-> ]] || { print "silences must be seconds: $s"; exit 2; }; done

[[ -f $OUT/lt1-current ]] || { print "BLOCKED: no capture (start scripts/mac/capture-lt1.sh first)"; exit 3; }
pgrep -f "logcat -v time.*-s SCLinkTest" > /dev/null || { print "BLOCKED: capture-lt1.sh is not capturing the gateway"; exit 3; }
$ADB get-state > /dev/null 2>&1 || { print "BLOCKED: no gateway on adb"; exit 3; }
STAMP=$(cat $OUT/lt1-current)
LOG=$OUT/lk1-bg-$STAMP.log

ts() { python3 -c 'import datetime; print(datetime.datetime.now().strftime("%H:%M:%S.%f")[:-3])'; }
act() { print -r -- "$(ts) $1" >> $LOG; print -r -- "$1"; }
owner() {
  local answer
  print -n -- "$1 [Enter = done, s = skip this state, q = stop the run] "
  read -r answer
  case $answer in q) act "$2 owner stopped the run"; exit 4 ;; s) return 1 ;; *) return 0 ;; esac
}
ask() {
  local answer
  print -n -- "$2 (y/n) "
  read -r answer
  act "$1 owner: $2 -> ${answer:-?}"
}
trigger() {
  $ADB shell am start --activity-single-top -n $ACT --ei sc_synthetic_event 1 > /dev/null 2>&1
  act "$1 trigger after $2 s silence rc=$?"
}
gw_wait_boot() {
  $ADB wait-for-device
  for i in {1..90}; do
    [[ $($ADB shell getprop sys.boot_completed 2>/dev/null | tr -d '\r') == 1 ]] && break
    sleep 2
  done
  act "$1 gateway sys.boot_completed=$($ADB shell getprop sys.boot_completed 2>/dev/null | tr -d '\r') gateway_clock=$($ADB shell date +%H:%M:%S 2>/dev/null | tr -d '\r')"
}

act "background run start silences=[${SILENCES}] states=[${ORDER}]"
for b in $ORDER; do
  print; print "== $b: ${TITLE[$b]}"; print "   expected: ${EXPECT[$b]}"
  owner "   SETUP: ${SETUP[$b]}" $b || { act "$b skipped by the owner"; continue; }
  act "$b start ${TITLE[$b]}"
  if [[ $b == B10 ]]; then
    act "$b gateway adb reboot"
    $ADB reboot
    gw_wait_boot $b
    owner "   Unlock the GATEWAY once (first unlock after boot), then lock it again. Do NOT open the gateway app." $b || true
    act "$b owner: gateway unlocked once after boot gateway_clock=$($ADB shell date +%H:%M:%S 2>/dev/null | tr -d '\r')"
  fi
  for s in ${=SILENCES}; do
    act "$b waiting $s s of silence"
    sleep $s
    trigger $b $s
    sleep 15
    ask $b "Did a 'Test event' notification show on the iPhone within 15 s?"
  done
  owner "   RESTORE: ${RESTORE[$b]}" $b || true
  act "$b end"
done
act "background run end"
print "done: scripts/mac/lk1-background-report.py $OUT $STAMP"
