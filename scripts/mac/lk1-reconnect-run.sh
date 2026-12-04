#!/bin/zsh
# Drive LK1 reconnect cases during a development LK1 session (LINK.md section 5.1) and time-stamp
# every action in lk1-actions-$STAMP.log next to the capture-lt1.sh logs. Run it while
# capture-lt1.sh is capturing, with the gateway started by
#   am start --activity-single-top -n …/…MainActivity --ez sc_link_test true --es sc_link_mode session \
#     --ez sc_link_unauthenticated true
# and the iPhone app launched with `devicectl … process launch … -- -sc_link_mode session -sc_link_unauthenticated YES`.
# The session runs without authentication, so both apps must be debug builds that have never set up pairing: since
# 742d3db a phone with a pairing runs only Noise, and since the opt-in change neither runs a session without
# authentication unless these debug arguments ask for it.
#
#   R1 ×3  iPhone app relaunched (devicectl --terminate-existing): the gateway must see the loss,
#          advertise again and reach READY with the new app process.
#   R2 ×3  gateway app force-stopped for 15 s, then started again: the iPhone must reconnect
#          within its backoff schedule.
#   R3     gateway app force-stopped for 120 s (longer than the six reconnect attempts), then
#          started: the iPhone's session model must restart discovery and reach READY.
#
# Never locks or turns off a screen (the owner asked for that); it samples the gateway's keyguard
# and wakefulness at the start and the end. The wired iPhone's devicectl id is read from
# logs/.dev17 and never printed. Needs the Mac's Xcode (devicectl) and the Android SDK's adb.
OUT=~/simist-work/logs
ADB=~/Library/Android/sdk/platform-tools/adb
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
DEV=$(cat $OUT/.dev17)
PKG=com.example.simcompanion.gateway.dev
APP=com.example.simcompanion.companion.dev
STAMP=$(cat $OUT/lt1-current)
LOG=$OUT/lk1-actions-$STAMP.log

ts() { python3 -c 'import datetime; print(datetime.datetime.now().strftime("%H:%M:%S.%f")[:-3])'; }
act() { print -r -- "$(ts) $1" >> $LOG; }
gw_start() {
  $ADB shell am start --activity-single-top -n $PKG/com.example.simcompanion.gateway.MainActivity \
    --ez sc_link_test true --es sc_link_mode session --ez sc_link_unauthenticated true > /dev/null 2>&1
}
ios_relaunch() {
  xcrun devicectl device process launch --device "$DEV" --terminate-existing $APP -- -sc_link_mode session -sc_link_unauthenticated YES > /dev/null 2>&1
}
screen_state() {
  local k w
  k=$($ADB shell 'dumpsys window | grep -m1 -oE "isKeyguardShowing=[a-z]+"' 2>/dev/null | tr -d '\r')
  w=$($ADB shell dumpsys power 2>/dev/null | grep -m1 -oE 'mWakefulness=[A-Za-z]+' | tr -d '\r')
  act "gateway screen: $k $w"
}

act "run begins (capture $STAMP)"
screen_state
for i in 1 2 3; do
  act "R1.$i iPhone app relaunch"
  ios_relaunch
  act "R1.$i relaunch returned exit=$?"
  sleep 45
done
for i in 1 2 3; do
  act "R2.$i gateway force-stop"
  $ADB shell am force-stop $PKG
  sleep 15
  act "R2.$i gateway start"
  gw_start
  act "R2.$i start returned exit=$?"
  sleep 45
done
act "R3 gateway force-stop (120 s)"
$ADB shell am force-stop $PKG
sleep 120
act "R3 gateway start"
gw_start
act "R3 start returned exit=$?"
sleep 75
screen_state
act "run ends"
