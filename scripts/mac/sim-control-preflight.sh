#!/bin/zsh
# SIM-CONTROL-0 (docs/lab/SIM-CONTROL-1.md section 7): a pre-flight of the catalogue commands over the authenticated
# link on the two test phones, WITHOUT a SIM, before SIM-CONTROL-1. It costs nothing and needs no participant: with
# no active SIM both gateway executors refuse an SMS or a call at their SIM selection (SIM_UNAVAILABLE), or earlier
# when a permission is missing (PERMISSION_MISSING), before any platform send or dial API is called
# (SmsSender.submit, CallCommands: stale -> permission -> emergency check -> SimSelection -> placeCall).
# Every step that needs a hand on a phone is done by the OWNER; the script only prints the step, waits for Enter and
# time-stamps it. It never taps, never sends a key event, never locks or turns off a screen, never grants a permission
# or role, and never dials or sends anything itself.
#
#   (guard) the gateway reports no SIM (getprop gsm.sim.state: every slot ABSENT); otherwise the script stops (exit 4):
#           with a SIM the run is SIM-CONTROL-1 and needs the participant's consent.
#   N0  "Refresh status": a device_status with 0 SIMs reaches the iPhone.
#   N1  "Send SMS once" to the fictional number +1 202 555 0123 (NANP 555-01xx, reserved for fiction): refused at the
#       gateway (SIM_UNAVAILABLE; PERMISSION_MISSING if SEND_SMS is not granted), nothing submitted.
#   N2  "X1" (the same operation again): answered as a replay, nothing submitted.
#   N3  "X2" (a command stamped at the session start, > 35 s into the session): refused STALE_COMMAND.
#   N4  "Place call" to the same fictional number: refused (SIM_UNAVAILABLE; PERMISSION_MISSING if CALL_PHONE is not
#       granted), no call observed.
#
# Usage: sim-control-preflight.sh [CASES...]   (default: N0 N1 N2 N3 N4)
# Needs: capture-lt1.sh capturing (its STAMP in logs/lt1-current), both apps built at the WS-C commit or later, the
# phones paired and the LK1 session READY (authenticated), no SIM in the gateway.
# Check with: sim-control-preflight-report.py LOG_DIR STAMP
OUT=~/simist-work/logs
ADB=~/Library/Android/sdk/platform-tools/adb
PKG=com.example.simcompanion.gateway.dev
FICTIONAL="+1 202 555 0123"
[[ -f $OUT/lt1-current ]] || { print -u2 "no capture running (logs/lt1-current missing): start capture-lt1.sh first"; exit 3; }
STAMP=$(cat $OUT/lt1-current)
LOG=$OUT/sim-control-$STAMP.log
CMDLOG=$OUT/sim-cmd-android-$STAMP.log
# zsh does not split ${@:-a b} into words: the default list must be a list (scripts/check-sim-control-cases.sh).
if (( $# )); then CASES=("$@"); else CASES=(N0 N1 N2 N3 N4); fi

ts() { python3 -c 'import datetime; print(datetime.datetime.now().strftime("%H:%M:%S.%f")[:-3])'; }
act() { print -r -- "$(ts) $1" >> $LOG; }

# Guard: no SIM. Every slot must read ABSENT; anything else (READY, LOADED, PIN_REQUIRED, NOT_READY, unknown) stops.
simstate=$($ADB shell getprop gsm.sim.state 2>/dev/null | tr -d '\r')
act "SIM-CONTROL-0 guard: gsm.sim.state=${simstate:-unreadable}"
slots=(${(s:,:)simstate})
rest=(${slots:#ABSENT})
if (( ${#slots} == 0 || ${#rest} > 0 )); then
  print -u2 "the gateway does not report every SIM slot ABSENT (gsm.sim.state=${simstate:-unreadable}): not a pre-flight"
  act "SIM-CONTROL-0 stopped: a SIM slot is not ABSENT"
  exit 4
fi

holds_dialer() {
  local h
  h=$($ADB shell cmd role get-role-holders android.app.role.DIALER 2>/dev/null | tr -d '\r')
  [[ $h == *$PKG* ]] && act "gateway holds the dialer role: yes" || act "gateway holds the dialer role: no"
}
step() {
  local c=$1 r
  shift
  print -r -- ""
  print -r -- "[$c] $*"
  read -r "r?[$c] press Enter when done (s + Enter: skip this case) "
  if [[ $r == s* ]]; then act "$c skipped by the person"; return 1; fi
  act "$c step done: $*"
  return 0
}
pause() { act "$1 waiting $2 s for the gateway's answers"; sleep $2; }

since=$(date '+%m-%d %H:%M:%S.000')
$ADB logcat -v time -T "$since" -s SC-CMD:I SC-TEL:I >> $CMDLOG 2>&1 &
LOGCAT=$!
trap 'kill $LOGCAT 2>/dev/null' EXIT INT TERM

act "SIM-CONTROL-0 begins (capture $STAMP, no SIM, fictional destination, cases ${CASES[*]})"
holds_dialer
print -r -- "SIM-CONTROL-0 (no SIM): the owner works the two test phones; nothing can be sent or dialled."

for c in $CASES; do
  act "$c start"
  case $c in
    N0) step N0 "iPhone: LK1 session tab > Command test (development) > Refresh status." && pause N0 5 ;;
    N1) step N1 "iPhone: type the fictional number $FICTIONAL and the text 'preflight', tap 'Send SMS once'." && pause N1 10 ;;
    N2) step N2 "iPhone: tap 'X1: send the newest operation again (same id)' (the newest operation must be N1's SMS)." && pause N2 10 ;;
    N3) step N3 "Wait until the session has been READY for more than 35 s, then on the iPhone tap 'X2: send a stale SMS command'." && pause N3 10 ;;
    N4) step N4 "iPhone: with the fictional number $FICTIONAL still typed, tap 'Place call'." && pause N4 10 ;;
    *) act "$c unknown case: ignored" ;;
  esac
  act "$c end"
done
act "SIM-CONTROL-0 ends"
print -r -- "Done. Check: sim-control-preflight-report.py $OUT $STAMP"
