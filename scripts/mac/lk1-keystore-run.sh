#!/bin/zsh
# Check on the gateway phone how its stored pairing record (PAIRING.md section 8; ADR-0005 item 6) behaves across a
# restart, a reinstall and a restore of an old copy. Run it while capture-lt1.sh is capturing; each action is
# time-stamped in lk1-keystore-$STAMP.log next to the capture logs; check it with lk1-keystore-report.py.
# Gateway only: the iPhone is not touched. Expects the debug gateway app installed with a stored record (any state).
#
#   K1  the installed package: its flags have no ALLOW_BACKUP; the APK's manifest says allowBackup=false and names the
#       data-extraction rules.
#   K2  the app's files (run-as; names, and the record's size): the record is no_backup/trust-v1.bin.
#   K3  restart (force-stop, Pair an iPhone, Cancel): the record loads ('pairing state …', no new key).
#   K4  reinstall: the sealed record is first copied to /data/local/tmp on the phone (size logged, never printed or
#       moved off the phone); adb uninstall, adb install of the same APK, pm grant of the two Bluetooth permissions and
#       notifications (as TEST_RESULTS #61). No record; the session without the opt-in: 'LK1 not started: no
#       pairing'; Pair an iPhone makes a new gateway key; Cancel.
#   K5  restore: the old copy written back to no_backup/trust-v1.bin, as a backup restore or a copied file would be.
#       The new install's Keystore key cannot open it: 'stored trust unreadable (stored trust does not open) …',
#       REPAIR_REQUIRED, a new key; Pair an iPhone and Cancel leave UNPAIRED. The copy is then deleted from the phone.
#
# Usage: lk1-keystore-run.sh APK (the APK that is installed; it is installed again in K4).
# Never locks or turns off a screen; samples the gateway's keyguard at the start and the end. Needs the Android SDK.
OUT=~/simist-work/logs
SDK=~/Library/Android/sdk
ADB=$SDK/platform-tools/adb
AAPT=$(ls -d $SDK/build-tools/*/aapt2 2>/dev/null | tail -n 1)
PKG=com.example.simcompanion.gateway.dev
ACT=$PKG/com.example.simcompanion.gateway.MainActivity
REC=no_backup/trust-v1.bin
COPY=/data/local/tmp/sc-keystore-run.bin
APK=$1
[[ -f $APK ]] || { print -u2 "usage: lk1-keystore-run.sh APK"; exit 2; }
STAMP=$(cat $OUT/lt1-current)
LOG=$OUT/lk1-keystore-$STAMP.log

ts() { python3 -c 'import datetime; print(datetime.datetime.now().strftime("%H:%M:%S.%f")[:-3])'; }
act() { print -r -- "$(ts) $1" >> $LOG; }
gw() { # gw LABEL EXTRAS...
  local label=$1; shift
  $ADB shell am start --activity-single-top -n $ACT "$@" > /dev/null 2>&1
  act "$label gateway intent ($*) rc=$?"
}
stop() { $ADB shell am force-stop $PKG; act "$1 gateway force-stop rc=$?"; }
screen() {
  local k
  k=$($ADB shell 'dumpsys window | grep -m1 -oE "isKeyguardShowing=[a-z]+"' 2>/dev/null | tr -d '\r')
  act "gateway screen: $k"
}
files() { # files LABEL: the app's file names, and the record's size if it is there
  local f s
  f=$($ADB shell "run-as $PKG find . -type f" 2>/dev/null | tr -d '\r' | LC_ALL=C sort | tr '\n' ' ')
  s=$($ADB shell "run-as $PKG stat -c %s $REC" 2>/dev/null | tr -d '\r')
  act "$1 app files: ${f:-none}"
  act "$1 record size: ${s:-absent}"
}
grant() {
  local p
  for p in BLUETOOTH_ADVERTISE BLUETOOTH_CONNECT POST_NOTIFICATIONS; do
    $ADB shell pm grant $PKG android.permission.$p > /dev/null 2>&1
    act "$1 pm grant $p rc=$?"
  done
}

act "keystore run begins (capture $STAMP)"
act "APK sha256 $(shasum -a 256 $APK | cut -c1-16)"
screen

act "K1 start"
# dumpsys also prints a 'flags=0x0' line before the package's flags: anchor on the bracketed list.
act "K1 package flags: $($ADB shell dumpsys package $PKG | grep -m1 -E '^ +flags=\[' | tr -d '\r' | sed -E 's/^ +//')"
act "K1 package pkgFlags: $($ADB shell dumpsys package $PKG | grep -m1 -E '^ +pkgFlags=\[' | tr -d '\r' | sed -E 's/^ +//')"
if [[ -n $AAPT ]]; then
  act "K1 manifest: $($AAPT dump xmltree --file AndroidManifest.xml $APK | grep -oE 'android:(allowBackup|dataExtractionRules)\([^)]*\)=[^ ]+' | sed -E 's/\([^)]*\)//' | tr '\n' ' ')"
else
  act "K1 manifest: aapt2 not found"
fi

act "K2 start"
files K2

act "K3 start"
stop K3
sleep 3
gw K3 --ez sc_link_test true --es sc_link_mode session --ez sc_pairing_open true
sleep 10
gw K3-cancel --ez sc_pairing_cancel true
sleep 5

act "K4 start"
stop K4
$ADB shell "run-as $PKG cat $REC > $COPY"
act "K4 record copied on the phone rc=$? ($($ADB shell stat -c %s $COPY 2>/dev/null | tr -d '\r') bytes)"
$ADB uninstall $PKG > /dev/null 2>&1
act "K4 adb uninstall rc=$?"
act "K4 package listed after uninstall: $($ADB shell pm list packages $PKG | tr -d '\r' | grep -c "^package:$PKG\$")"
$ADB install $APK > /dev/null 2>&1
act "K4 adb install rc=$?"
grant K4
files K4
sleep 2
gw K4 --ez sc_link_test true --es sc_link_mode session
sleep 10
stop K4
sleep 3
gw K4-open --ez sc_link_test true --es sc_link_mode session --ez sc_pairing_open true
sleep 10
gw K4-cancel --ez sc_pairing_cancel true
sleep 5
files K4-after

act "K5 start"
stop K5
$ADB shell "cat $COPY | run-as $PKG sh -c 'cat > $REC'"
act "K5 old record written back rc=$?"
files K5
sleep 2
gw K5 --ez sc_link_test true --es sc_link_mode session --ez sc_pairing_open true
sleep 10
gw K5-cancel --ez sc_pairing_cancel true
sleep 5
files K5-after
$ADB shell rm -f $COPY
act "K5 copy deleted rc=$?"
act "K5 copy left on the phone: $($ADB shell "ls $COPY 2>/dev/null" | tr -d '\r' | grep -c .)"

screen
act "keystore run ends"
