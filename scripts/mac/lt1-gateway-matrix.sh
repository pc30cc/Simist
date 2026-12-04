#!/bin/zsh
# Drive the gateway phone through background / screen-off / foreground while an iPhone LT1 soak
# runs (LinkTestModel soak mode), and record every state change plus the gateway process state
# (procState, cgroup freeze) every 30 s. Waits up to $1 minutes (default 180) for "LT1 SOAK begins"
# in the current capture (scripts/mac/capture-lt1.sh must be running), then runs the schedule:
#   0-4 min background, screen on | 4-8 min screen off | 8-12 min foreground | 12-17 min background
# and leaves the gateway in the background with the screen on. Only adb key events and `am start`
# of our own app are used; nothing identifying a device is written.
WAIT_MIN=${1:-180}
OUT=~/simist-work/logs
ADB=~/Library/Android/sdk/platform-tools/adb
PKG=com.example.simcompanion.gateway.dev
ACT=$PKG/com.example.simcompanion.gateway.MainActivity
STAMP=$(cat $OUT/lt1-current)
IOS_LOG=$OUT/lt1-ios-$STAMP.log
LOG=$OUT/lt1-gateway-states-$STAMP.log

say() { print -r -- "$(date '+%m-%d %H:%M:%S') $1" >> $LOG; }
sh_() { $ADB shell "$@" 2>/dev/null | tr -d '\r'; }

sample() {
  local pid=$(sh_ pidof $PKG)
  # Android 17 prints appId=, older releases userId=.
  local uid=$(sh_ dumpsys package $PKG | sed -nE 's/.*(userId|appId)=([0-9]+).*/\2/p' | head -1)
  local st=$(sh_ dumpsys activity processes | grep -A8 "$pid:$PKG" | grep -m1 'state:' | sed -E 's/.*cur=([A-Z_]+).*/\1/')
  local fr=$(sh_ cat /sys/fs/cgroup/apps/uid_$uid/pid_$pid/cgroup.freeze)
  local top=$(sh_ dumpsys activity activities | grep -m1 topResumedActivity | grep -c simcompanion)
  local screen=$(sh_ dumpsys power | sed -n 's/.*mWakefulness=\([A-Za-z]*\).*/\1/p' | head -1)
  # A lock screen keeps the activity started by foreground() off the top (seen 2026-12-04, TEST_RESULTS #78).
  local kg=$(sh_ dumpsys window | sed -n 's/.*isKeyguardShowing=\([a-z]*\).*/\1/p' | head -1)
  say "sample procstate=${st:-?} freeze=${fr:-?} on_top=$top screen=${screen:-?} keyguard=${kg:-?}"
}

background() { sh_ input keyevent KEYCODE_WAKEUP; sh_ input keyevent KEYCODE_HOME; say "state BACKGROUND_SCREEN_ON"; }
screen_off() { sh_ input keyevent KEYCODE_HOME; sh_ input keyevent KEYCODE_SLEEP; say "state BACKGROUND_SCREEN_OFF"; }
foreground() { sh_ input keyevent KEYCODE_WAKEUP; sh_ am start -n $ACT > /dev/null; say "state FOREGROUND"; }

hold() {   # hold the current state for $1 seconds, sampling every 30 s
  local end=$((SECONDS + $1))
  while (( SECONDS < end )); do sample; sleep 30; done
}

say "waiting for LT1 SOAK begins in lt1-ios-$STAMP.log (max $WAIT_MIN min)"
background
deadline=$((SECONDS + WAIT_MIN * 60))
until grep -q "LT1 SOAK begins" $IOS_LOG 2>/dev/null; do
  (( SECONDS > deadline )) && { say "no soak started; gateway left in the background"; exit 3; }
  sleep 5
done
say "soak detected"
background; hold 240
screen_off; hold 240
foreground; hold 240
background; hold 300
sh_ input keyevent KEYCODE_WAKEUP
say "schedule done; gateway in the background, screen on"
