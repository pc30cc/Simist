#!/bin/zsh
# Check on the iPhone what an update, an uninstall and a reinstall do to its stored pairing, with a person pairing by
# the QR alone (ADR-0007 revision 2; PAIRING.md section 8; DECISIONS D15): the app binds its Keychain record to a random
# install id kept in its own container (excluded from backups) and, once per launch, deletes a record that is not this
# install's, by itself, not by relying on Keychain defaults. Run while capture-lt1.sh is capturing, with both apps
# built at 0b507cf or later (APP_PATH and APK), and a person at the phones for J1 and J5. (Revision 1 of this script,
# for builds before 0b507cf, ran IOSREINSTALL-1; see git history.)
#
#   J0  update over the build on the phones (app data kept): the gateway's APK by adb install -r, the iPhone's .app by
#       devicectl install; first iPhone launch: the install check finds no install id (earlier builds wrote none) and
#       the earlier build's record, which the app deletes, then it writes an install id; 'LK1 not started' (no
#       pairing). A phone with no earlier record logs "no stored trust" instead.
#   J1  the person pairs: the gateway's stored pairing (pinned to the old iPhone key) is removed by its debug switch;
#       the person taps "Pair an iPhone" on the Android phone and scans its QR with the iPhone app ("Scan the Android
#       phone's pairing code"). No code to compare, no confirm button. The script waits until both captures show
#       PENDING_LOCAL_CONSENT -> PAIRED after J1 began, at most WAIT_MIN minutes.
#   J2  both apps restarted: RECONNECT to READY; the iPhone's install check: the stored trust belongs to this install.
#   J3  devicectl uninstall of the companion app; it is no longer listed.
#   J4  devicectl install of the same .app; first launch: the install check finds the old record (the Keychain item
#       outlived the app) with no install id, deletes it and writes a new id; 'LK1 not started'. A second launch logs
#       "this install, no stored trust": the item is gone, not only ignored.
#   J5  the person pairs again (the gateway's pairing removed by its debug switch first; iOS asks for Bluetooth and the
#       camera on the new install: the person allows them). Waits as in J1.
#   J6  both apps restarted: RECONNECT to READY; the install check: the stored trust belongs to this install. The phones
#       are left paired.
#
# Usage: lk1-ios-reinstall-run.sh APP_PATH APK [WAIT_MIN]
# Changes both apps and their stored pairings: only with the owner, who does J1 and J5. Never locks or turns off a
# screen and never sends a key event. The iPhone's devicectl id is read from logs/.dev17 and never printed; devicectl's
# JSON output is read for one count and deleted. Each action is time-stamped in lk1-iosreinstall-$STAMP.log next to the
# capture logs; check the run with lk1-ios-reinstall-report.py LOG_DIR STAMP.
APPDIR=$1
APK=$2
WAIT_MIN=${3:-12}
[[ -d $APPDIR && -f $APK ]] || { print -u2 "usage: lk1-ios-reinstall-run.sh APP_PATH APK [WAIT_MIN]"; exit 2; }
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
gw_restart() { # gw_restart LABEL EXTRAS...
  $ADB shell am force-stop $PKG
  act "$1 gateway force-stop rc=$?"
  sleep 3
  gw "$@"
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
wait_paired() { # wait_paired LABEL: until both captures show a move to PAIRED after this call, at most WAIT_MIN
  local na ni end
  na=$(wc -l < $AND_LOG); ni=$(wc -l < $IOS_LOG)
  act "$1: waiting up to $WAIT_MIN min for the person to pair (no switch is sent)"
  end=$((SECONDS + WAIT_MIN * 60))
  while (( SECONDS < end )); do
    if paired_after $AND_LOG $na && paired_after $IOS_LOG $ni; then
      act "$1 both captures show a move to PAIRED"
      return 0
    fi
    sleep 5
  done
  act "$1 time limit reached"
  return 1
}

act "iPhone reinstall run 2 begins (capture $STAMP)"
act "app debug dylib sha256 $(shasum -a 256 $APPDIR/SimCompanion.debug.dylib | cut -c1-16)"
act "apk sha256 $(shasum -a 256 $APK | cut -c1-16)"
codesign --verify --deep --strict $APPDIR > /dev/null 2>&1
act "codesign --verify rc=$?"
screen

act "J0 start"
$ADB install -r $APK > /dev/null 2>&1
act "J0 adb install -r rc=$?"
xcrun devicectl device install app --device "$DEV" $APPDIR > /dev/null 2>&1
act "J0 devicectl install (update) rc=$?"
listed J0
gw_restart J0 --ez sc_link_test true --es sc_link_mode session
sleep 4
ios J0
sleep 15

act "J1 start"
gw J1 --ez sc_pairing_unpair true
wait_paired J1
sleep 15

act "J2 start"
gw_restart J2 --ez sc_link_test true --es sc_link_mode session
sleep 4
ios J2
sleep 40

act "J3 start"
xcrun devicectl device uninstall app --device "$DEV" $APP > /dev/null 2>&1
act "J3 devicectl uninstall rc=$?"
sleep 3
listed J3

act "J4 start"
xcrun devicectl device install app --device "$DEV" $APPDIR > /dev/null 2>&1
act "J4 devicectl install rc=$?"
listed J4
sleep 2
ios J4
sleep 12
ios J4-again
sleep 10

act "J5 start"
gw J5 --ez sc_pairing_unpair true
wait_paired J5
sleep 15

act "J6 start"
gw_restart J6 --ez sc_link_test true --es sc_link_mode session
sleep 4
ios J6
sleep 40
screen
act "iPhone reinstall run 2 ends"
