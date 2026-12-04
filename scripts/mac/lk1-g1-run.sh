#!/bin/zsh
# The G1 device run of the open items in docs/GATES.md (G1, tests_not_executed 1 and 2), WITH THE OWNER: a person
# pairs the phones by the QR alone, then the current main's key lifetime is checked on the phones: the stored private
# key read for each handshake (6c7285f), the replay probe (a sealed record sent twice must be refused) and the session
# renewal (D19 item 4, LINK.md 5.1). Run while capture-lt1.sh is capturing, with both apps built from a commit that has
# `replayLastRecordForTest` (debug builds). Check it with lk1-g1-report.py LOG_DIR STAMP.
#
#   P0  both apps start unpaired: the gateway restarted with its Unpair and a pairing window open (its QR on its
#       screen), the iPhone relaunched with its own unpair and no scan: it starts no session. P0 ends as soon as the
#       iPhone has logged "not started", so a quick scan is counted in P1.
#   P1  the PERSON scans the gateway's QR with the iPhone app's camera (Pair, scan). Nobody presses a confirmation
#       button and nothing is sent by this script while it waits (up to 180 s for PAIRED in the iPhone's log): one
#       PAIRING to READY, both PENDING_LOCAL_CONSENT -> PAIRED at key confirmation.
#   P2  both apps restarted from their stored trust: RECONNECT to READY on the private keys read per handshake; no
#       "could not be read" line.
#   P3  replay probe: the iPhone relaunched with -sc_replay_probe_after_pongs 5: after its 5th Pong it sends its last
#       sealed record once more. Expected: the gateway logs "record failed authentication" and drops the session, the
#       iPhone reconnects (RECONNECT, session 2), no Pong is answered twice ("unexpected pong" never logged).
#   P4  renewal: the iPhone relaunched with -sc_session_max_age_ms 60000 for 200 s: at least two renewals (Close
#       SHUTDOWN from the iPhone, new RECONNECT to READY each time), never a PAIRING, never a failed handshake.
#   P5  the iPhone relaunched with no argument: READY with the default lifetime (1 hour). The phones stay PAIRED.
#
# --keep-pairing (first argument): the phones are already paired by a person (e.g. by hand, TEST_RESULTS #135) and the
# pairing is kept: P0 and P1 are skipped (logged as skipped), the run starts at P2. Check with
# `lk1-g1-report.py LOG_DIR STAMP --from P2`.
#
# The QR is read by the person's camera only: this script takes no screenshot and never sees the QR text; the last
# step counts the QR prefix in the logs (must be 0). Never locks or turns off a screen and sends no key event. It
# force-stops and restarts both apps and changes their pairing (P0): only in a session agreed with the owner, while
# the owner is at the phones. The iPhone's devicectl id is read from logs/.dev17 and never printed.
emulate -L zsh
set -u
OUT=~/simist-work/logs
ADB=~/Library/Android/sdk/platform-tools/adb
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
DEV=$(cat $OUT/.dev17)
PKG=com.example.simcompanion.gateway.dev
ACT=$PKG/com.example.simcompanion.gateway.MainActivity
APP=com.example.simcompanion.companion.dev
STAMP=$(cat $OUT/lt1-current)
LOG=$OUT/lk1-g1-$STAMP.log
IOSLOG=$OUT/lt1-ios-$STAMP.log

ts() { python3 -c 'import datetime; print(datetime.datetime.now().strftime("%H:%M:%S.%f")[:-3])'; }
act() { print -r -- "$(ts) $1" >> $LOG; }

gw() { # gw LABEL EXTRAS...: an intent to the running gateway activity (onNewIntent), or its start
  local label=$1; shift
  $ADB shell am start --activity-single-top -n $ACT "$@" > /dev/null 2>&1
  act "$label gateway intent ($*) rc=$?"
}
gw_restart() { # gw_restart LABEL EXTRAS...
  $ADB shell am force-stop $PKG
  act "$1 gateway force-stop"
  sleep 3
  gw "$@"
}
ios() { # ios LABEL ARGS...: relaunch the iPhone app in session mode with debug arguments
  local label=$1; shift
  xcrun devicectl device process launch --device "$DEV" --terminate-existing $APP -- -sc_link_mode session "$@" \
    > /dev/null 2>&1
  act "$label iPhone launched${*:+ ($*)} rc=$?"
}
screen() {
  local k
  k=$($ADB shell 'dumpsys window | grep -m1 -oE "isKeyguardShowing=[a-z]+"' 2>/dev/null | tr -d '\r')
  act "gateway screen: $k"
}

KEEP=0
[[ ${1:-} == --keep-pairing ]] && KEEP=1
act "G1 device run begins (capture $STAMP)"
(( KEEP )) && act "keep-pairing: P0 and P1 skipped, the stored pairing made by a person is kept"
screen

if (( ! KEEP )); then
act "P0 start"
gw_restart P0 --ez sc_link_test true --es sc_link_mode session --ez sc_pairing_unpair true --ez sc_pairing_open true
sleep 4
# Counted before the iPhone starts: a person may scan a few seconds after its launch (TEST_RESULTS #143: 6.4 s),
# before a fixed wait would end. P1 starts as soon as the iPhone has logged "not started" (P0's expectation), so
# the person's pairing always falls in P1's window.
before=$(grep -c "pairing PENDING_LOCAL_CONSENT -> PAIRED" $IOSLOG 2>/dev/null)
notstarted=$(grep -c "LK1 not started" $IOSLOG 2>/dev/null)
ios P0 -sc_pairing_unpair YES
w=0
while (( w < 40 )); do
  (( $(grep -c "LK1 not started" $IOSLOG 2>/dev/null) > notstarted )) && break
  sleep 0.5; w=$(( w + 1 ))
done
(( w < 40 )) || act "P0 the iPhone logged no 'not started' within 20 s"

act "P1 start"
act "P1 waiting up to 180 s for the person's scan (nothing is sent meanwhile)"
waited=0
while (( waited < 180 )); do
  sleep 5; waited=$(( waited + 5 ))
  now=$(grep -c "pairing PENDING_LOCAL_CONSENT -> PAIRED" $IOSLOG 2>/dev/null)
  (( now > before )) && break
done
if (( now > before )); then act "P1 PAIRED seen on the iPhone after ${waited} s"; else act "P1 no PAIRED within 180 s"; fi
sleep 20
fi

act "P2 start"
gw_restart P2 --ez sc_link_test true --es sc_link_mode session
sleep 4
ios P2
sleep 40

act "P3 start"
ios P3 -sc_replay_probe_after_pongs 5
sleep 60

act "P4 start"
ios P4 -sc_session_max_age_ms 60000
sleep 200

act "P5 start"
ios P5
sleep 30
screen

n=0
for f in $OUT/lt1-ios-$STAMP.log $OUT/lt1-android-$STAMP.log $LOG; do
  [[ -f $f ]] || continue
  c=$(grep -F -c -- "SCPB:" $f)
  n=$(( n + c ))
done
act "leak check: $n occurrences of the QR prefix in the capture and action logs"
act "G1 device run ends"
