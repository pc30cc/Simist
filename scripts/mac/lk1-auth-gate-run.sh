#!/bin/zsh
# Check on the phones that neither app runs the LK1 session without authentication unless a debug launch argument asks
# for it, and that a phone with a pairing never does (PAIRING.md section 8; 742d3db and the opt-in that followed it).
# Run it while capture-lt1.sh is capturing; each action is time-stamped in lk1-authgate-$STAMP.log next to the capture
# logs. Expects debug builds of both apps, the iPhone holding a pairing record in any state.
#
#   U1  iPhone relaunched with -sc_link_unauthenticated YES and no scan: its pairing cannot authenticate, so it logs
#       'LK1 not started: pairing …' and starts no session (the opt-in never applies to a phone with a pairing).
#   U2  gateway app data cleared (pm clear: no pairing record, no stored key) and its two Bluetooth permissions granted
#       again (pm grant, as in TEST_RESULTS #61); session mode WITHOUT the opt-in: 'LK1 not started: no pairing …',
#       no 'advertising service'.
#   U3  the same gateway with --ez sc_link_unauthenticated true: the development session without authentication starts
#       and advertises; the iPhone (U1) does not connect, so no READY.
#   U4  Pair an iPhone (--ez sc_pairing_open true) on that gateway: a stored gateway key is made and a Noise session
#       starts on it; then Cancel. Leaves the gateway with a new key and no pairing, the iPhone with its record.
#
# Never locks or turns off a screen; samples the gateway's keyguard at the start and the end. The iPhone's devicectl id
# is read from logs/.dev17 and never printed. Needs the Mac's Xcode (devicectl) and the Android SDK's adb.
OUT=~/simist-work/logs
ADB=~/Library/Android/sdk/platform-tools/adb
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
DEV=$(cat $OUT/.dev17)
PKG=com.example.simcompanion.gateway.dev
ACT=$PKG/com.example.simcompanion.gateway.MainActivity
APP=com.example.simcompanion.companion.dev
STAMP=$(cat $OUT/lt1-current)
LOG=$OUT/lk1-authgate-$STAMP.log

ts() { python3 -c 'import datetime; print(datetime.datetime.now().strftime("%H:%M:%S.%f")[:-3])'; }
act() { print -r -- "$(ts) $1" >> $LOG; }
gw() { # gw LABEL EXTRAS...
  local label=$1; shift
  $ADB shell am start --activity-single-top -n $ACT "$@" > /dev/null 2>&1
  act "$label gateway intent ($*) rc=$?"
}
screen() {
  local k
  k=$($ADB shell 'dumpsys window | grep -m1 -oE "isKeyguardShowing=[a-z]+"' 2>/dev/null | tr -d '\r')
  act "gateway screen: $k"
}

act "auth gate run begins (capture $STAMP)"
screen

act "U1 start"
xcrun devicectl device process launch --device "$DEV" --terminate-existing $APP -- -sc_link_mode session \
  -sc_link_unauthenticated YES > /dev/null 2>&1
act "U1 iPhone launched (-sc_link_mode session -sc_link_unauthenticated YES) rc=$?"
sleep 10

act "U2 start"
$ADB shell am force-stop $PKG
act "U2 gateway force-stop rc=$?"
$ADB shell pm clear $PKG > /dev/null 2>&1
act "U2 gateway pm clear rc=$?"
for p in BLUETOOTH_ADVERTISE BLUETOOTH_CONNECT POST_NOTIFICATIONS; do
  $ADB shell pm grant $PKG android.permission.$p > /dev/null 2>&1
  act "U2 pm grant $p rc=$?"
done
sleep 2
gw U2 --ez sc_link_test true --es sc_link_mode session
sleep 15

act "U3 start"
$ADB shell am force-stop $PKG
act "U3 gateway force-stop rc=$?"
sleep 3
gw U3 --ez sc_link_test true --es sc_link_mode session --ez sc_link_unauthenticated true
sleep 30

act "U4 start"
$ADB shell am force-stop $PKG
act "U4 gateway force-stop rc=$?"
sleep 3
gw U4 --ez sc_link_test true --es sc_link_mode session --ez sc_pairing_open true
sleep 15
gw U4-cancel --ez sc_pairing_cancel true
sleep 5

screen
act "auth gate run ends"
