#!/bin/zsh
# ADR-0009 device run with the owner: the companion's link in the background, locked, and after the process ends, one
# state at a time, with debug synthetic test events from the gateway (never an SMS or a call). NOT run by WS-B (no Mac,
# no phones); the coordinator runs it with the owner.
#
#   scripts/mac/lk1-background-run.sh [--states B1,B2,...] [--silences "60 300 900"] [--list]
#
# Before: both phones paired (authenticated LK1 session READY), debug builds of WS-B (a53e3f5 or later) installed, the
# iPhone's "Allow test-event notifications (debug)" button tapped once by the owner, and capture-lt1.sh capturing
# (lt1-current names the stamp). The script:
#   - waits for the owner at every manual step (Enter), and asks what the owner saw;
#   - never locks a screen and never sends a key event or any command to the iPhone; the owner does all iPhone actions;
#   - triggers synthetic events on the gateway only, over adb, after each configured silence:
#     am start --activity-single-top -n …/…MainActivity --ei sc_synthetic_event 1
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
  B1 "iPhone app in the background, screen on"
  B2 "iPhone locked"
  B3 "gateway out of range, then back"
  B4 "iPhone Bluetooth off, then on"
  B5 "iPhone app force quit"
  B6 "iPhone restart"
  B7 "gateway restart"
)
SETUP=(
  B1 "On the iPhone: open the SIM Companion app, wait for READY, then swipe up to the home screen (screen stays on)."
  B2 "On the iPhone: open the app, wait for READY, then press the side button to lock it. Leave it locked."
  B3 "Take the gateway phone out of range (walk away with it, about 30 m or behind walls), OR turn the gateway's Bluetooth off in its quick settings. Leave the iPhone locked in place."
  B4 "On the iPhone: open the app, wait for READY, go to the home screen, then turn Bluetooth off in Settings > Bluetooth (not Control Center)."
  B5 "On the iPhone: open the app, wait for READY, then force quit it (app switcher, swipe it up). Lock the iPhone."
  B6 "Restart the iPhone (side + volume, slide to power off, then on). Unlock it once after it starts (first unlock), then lock it again. Do not open the app."
  B7 "Nothing on the iPhone (leave it locked, app in the background). The script reboots the GATEWAY over adb after you press Enter (only the gateway)."
)
RESTORE=(
  B1 "Nothing to restore (leave the app in the background) or open it if you want to see its screen."
  B2 "Unlock the iPhone (do not open the app yet)."
  B3 "Bring the gateway back next to the iPhone / turn its Bluetooth on again, then wait about 60 s."
  B4 "Turn Bluetooth on again in Settings > Bluetooth, then wait about 60 s."
  B5 "Open the app from the home screen (a person's launch), wait for READY."
  B6 "Nothing; after this state open the app once and check it shows READY."
  B7 "After the gateway restarted and was unlocked once, wait about 60 s."
)
EXPECT=(
  B1 "ADR-0009: link stays up; events arrive while the app is suspended; a notification shows."
  B2 "ADR-0009: as B1, on the lock screen."
  B3 "Link lost while away; reconnect with a new RECONNECT handshake when back, without opening the app (background scan)."
  B4 "Link lost; after Bluetooth is on again, reconnect with a new handshake (system relaunch rules apply)."
  B5 "TN3115: a force-quit app is NOT relaunched for Bluetooth; events do not arrive until the person opens the app."
  B6 "iOS 26+: relaunch after restart may need AccessorySetupKit (TN3115 note 5) — observation only."
  B7 "Gateway BootReceiver starts the session service after the first unlock (start: after boot …); the iPhone reconnects."
)
ORDER=(B1 B2 B3 B4 B5 B6 B7)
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
  act "$1 gateway sys.boot_completed=$($ADB shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')"
}

act "background run start silences=[${SILENCES}] states=[${ORDER}]"
for b in $ORDER; do
  print; print "== $b: ${TITLE[$b]}"; print "   expected: ${EXPECT[$b]}"
  owner "   SETUP: ${SETUP[$b]}" $b || { act "$b skipped by the owner"; continue; }
  act "$b start ${TITLE[$b]}"
  if [[ $b == B7 ]]; then
    act "$b gateway adb reboot"
    $ADB reboot
    gw_wait_boot $b
    owner "   Unlock the GATEWAY once (first unlock after boot), then lock it again." $b || true
    act "$b owner: gateway unlocked once after boot"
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
