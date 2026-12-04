#!/bin/zsh
# Exercise LK1 liveness (LINK.md section 5.1) on the phones: pause the gateway app's process so the
# LE link and its GATT service stay up but nothing is answered (a hung app, not a dead one), then
# resume it. Run it while capture-lt1.sh is capturing and both apps are READY in session mode.
#
#   S1  pause 8 s   (< heartbeat silence 15 s): the iPhone must stay READY.
#   S2  pause 25 s  (> silence, < silence + degraded grace 35 s): READY -> DEGRADED, then back to
#       READY on the first record after the resume (QualityRecovered), without reconnecting.
#   S3  pause 60 s  (> 35 s): READY -> DEGRADED -> RECONNECTING; after the resume both sides must
#       reach READY again.
#
# The pause is SIGSTOP / SIGCONT sent to our own debuggable app through `run-as` (same uid); it
# touches no other process and needs no root. Never locks or turns off a screen. Each action is
# time-stamped in lk1-stall-$STAMP.log next to the capture logs.
OUT=~/simist-work/logs
ADB=~/Library/Android/sdk/platform-tools/adb
PKG=com.example.simcompanion.gateway.dev
STAMP=$(cat $OUT/lt1-current)
LOG=$OUT/lk1-stall-$STAMP.log

ts() { python3 -c 'import datetime; print(datetime.datetime.now().strftime("%H:%M:%S.%f")[:-3])'; }
act() { print -r -- "$(ts) $1" >> $LOG; }
sig() {
  local pid out
  pid=$($ADB shell pidof $PKG | tr -d '\r')
  # The device shell prints kill's own exit status, so a refusal is visible in the log.
  out=$($ADB shell "run-as $PKG kill -$1 $pid; echo rc=\$?" 2>&1 | tr -d '\r' | tr '\n' ' ')
  act "$2 $1 pid=$pid $out"
}
stall() {
  act "$1 pause ${2} s"
  sig STOP "$1"
  sleep $2
  sig CONT "$1"
  act "$1 resumed"
  sleep $3
}

act "stall run begins (capture $STAMP)"
k=$($ADB shell 'dumpsys window | grep -m1 -oE "isKeyguardShowing=[a-z]+"' 2>/dev/null | tr -d '\r')
act "gateway screen: $k"
stall S1 8 40
stall S2 25 45
stall S3 60 75
k=$($ADB shell 'dumpsys window | grep -m1 -oE "isKeyguardShowing=[a-z]+"' 2>/dev/null | tr -d '\r')
act "gateway screen: $k"
act "stall run ends"
