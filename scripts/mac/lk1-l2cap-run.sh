#!/bin/zsh
# The ADR-0008 device run (WS-W): L2CAP CoC channels next to the authenticated GATT control link, on phones that a
# PERSON has already paired by the QR (this script never pairs, never scans, never sends a QR). Run while
# capture-lt1.sh is capturing, with both apps built in debug from a commit that has the WS-W wiring (L2capBulkProbe,
# L2capProbeEcho). Check it with lk1-l2cap-report.py LOG_DIR STAMP. Not run by WS-W (no phones in the cloud session).
#
#   L0  both apps restarted from their stored trust, no probe: RECONNECT to READY and Pongs as before; no L2CAP offer,
#       no channel (the control link behaves exactly as before when no channel is used).
#   L1  the gateway restarted with the probe (`--es sc_l2cap_probe count=20,sizes=16:1024:8192:65000,stale=1`), the
#       iPhone relaunched with `-sc_l2cap_probe_echo YES -sc_l2cap_probe_stale YES`: offer, open, channel handshake,
#       bind, 20 records echoed byte-equal (sizes, timings, throughput and the LE CoC packet sizes logged), release
#       (l2cap_release NOT_NEEDED); then a second offer that the iPhone opens with the first (used) offer's id: the
#       gateway refuses it at message 1 (stale offer); then a third channel echoes one record. The control session
#       stays the same READY session throughout and keeps answering Pings (control unaffected by a channel failure).
#   L2  the gateway restarted with the probe again (no stale step), the iPhone relaunched WITHOUT the echo argument:
#       the iPhone has no BULK user and declines the offer (l2cap_release NOT_NEEDED); the gateway's listener closes;
#       control unaffected.
#   L3  both apps restarted with no probe: READY, no offer. The phones stay PAIRED.
#
# Not covered here (needs the owner at the phones, reported separately): the iPhone app in the background (ADR-0008
# decision 7: no channel opened or kept; the app releases its channels when it goes to the background).
#
# Never locks or turns off a screen and sends no key event; never prints keys, QR text or record bytes (the probe logs
# counts, sizes and timings only); the last step counts the QR prefix in the logs (must be 0). It force-stops and
# restarts both apps: only in a session agreed with the owner. The iPhone's devicectl id is read from logs/.dev17 and
# never printed.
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
LOG=$OUT/lk1-l2cap-$STAMP.log
IOSLOG=$OUT/lt1-ios-$STAMP.log
ANDLOG=$OUT/lt1-android-$STAMP.log
PROBE="count=20,sizes=16:1024:8192:65000"

ts() { python3 -c 'import datetime; print(datetime.datetime.now().strftime("%H:%M:%S.%f")[:-3])'; }
act() { print -r -- "$(ts) $1" >> $LOG; }

gw_stop() { # gw_stop LABEL: force-stop the gateway (its link service with it)
  $ADB shell am force-stop $PKG
  act "$1 gateway force-stop"
}
gw_start() { # gw_start LABEL EXTRAS...: start the gateway's LK1 session with EXTRAS
  local label=$1; shift
  $ADB shell am start --activity-single-top -n $ACT --ez sc_link_test true --es sc_link_mode session "$@" \
    > /dev/null 2>&1
  act "$label gateway started${*:+ ($*)} rc=$?"
}
# Each case: gateway stopped, iPhone relaunched with the case's arguments while no gateway serves the link, then the
# gateway started. So each case has exactly one authenticated session, between the case's own two processes. (Run
# 20261205-094839 restarted the gateway first: the iPhone's previous process reconnected to it within 3 s, the probe
# started on that session, and the iPhone's relaunch 4 s later dropped it: every offer failed with "no control session".)
case_start() { # case_start LABEL IOS_ARGS -- GATEWAY_EXTRAS
  local label=$1; shift
  local -a iargs gextras
  while (( $# )) && [[ $1 != -- ]]; do iargs+=("$1"); shift; done
  (( $# )) && shift
  gextras=("$@")
  gw_stop $label
  sleep 3
  ios $label "${iargs[@]}"
  sleep 5
  gw_start $label "${gextras[@]}"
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
wait_for() { # wait_for FILE PATTERN SECONDS: until one more line than now matches (fixed string)
  local f=$1 p=$2 max=$3 before w=0
  before=$(grep -F -c -- "$p" $f 2>/dev/null)
  while (( w < max )); do
    sleep 2; w=$(( w + 2 ))
    (( $(grep -F -c -- "$p" $f 2>/dev/null) > before )) && return 0
  done
  return 1
}

act "L2CAP device run begins (capture $STAMP)"
screen

act "L0 start"
case_start L0 --
sleep 40

act "L1 start"
case_start L1 -sc_l2cap_probe_echo YES -sc_l2cap_probe_stale YES -- --es sc_l2cap_probe "$PROBE,stale=1"
if wait_for $ANDLOG "L2CAP probe finished" 240; then act "L1 probe finished"; else act "L1 probe did not finish within 240 s"; fi
sleep 20 # Pings keep flowing on the same control session after the channels

act "L2 start"
case_start L2 -- --es sc_l2cap_probe "count=3,sizes=1024,stale=0"
if wait_for $ANDLOG "L2CAP probe finished" 90; then act "L2 probe finished"; else act "L2 probe did not finish within 90 s"; fi
sleep 15

act "L3 start"
case_start L3 --
sleep 30
screen

n=0
for f in $IOSLOG $ANDLOG $LOG; do
  [[ -f $f ]] || continue
  c=$(grep -F -c -- "SCPB:" $f)
  n=$(( n + c ))
done
act "leak check: $n occurrences of the QR prefix in the capture and action logs"
act "L2CAP device run ends"
