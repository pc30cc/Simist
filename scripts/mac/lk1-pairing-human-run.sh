#!/bin/zsh
# Pairing by a person on the phones (spec QA-001; ADR-0007, PROPOSED): the iPhone's camera reads the gateway's QR and
# the person compares the six-digit codes and confirms them on both phones. This script only prepares the phones and
# records what it did; it never scans, confirms or rejects anything, and passes no QR text and no auto-confirm switch.
# Run it while capture-lt1.sh is capturing, with both apps built at a commit that has the pairing UI.
#
#   H0  both apps unpaired by debug switches (gateway sc_pairing_unpair, iPhone -sc_pairing_unpair), both in the LK1
#       session mode, the gateway's link-test tab on screen.
#   H1  the person: on the Android phone "Pair an iPhone"; on the iPhone, in the LK1 session tab, "Scan the Android
#       phone's pairing code", allow the camera, point it at the QR; compare the two codes; "Codes match" on both.
#       The script waits until both captures show the move to PAIRED, or at most $1 minutes (default 8).
#   H2  both apps restarted without any pairing switch: from the stored trust they reconnect (KK) to READY.
#
# Never locks or turns off a screen and never sends a key event. The iPhone's devicectl id is read from logs/.dev17 and
# never printed. Each action is time-stamped in lk1-pairhuman-$STAMP.log next to the capture logs.
WAIT_MIN=${1:-8}
OUT=~/simist-work/logs
ADB=~/Library/Android/sdk/platform-tools/adb
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
DEV=$(cat $OUT/.dev17)
PKG=com.example.simcompanion.gateway.dev
ACT=$PKG/com.example.simcompanion.gateway.MainActivity
APP=com.example.simcompanion.companion.dev
STAMP=$(cat $OUT/lt1-current)
LOG=$OUT/lk1-pairhuman-$STAMP.log

ts() { python3 -c 'import datetime; print(datetime.datetime.now().strftime("%H:%M:%S.%f")[:-3])'; }
act() { print -r -- "$(ts) $1" >> $LOG; }
gw() { # gw LABEL EXTRAS...: an intent to the running gateway activity (onNewIntent), or its start
  local label=$1; shift
  $ADB shell am start --activity-single-top -n $ACT "$@" > /dev/null 2>&1
  act "$label gateway intent ($*) rc=$?"
}
ios() { # ios LABEL ARGS...: relaunch the iPhone app in session mode
  local label=$1; shift
  xcrun devicectl device process launch --device "$DEV" --terminate-existing $APP -- -sc_link_mode session "$@" \
    > /dev/null 2>&1
  act "$label iPhone launched rc=$?"
}
screen() {
  local k
  k=$($ADB shell 'dumpsys window | grep -m1 -oE "isKeyguardShowing=[a-z]+"' 2>/dev/null | tr -d '\r')
  act "gateway screen: $k"
}
paired() { # paired FILE: the last pairing move in FILE ends in PAIRED
  local last
  last=$(grep -E "LK1 pairing [A-Za-z_]+ -> [A-Za-z_]+" $1 2>/dev/null | tail -1)
  [[ ${(U)last} == *"-> PAIRED"* ]]
}

act "pairing by a person begins (capture $STAMP)"
screen
act "H0 start"
$ADB shell am force-stop $PKG
act "H0 gateway force-stop"
sleep 3
gw H0 --ez sc_link_test true --es sc_link_mode session --ez sc_pairing_unpair true
sleep 4
ios H0 -sc_pairing_unpair YES
sleep 10
act "H1 start: waiting up to $WAIT_MIN min for the person to pair (no switch is sent)"
END=$((SECONDS + WAIT_MIN * 60))
while (( SECONDS < END )); do
  if paired $OUT/lt1-android-$STAMP.log && paired $OUT/lt1-ios-$STAMP.log; then
    act "H1 both captures show the move to PAIRED"
    break
  fi
  sleep 5
done
(( SECONDS >= END )) && act "H1 time limit reached"
sleep 15
act "H2 start"
$ADB shell am force-stop $PKG
act "H2 gateway force-stop"
sleep 3
gw H2 --ez sc_link_test true --es sc_link_mode session
sleep 4
ios H2
sleep 40
screen
act "pairing by a person ends"
