#!/bin/zsh
# ADR-0009 background run, start step (generic; finding F10 of EV-B04-BG-2: a session start sent a few seconds after
# 'adb install -r' started no session and had to be sent again by hand). Usage:
#   lk1-background-start.sh COMMIT TAG MINUTES
# Run by the coordinator ONLY with the owner at the phones, at a time the owner chose. Needs the Mac build of COMMIT in
# ~/simist-work (src-COMMIT with its APK, app-COMMIT with the signed app; see the build-COMMIT.sh build-only scripts).
# Updates both apps in place to that build (adb install -r keeps the gateway's data and its Keystore record; devicectl
# install of the same bundle id keeps the iPhone's data and Keychain; nothing is uninstalled, no pairing is touched),
# starts a fresh capture and the gateway's LK1 session, and checks that the session really started: after each start
# it waits up to 20 s for the gateway's own 'start: GATT server, LK1 session' line, and sends the start again (at most
# 3 times) if it did not come. It stops before installing anything if the capture does not start, and before touching
# the iPhone if the gateway update fails. Then the owner opens the iPhone app and lk1-background-run.sh follows.
# Exit codes: 0 done (read the status log: the session may still need a start by hand), 1 the gateway update failed,
# 2 usage, 3 BLOCKED (build, scripts, adb or capture missing).
emulate -L zsh
set -u
(( $# == 3 )) || { echo "usage: lk1-background-start.sh COMMIT TAG MINUTES" >&2; exit 2; }
S=$1; TAG=$2; MIN=$3
# MINUTES reaches capture-lt1.sh's watchdog arithmetic: a whole number of at least 1, checked before anything is
# touched (capture-lt1.sh checks it too).
[[ $MIN == <1-> ]] || { echo "usage: lk1-background-start.sh COMMIT TAG MINUTES (a whole number of at least 1)" >&2; exit 2; }
W=~/simist-work
OUT=$W/logs
KB=$W/src-$S/scripts/mac
ADB=~/Library/Android/sdk/platform-tools/adb
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
APP=$W/app-$S/SimCompanion.app
APK=$W/src-$S/apps/android/app/build/outputs/apk/development/debug/app-development-debug.apk
ST=$OUT/$TAG-start-status.log
: > $ST
[[ -d $APP && -f $APK ]] || { echo "build $S missing" >> $ST; exit 3; }
[[ $(git -C $W/src-$S rev-parse --short=7 HEAD) == $S ]] || { echo "scripts not at $S" >> $ST; exit 3; }
$ADB get-state > /dev/null 2>&1 || { echo "no gateway on adb" >> $ST; exit 3; }
OLD=$(cat $OUT/lt1-current 2>/dev/null)
nohup zsh $KB/capture-lt1.sh $MIN > $OUT/capture-$TAG.out 2>&1 &
for i in {1..20}; do [[ "$(cat $OUT/lt1-current 2>/dev/null)" != "$OLD" ]] && break; sleep 1; done
NEW=$(cat $OUT/lt1-current 2>/dev/null)
[[ -n $NEW && $NEW != $OLD ]] || { echo "capture did not start within 20 s: nothing installed" >> $ST; exit 3; }
echo "capture $NEW" >> $ST
sleep 3
echo "$(date +%T) gateway update to $S (adb install -r: data and Keystore record kept; apk sha256 $(shasum -a 256 $APK | cut -c1-16))" >> $ST
$ADB install -r $APK > $OUT/$TAG-gw-install.out 2>&1
rc=$?
echo "gateway update rc=$rc ($(tail -1 $OUT/$TAG-gw-install.out | tr -d '\r'))" >> $ST
(( rc == 0 )) || { echo "gateway update failed: the iPhone is not touched; stop here" >> $ST; exit 1; }
started=0
for try in 1 2 3; do
  sleep 5
  T0=$($ADB shell date "+%m-%d\ %H:%M:%S.000" | tr -d '\r')
  $ADB shell am start --activity-single-top -n com.example.simcompanion.gateway.dev/com.example.simcompanion.gateway.MainActivity --ez sc_link_test true --es sc_link_mode session > /dev/null 2>&1
  rc=$?
  echo "$(date +%T) gateway session start sent (try $try) rc=$rc" >> $ST
  L=""
  for i in {1..20}; do
    L=$($ADB logcat -d -s SCLinkTest:I -T "$T0" 2>/dev/null | grep -E 'start: GATT server, LK1 session|LK1 not started' | tail -1 | tr -d '\r')
    [[ -n $L ]] && break
    sleep 1
  done
  if [[ $L == *"start: GATT server, LK1 session"* ]]; then echo "$(date +%T) gateway session started (try $try)" >> $ST; started=1; break; fi
  if [[ $L == *"LK1 not started"* ]]; then echo "$(date +%T) gateway refused the session start (try $try): ${L##*LK1 not started: }" >> $ST; break; fi
  echo "$(date +%T) no session start line within 20 s (try $try)" >> $ST
done
(( started )) || echo "gateway session NOT started: the owner starts it by hand ('Start LK1 session'), or stop here" >> $ST
echo "$(date +%T) iPhone update to $S (devicectl install of the same bundle id: data and Keychain kept; no uninstall)" >> $ST
xcrun devicectl device install app --device "$(cat $OUT/.dev17)" $APP > $OUT/$TAG-ios-install.out 2>&1
rc=$?
echo "iPhone update rc=$rc (dylib sha256 $(shasum -a 256 $APP/SimCompanion.debug.dylib | cut -c1-16))" >> $ST
echo "start done: the owner opens the iPhone app, waits for READY, allows test-event notifications; then lk1-background-run.sh" >> $ST
