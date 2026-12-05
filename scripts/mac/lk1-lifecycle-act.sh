#!/bin/zsh
# One step of the lifecycle run with the owner (G2-LIFECYCLE observation, B04; DECISIONS D19 item 6: a screen is
# locked, Doze forced or a phone rebooted only with the owner present). Run it while capture-lt1.sh is capturing.
# Each call appends one time-stamped line (and the gateway's screen, idle and app state) to lk1-life-$STAMP.log next
# to the capture logs; lk1-lifecycle-report.py cuts the run into steps by these lines.
#
#   lk1-lifecycle-act.sh note "S4 owner: iPhone app to the home screen"   label only (an action done by a person)
#   lk1-lifecycle-act.sh status [LABEL]       the gateway's state only
#   lk1-lifecycle-act.sh gw-sleep LABEL       gateway screen off (KEYCODE_SLEEP; the lock follows its own setting)
#   lk1-lifecycle-act.sh gw-wake LABEL        gateway screen on (KEYCODE_WAKEUP; the lock screen stays if it has one)
#   lk1-lifecycle-act.sh doze-on LABEL        force deep Doze: battery unplugged for the OS, deviceidle force-idle
#   lk1-lifecycle-act.sh doze-off LABEL       undo: deviceidle unforce, battery reset (always run after doze-on)
#   lk1-lifecycle-act.sh gw-reboot LABEL      adb reboot; waits for the boot and records whether our app runs
#   lk1-lifecycle-act.sh gw-start LABEL       start the gateway's session (single-top, session mode, no other extra)
#   lk1-lifecycle-act.sh ios-start LABEL      launch the iPhone app in session mode (devicectl; no install)
#
# Nothing here installs, removes or pairs anything, and no key, QR or pairing state is read or written.
emulate -L zsh
set -u
OUT=~/simist-work/logs
ADB=~/Library/Android/sdk/platform-tools/adb
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
PKG=com.example.simcompanion.gateway.dev
ACT=$PKG/com.example.simcompanion.gateway.MainActivity
APP=com.example.simcompanion.companion.dev
STAMP=$(cat $OUT/lt1-current)
LOG=$OUT/lk1-life-$STAMP.log

ts() { python3 -c 'import datetime; print(datetime.datetime.now().strftime("%H:%M:%S.%f")[:-3])'; }
act() { print -r -- "$(ts) $1" >> $LOG; print -r -- "$1"; }
gw_state() {
  local k w i p f
  k=$($ADB shell 'dumpsys window | grep -m1 -oE "isKeyguardShowing=[a-z]+"' 2>/dev/null | tr -d '\r')
  w=$($ADB shell 'dumpsys power | grep -m1 -oE "mWakefulness=[A-Za-z]+"' 2>/dev/null | tr -d '\r')
  i=$($ADB shell 'dumpsys deviceidle | grep -m1 -oE "mState=[A-Z_]+"' 2>/dev/null | tr -d '\r')
  p=$($ADB shell pidof $PKG 2>/dev/null | tr -d '\r')
  f=$($ADB shell "dumpsys activity services $PKG | grep -m1 -oE 'isForeground=[a-z]+'" 2>/dev/null | tr -d '\r')
  act "gateway: ${k:-isKeyguardShowing=?} ${w:-mWakefulness=?} deviceidle ${i:-mState=?} app ${p:+running}${p:-not running} service ${f:-none}"
}

(( $# >= 1 )) || { print "usage: $0 note|status|gw-sleep|gw-wake|doze-on|doze-off|gw-reboot|gw-start|ios-start [LABEL]"; exit 2; }
cmd=$1; label=${2:-$1}
case $cmd in
  note) act "$label" ;;
  status) act "$label"; gw_state ;;
  gw-sleep) $ADB shell input keyevent KEYCODE_SLEEP; act "$label gateway KEYCODE_SLEEP rc=$?"; sleep 2; gw_state ;;
  gw-wake) $ADB shell input keyevent KEYCODE_WAKEUP; act "$label gateway KEYCODE_WAKEUP rc=$?"; sleep 2; gw_state ;;
  doze-on)
    $ADB shell dumpsys battery unplug; act "$label gateway battery unplug (for the OS only) rc=$?"
    $ADB shell dumpsys deviceidle force-idle > /dev/null; act "$label gateway deviceidle force-idle rc=$?"
    gw_state ;;
  doze-off)
    $ADB shell dumpsys deviceidle unforce > /dev/null; act "$label gateway deviceidle unforce rc=$?"
    $ADB shell dumpsys battery reset; act "$label gateway battery reset rc=$?"
    gw_state ;;
  gw-reboot)
    act "$label gateway adb reboot"
    $ADB reboot
    $ADB wait-for-device
    act "$label gateway adb sees the device again"
    for i in {1..90}; do
      [[ $($ADB shell getprop sys.boot_completed 2>/dev/null | tr -d '\r') == 1 ]] && break
      sleep 2
    done
    act "$label gateway sys.boot_completed=$($ADB shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')"
    gw_state ;;
  gw-start)
    $ADB shell am start --activity-single-top -n $ACT --ez sc_link_test true --es sc_link_mode session > /dev/null 2>&1
    act "$label gateway session started rc=$?"; sleep 2; gw_state ;;
  ios-start)
    xcrun devicectl device process launch --device "$(cat $OUT/.dev17)" --terminate-existing $APP -- -sc_link_mode session \
      > /dev/null 2>&1
    act "$label iPhone app launched rc=$?" ;;
  *) print "unknown step $cmd"; exit 2 ;;
esac
