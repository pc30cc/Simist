#!/bin/zsh
# LK1 session with the gateway app in the background (LINK.md section 5.1, B04): press HOME on the
# gateway so the launcher covers the app while its LinkTestService (a connectedDevice foreground
# service) keeps the session, then bring the app back with a plain `am start` (no extras, so the
# running session is not restarted). Run it while capture-lt1.sh is capturing and both apps are
# READY in session mode.
#
#   G1  gateway in the background 180 s: both sides must stay READY, Pongs keep arriving.
#
# HOME is a navigation key, not a lock: the script refuses to run unless the gateway reports
# `stay_on_while_plugged_in` non-zero and USB or AC power, so the screen stays on and unlocked the
# whole time, and it records isKeyguardShowing / mWakefulness before, during and after. Nothing is
# done on the iPhone, whose app stays on screen. Each action is time-stamped in
# lk1-gwbg-$STAMP.log next to the capture logs.
OUT=~/simist-work/logs
ADB=~/Library/Android/sdk/platform-tools/adb
PKG=com.example.simcompanion.gateway.dev
STAMP=$(cat $OUT/lt1-current)
LOG=$OUT/lk1-gwbg-$STAMP.log

ts() { python3 -c 'import datetime; print(datetime.datetime.now().strftime("%H:%M:%S.%f")[:-3])'; }
act() { print -r -- "$(ts) $1" >> $LOG; }
screen() {
  local k w
  k=$($ADB shell 'dumpsys window | grep -m1 -oE "isKeyguardShowing=[a-z]+"' 2>/dev/null | tr -d '\r')
  w=$($ADB shell 'dumpsys power | grep -m1 -oE "mWakefulness=[A-Za-z]+"' 2>/dev/null | tr -d '\r')
  act "gateway screen: $k $w"
}

stay=$($ADB shell settings get global stay_on_while_plugged_in | tr -d '\r')
power=$($ADB shell dumpsys battery | grep -cE '(USB|AC) powered: true' | tr -d '\r')
if [[ $stay == 0 || -z $stay || $power == 0 ]]; then
  act "refused: the gateway screen could turn off (stay_on_while_plugged_in=$stay, powered=$power)"
  exit 3
fi

act "gateway background run begins (capture $STAMP, stay_on_while_plugged_in=$stay)"
screen
act "G1 gateway home"
$ADB shell input keyevent KEYCODE_HOME
sleep 90
screen
sleep 90
act "G1 gateway front"
$ADB shell am start -n $PKG/com.example.simcompanion.gateway.MainActivity > /dev/null
sleep 30
screen
act "gateway background run ends"
