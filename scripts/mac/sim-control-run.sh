#!/bin/zsh
# SIM-CONTROL-1 (docs/lab/SIM-CONTROL-1.md): the first real-SIM run of the catalogue commands over the authenticated
# link (WS-C). The gateway's router (gateway/command) runs the WS-T executors; the iPhone's development command screen
# ("Command test (development)" under the LK1 session tab) builds the commands. Every step that needs a hand on a phone
# is done by a PERSON: the owner on the two test phones, the consenting participant on the other handset. The script
# only prints the step, waits for Enter, and time-stamps it; it never taps, never sends a key event, never locks or
# turns off a screen and never dials or sends anything itself.
#
#   C0  SIM status: the owner taps "Refresh status": a device_status with >= 1 SIM reaches the iPhone.
#   S1  SMS to the consenting line, sent once from the iPhone: SUBMITTED, SENT_REPORTED; DELIVERY_REPORTED when the
#       network returns a report (an absent report is not a failure); the participant receives exactly one message.
#   X1  the owner taps "X1" (the S1 operation again, same id): the gateway answers duplicate, sends nothing; the
#       participant still has exactly one message.
#   X2  more than 35 s into the session the owner taps "X2" (an SMS command stamped at the session start): REFUSED
#       COMMAND_EXPIRED, nothing sent; the participant receives nothing.
#   S2  the participant sends one SMS to the gateway's SIM: an sms_event reaches the iPhone.
#   C1  outgoing call placed from the iPhone, answered by the participant, ended from the iPhone.
#   C2  outgoing call placed from the iPhone, answered and then ended by the participant.
#   C3  incoming call (the participant calls) answered from the iPhone; then HOLD, UNHOLD, one DTMF digit, END there.
#   C4  incoming call rejected from the iPhone.
#   C5  missed call: the participant calls and hangs up before anyone answers.
#   E1  emergency number: HOST ONLY. Never dialled, never typed into a test phone (CommandRouterTest
#       anEmergencyNumberIsRefusedWithoutDialing, CallCommandsTest); this run only records that.
#
# Usage: SC_TEST_LINE=<the consenting line's number> sim-control-run.sh [CASES...]   (default: all, in the order above)
# Needs: capture-lt1.sh capturing (its STAMP in logs/lt1-current), both apps built at the WS-C commit or later, the
# phones paired and the LK1 session READY (authenticated), the gateway holding the default phone app role and the SMS /
# phone permissions, a test SIM in the gateway, and the participant's written consent (SIM-CONTROL-1.md section 2).
# The consenting line's number is read from SC_TEST_LINE only to log a keyed tag of it (which line was used; see
# line_hash: its key stays on this Mac); the number is never printed or written. Gateway lines of the tags SC-CMD and
# SC-TEL go to sim-cmd-android-$STAMP.log, actions and the persons' answers to sim-control-$STAMP.log. Check with:
# sim-control-report.py LOG_DIR STAMP
OUT=~/simist-work/logs
ADB=~/Library/Android/sdk/platform-tools/adb
PKG=com.example.simcompanion.gateway.dev
[[ -n ${SC_TEST_LINE:-} ]] || { print -u2 "SC_TEST_LINE is not set (the consenting participant's number)"; exit 2; }
[[ -f $OUT/lt1-current ]] || { print -u2 "no capture running (logs/lt1-current missing): start capture-lt1.sh first"; exit 3; }
STAMP=$(cat $OUT/lt1-current)
LOG=$OUT/sim-control-$STAMP.log
CMDLOG=$OUT/sim-cmd-android-$STAMP.log
# zsh does not split ${@:-a b} into words: the default list must be a list (capture 20261206-192916 ran no case).
# scripts/check-sim-control-cases.sh checks this line under zsh.
if (( $# )); then CASES=("$@"); else CASES=(C0 S1 X1 X2 S2 C1 C2 C3 C4 C5 E1); fi

ts() { python3 -c 'import datetime; print(datetime.datetime.now().strftime("%H:%M:%S.%f")[:-3])'; }
act() { print -r -- "$(ts) $1" >> $LOG; }
# The consenting line's tag (keyed): HMAC-SHA256 of the number's digits and "+" under a key that never leaves this Mac,
# 8 hex digits written as two groups of four (so the tag never reads as a run of 7 digits in the report's privacy scan).
# A plain hash of a phone number is no protection: trying every number of a country reverses it (spec §23).
# Without the key nobody can test a guessed number against the tag. The key: ~/simist-work/.sc-line-key, 32 random
# bytes as hex, made on first use with the umask at 077 (mode 600); a key file that others can read is refused. Neither
# the key nor the number is ever printed. scripts/check-sim-control-cases.sh runs this function alone, with a
# temporary HOME and a fictional number (never in CI with a real number).
line_hash() {
  ( umask 077
    SC_LINE_KEY=$HOME/simist-work/.sc-line-key python3 -I -c '
import hmac, os, re, secrets, stat, sys
path = os.environ["SC_LINE_KEY"]
if not os.path.exists(path):
    with open(path, "x") as f:
        f.write(secrets.token_hex(32) + "\n")
if stat.S_IMODE(os.stat(path).st_mode) & 0o077:
    sys.exit("the line key file can be read by others: chmod 600 it (or remove it: a new key gives new tags)")
with open(path) as f:
    text = f.read().strip()
try:
    key = bytes.fromhex(text)
except ValueError:
    key = b""
number = re.sub(r"[^0-9+]", "", os.environ.get("SC_TEST_LINE", ""))
if len(key) != 32 or not number:
    sys.exit("no tag: the line key file does not hold 32 bytes as hex, or SC_TEST_LINE has no digits")
d = hmac.new(key, number.encode(), "sha256").hexdigest()
print(d[:4] + "-" + d[4:8])' )
}
screen() {
  local k
  k=$($ADB shell 'dumpsys window | grep -m1 -oE "isKeyguardShowing=[a-z]+"' 2>/dev/null | tr -d '\r')
  act "gateway screen: $k"
}
holds_dialer() {
  local h
  h=$($ADB shell cmd role get-role-holders android.app.role.DIALER 2>/dev/null | tr -d '\r')
  [[ $h == *$PKG* ]] && act "gateway holds the dialer role: yes" || act "gateway holds the dialer role: no"
}
# step CASE TEXT: print what a person does now, wait for Enter (s + Enter skips the case).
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
# ask CASE KEY QUESTION: a yes/no answer from a person, logged as "CASE person KEY=yes|no".
ask() {
  local c=$1 k=$2 r
  shift 2
  while true; do
    read -r "r?[$c] $* (y/n) "
    case $r in
      y*|Y*) act "$c person $k=yes"; return 0 ;;
      n*|N*) act "$c person $k=no"; return 0 ;;
    esac
  done
}
pause() { act "$1 waiting $2 s for the gateway's answers"; sleep $2; }

# The line's tag first: without it nothing starts (no logcat, no log line).
TAG=$(line_hash) || { print -u2 "no consenting line tag (see the message above): nothing was started"; exit 3; }

# The gateway's command and telephony lines, from now on only (never the old buffer: it may hold other runs).
since=$(date '+%m-%d %H:%M:%S.000')
$ADB logcat -v time -T "$since" -s SC-CMD:I SC-TEL:I >> $CMDLOG 2>&1 &
LOGCAT=$!
trap 'kill $LOGCAT 2>/dev/null' EXIT INT TERM

act "SIM-CONTROL-1 begins (capture $STAMP, consenting line tag (keyed) $TAG, cases ${CASES[*]})"
screen
holds_dialer
print -r -- "SIM-CONTROL-1: the owner works the two test phones, the participant the other handset."
print -r -- "Type the consenting line's number into the iPhone's command screen yourself; this script never shows it."

for c in $CASES; do
  act "$c start"
  case $c in
    C0)
      step C0 "iPhone: LK1 session tab > Command test (development) > Refresh status." && pause C0 5
      ;;
    S1)
      step S1 "iPhone: type the consenting line's number and a short made-up text (no personal content), tap 'Send SMS once'." &&
        { pause S1 60; ask S1 received_one "Participant: exactly one new message from the test SIM arrived?"; }
      ;;
    X1)
      step X1 "iPhone: tap 'X1: send the newest operation again (same id)' (the newest operation must be S1's SMS)." &&
        { pause X1 30; ask X1 still_one "Participant: still exactly one message from S1 (no second copy)?"; }
      ;;
    X2)
      step X2 "Wait until the session has been READY for more than 35 s, then on the iPhone tap 'X2: send a stale SMS command'." &&
        { pause X2 30; ask X2 none_received "Participant: NO new message arrived?"; }
      ;;
    S2)
      step S2 "Participant: send one short made-up SMS to the gateway's SIM." &&
        { pause S2 20; ask S2 iphone_shows "Owner: the iPhone's command screen counted a new message (sms_event)?"; }
      ;;
    C1)
      step C1 "iPhone: tap 'Place call' to the consenting line. Participant: answer. Then iPhone: tap END." &&
        { pause C1 5; ask C1 ended_both "Both: the call connected and ended on both handsets?"; }
      ;;
    C2)
      step C2 "iPhone: tap 'Place call' to the consenting line. Participant: answer, talk briefly, then hang up." &&
        { pause C2 5; ask C2 ended_both "Both: the call connected and ended on both handsets?"; }
      ;;
    C3)
      step C3 "Participant: call the gateway's SIM. iPhone: tap ANSWER, then HOLD, UNHOLD, 'DTMF 1', END (wait a few s between)." &&
        { pause C3 5; ask C3 heard_tone "Participant: a key tone was heard during the call (if not sure: n)?"; }
      ;;
    C4)
      step C4 "Participant: call the gateway's SIM. iPhone: tap REJECT while it rings." &&
        { pause C4 5; ask C4 rejected "Participant: the call was rejected / went to busy or voicemail?"; }
      ;;
    C5)
      step C5 "Participant: call the gateway's SIM and hang up after 2-3 rings. Nobody answers." && pause C5 10
      ;;
    E1)
      act "E1 HOST_ONLY: never dialled on a phone (CommandRouterTest.anEmergencyNumberIsRefusedWithoutDialing)"
      ;;
    *)
      act "$c unknown case: ignored"
      ;;
  esac
  act "$c end"
done
screen
act "SIM-CONTROL-1 ends"
print -r -- "done: check with sim-control-report.py $OUT $STAMP"
