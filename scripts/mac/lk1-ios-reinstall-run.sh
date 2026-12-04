#!/bin/zsh
# Check on the iPhone what a reinstall does to its stored pairing (PAIRING.md section 8; ADR-0005 item 6, iOS half):
# Keychain items outlive the app, so the app deletes its record on the first launch after an install and the user
# must pair again. Also checks the debug rule for an iPhone without any stored record (the case lk1-auth-gate-run.sh
# could not reach without an uninstall). Run it while capture-lt1.sh is capturing, with the phones paired, a person at
# the phones for I3 and I4 (the Bluetooth and camera prompts of the new install, the camera scan, the codes).
#
#   I0  before: the iPhone app relaunched in the session mode: 'pairing state PAIRED; trust in the Keychain', RECONNECT.
#   I1  devicectl uninstall of the companion app; the app is no longer listed.
#   I2  devicectl install of the same signed .app; first launch in the session mode with no other argument: no stored
#       trust is found ('LK1 not started: no pairing'), no pairing state line (no record loaded).
#   I3  relaunch with the debug opt-in -sc_link_unauthenticated YES: an iPhone without any record runs the development
#       session ('NOT authenticated'), which the paired gateway refuses; relaunch without it: 'not started: no pairing'.
#       iOS asks for Bluetooth here (a new install): the person allows it.
#   I4  the gateway unpaired by its debug switch (it still pins the old iPhone key); the person pairs: "Pair an iPhone",
#       "Scan the Android phone's pairing code", allow the camera, compare the codes, "Codes match" on both. The script
#       sends nothing and waits until both captures show a move to PAIRED after I4 began, at most $2 minutes.
#   I5  both apps restarted without any pairing switch: from the stored trust they reconnect (KK) to READY.
#
# Usage: lk1-ios-reinstall-run.sh APP_PATH [WAIT_MIN] (the signed SimCompanion.app that is installed now).
# Never locks or turns off a screen and never sends a key event. The iPhone's devicectl id is read from logs/.dev17 and
# never printed; devicectl's JSON output is read for one count and deleted. Each action is time-stamped in
# lk1-iosreinstall-$STAMP.log next to the capture logs.
APPDIR=$1
WAIT_MIN=${2:-12}
[[ -d $APPDIR ]] || { print -u2 "usage: lk1-ios-reinstall-run.sh APP_PATH [WAIT_MIN]"; exit 2; }
OUT=~/simist-work/logs
ADB=~/Library/Android/sdk/platform-tools/adb
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
DEV=$(cat $OUT/.dev17)
PKG=com.example.simcompanion.gateway.dev
ACT=$PKG/com.example.simcompanion.gateway.MainActivity
APP=com.example.simcompanion.companion.dev
STAMP=$(cat $OUT/lt1-current)
LOG=$OUT/lk1-iosreinstall-$STAMP.log
AND_LOG=$OUT/lt1-android-$STAMP.log
IOS_LOG=$OUT/lt1-ios-$STAMP.log

ts() { python3 -c 'import datetime; print(datetime.datetime.now().strftime("%H:%M:%S.%f")[:-3])'; }
act() { print -r -- "$(ts) $1" >> $LOG; }
gw() { # gw LABEL EXTRAS...
  local label=$1; shift
  $ADB shell am start --activity-single-top -n $ACT "$@" > /dev/null 2>&1
  act "$label gateway intent ($*) rc=$?"
}
ios() { # ios LABEL ARGS...: relaunch the iPhone app in session mode
  local label=$1; shift
  xcrun devicectl device process launch --device "$DEV" --terminate-existing $APP -- -sc_link_mode session "$@" \
    > /dev/null 2>&1
  act "$label iPhone launched ($*) rc=$?"
}
listed() { # listed LABEL: how many apps with the companion's bundle id devicectl lists
  local j=$OUT/.apps-$$.json n
  xcrun devicectl device info apps --device "$DEV" --bundle-id $APP --json-output $j > /dev/null 2>&1
  n=$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["result"]["apps"]))' $j 2>/dev/null)
  rm -f $j
  act "$1 companion app listed: ${n:-unknown}"
}
screen() {
  local k
  k=$($ADB shell 'dumpsys window | grep -m1 -oE "isKeyguardShowing=[a-z]+"' 2>/dev/null | tr -d '\r')
  act "gateway screen: $k"
}
paired_after() { # paired_after FILE LINES: the last pairing move after line LINES of FILE ends in PAIRED
  local last
  last=$(tail -n +$(($2 + 1)) $1 2>/dev/null | grep -E "LK1 pairing [A-Za-z_]+ -> [A-Za-z_]+" | tail -1)
  [[ ${(U)last} == *"-> PAIRED"* ]]
}

act "iPhone reinstall run begins (capture $STAMP)"
act "app debug dylib sha256 $(shasum -a 256 $APPDIR/SimCompanion.debug.dylib | cut -c1-16)"
codesign --verify --deep $APPDIR > /dev/null 2>&1
act "codesign --verify rc=$?"
screen

act "I0 start"
gw I0 --ez sc_link_test true --es sc_link_mode session
sleep 3
ios I0
sleep 15
listed I0

act "I1 start"
xcrun devicectl device uninstall app --device "$DEV" $APP > /dev/null 2>&1
act "I1 devicectl uninstall rc=$?"
sleep 3
listed I1

act "I2 start"
xcrun devicectl device install app --device "$DEV" $APPDIR > /dev/null 2>&1
act "I2 devicectl install rc=$?"
listed I2
sleep 2
ios I2
sleep 12

act "I3 start"
ios I3 -sc_link_unauthenticated YES
sleep 30
ios I3-again
sleep 10

act "I4 start"
NA=$(wc -l < $AND_LOG)
NI=$(wc -l < $IOS_LOG)
gw I4 --ez sc_link_test true --es sc_link_mode session --ez sc_pairing_unpair true
act "I4: waiting up to $WAIT_MIN min for the person to pair (no switch is sent)"
END=$((SECONDS + WAIT_MIN * 60))
while (( SECONDS < END )); do
  if paired_after $AND_LOG $NA && paired_after $IOS_LOG $NI; then
    act "I4 both captures show a move to PAIRED after I4 began"
    break
  fi
  sleep 5
done
(( SECONDS >= END )) && act "I4 time limit reached"
sleep 15

act "I5 start"
$ADB shell am force-stop $PKG
act "I5 gateway force-stop rc=$?"
sleep 3
gw I5 --ez sc_link_test true --es sc_link_mode session
sleep 4
ios I5
sleep 40
screen
act "iPhone reinstall run ends"
