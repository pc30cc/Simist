#!/bin/zsh
# Pairing QA on the phones (spec QA-001, QA-002; ADR-0007 and ADR-0005 candidate A, PROPOSED) through the apps' own
# pairing: the gateway's stored key (Keystore-sealed trust record) and the QR its screen shows, the iPhone's stored key
# (Keychain) and its scan path, the six-digit code, the stored pins, and unpair. Run while capture-lt1.sh is capturing,
# with both apps built at a commit that has the pairing UI.
#
# No key material is made here. The gateway draws the attempt id and PSK from its CSPRNG and draws the QR; this script
# takes a screenshot over adb, reads the QR with Vision (qr-decode.swift, built at the start), deletes the screenshot
# at once and hands the text to the iPhone app's scan path with the debug launch argument -sc_pairing_scan, in place
# of its camera. Code confirmation is by the debug switches sc_pairing_autoconfirm (both apps log each use); the
# gateway's Cancel, Codes differ and Unpair buttons are pressed by debug extras. The QR texts live only in this shell's
# variables, are never printed or logged, and the last step counts any occurrence of them in the capture logs.
#
#   Q0  screen protection: the gateway opens a window without the debug extra sc_pairing_allow_screenshot: its QR
#       window is FLAG_SECURE, so the screenshot shows no QR and all three reads fail; then Cancel. Every later
#       window is opened with that extra (debug builds only), which lets this script read the QR.
#   Q1  QA-001 pair: both apps unpaired, the gateway opens a window (auto-confirm), the iPhone scans its QR
#       (auto-confirm): one PAIRING to READY, the same code once on each phone, both PAIRED with the pin stored.
#   Q2  QA-001 restart: both apps restarted from their stored trust: PAIRED at start, RECONNECT to READY, no code,
#       no PAIRING.
#   Q3  unpair on the gateway: PAIRED -> REVOKED, the session closes (Close(SHUTDOWN) to the iPhone, no Pong after
#       it); the iPhone's RECONNECT is refused from then on.
#   Q4  QA-002 expired: a new window left 125 s (120 s), then the iPhone scans its QR: EXPIRED_PAIRING_ATTEMPT on the
#       gateway, its PAIRING refused (no window); no READY.
#   Q5  QA-002 wrong QR and cancel: a new window; the iPhone holds Q4's stale QR (another attempt id and PSK): refused
#       and counted, no READY; the gateway's Cancel erases the window; the iPhone then scans the cancelled window's
#       own QR: refused (no window); no READY.
#   Q6  codes differ: a new window without auto-confirm; the iPhone scans it (auto-confirm): READY with the same code;
#       the gateway's Codes differ: VERIFYING_PEER -> UNPAIRED, session closed (Close(SHUTDOWN), no Pong after it);
#       the iPhone's RECONNECT is refused.
#   Q7  pair again (both auto-confirm): PAIRED on both phones.
#   Q8  QA-001 restart again: RECONNECT to READY from the stored trust.
#   Q9  both unpaired: the gateway's Unpair closes the session (Close(SHUTDOWN), RECONNECT refused); then the iPhone
#       app is relaunched with its own unpair and no scan: it starts no session at all (no unauthenticated
#       fallback once it has a pairing), so the gateway sees no handshake. The phones are left unpaired.
#
# Never locks or turns off a screen (the gateway keeps its screen on while its QR is shown; if it is off before a
# screenshot, KEYCODE_WAKEUP wakes it, which never unlocks a phone). The iPhone's devicectl id is read from
# logs/.dev17 and never printed. Each action is time-stamped in lk1-pairqa-$STAMP.log next to the capture logs;
# lk1-pairing-qa-report.py checks the cases.
emulate -L zsh
set -u
OUT=~/simist-work/logs
SRC=${0:A:h}
ADB=~/Library/Android/sdk/platform-tools/adb
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
DEV=$(cat $OUT/.dev17)
PKG=com.example.simcompanion.gateway.dev
ACT=$PKG/com.example.simcompanion.gateway.MainActivity
APP=com.example.simcompanion.companion.dev
STAMP=$(cat $OUT/lt1-current)
LOG=$OUT/lk1-pairqa-$STAMP.log

ts() { python3 -c 'import datetime; print(datetime.datetime.now().strftime("%H:%M:%S.%f")[:-3])'; }
act() { print -r -- "$(ts) $1" >> $LOG; }

umask 077
TMP=$(mktemp -d $OUT/.qa.XXXXXX)
trap 'rm -rf $TMP' EXIT
xcrun swiftc -O $SRC/qr-decode.swift -o $TMP/qr-decode > /dev/null 2>&1
act "qr-decode built rc=$?"
QRS=()

gw() { # gw LABEL EXTRAS...: an intent to the running gateway activity (onNewIntent), or its start
  local label=$1; shift
  $ADB shell am start --activity-single-top -n $ACT "$@" > /dev/null 2>&1
  act "$label gateway intent ($*) rc=$?"
}
gw_restart() { # gw_restart LABEL EXTRAS...
  $ADB shell am force-stop $PKG
  act "$1 gateway force-stop"
  sleep 3
  gw "$@"
}
ios() { # ios LABEL ARGS...: relaunch the iPhone app in session mode with debug arguments
  local label=$1; shift
  xcrun devicectl device process launch --device "$DEV" --terminate-existing $APP -- -sc_link_mode session "$@" \
    > /dev/null 2>&1
  act "$label iPhone launched rc=$?"
}
awake() {
  local w
  w=$($ADB shell 'dumpsys power | grep -m1 -oE "mWakefulness=[A-Za-z]+"' 2>/dev/null | tr -d '\r')
  if [[ $w != mWakefulness=Awake ]]; then
    $ADB shell input keyevent KEYCODE_WAKEUP
    act "gateway screen was ${w#mWakefulness=}: KEYCODE_WAKEUP sent"
    sleep 2
  fi
}
screen() {
  local k
  k=$($ADB shell 'dumpsys window | grep -m1 -oE "isKeyguardShowing=[a-z]+"' 2>/dev/null | tr -d '\r')
  act "gateway screen: $k"
}
read_qr() { # read_qr LABEL VAR: screenshot, decode, delete; up to three tries
  local i t rc
  for i in 1 2 3; do
    awake
    $ADB exec-out screencap -p > $TMP/s.png 2>/dev/null
    t=$($TMP/qr-decode $TMP/s.png 2>/dev/null); rc=$?
    rm -f $TMP/s.png
    if (( rc == 0 && ${#t} == 124 )) && [[ $t == SCPB:* ]]; then
      typeset -g $2=$t
      QRS+=(${t#SCPB:})
      act "$1 QR read from the gateway screen (try $i, 124 characters, not logged)"
      return 0
    fi
    act "$1 QR not read (try $i, rc=$rc, ${#t} characters)"
    sleep 3
  done
  typeset -g $2=""
  return 1
}

act "pairing QA run begins (capture $STAMP)"
screen

act "Q0 start"
gw_restart Q0 --ez sc_link_test true --es sc_link_mode session --ez sc_pairing_unpair true --ez sc_pairing_open true
sleep 5
read_qr Q0 QR0
gw Q0-cancel --ez sc_pairing_cancel true
sleep 5

act "Q1 start"
gw_restart Q1 --ez sc_link_test true --es sc_link_mode session --ez sc_pairing_unpair true --ez sc_pairing_open true \
  --ez sc_pairing_autoconfirm true --ez sc_pairing_allow_screenshot true
sleep 5
read_qr Q1 QR1
ios Q1 -sc_pairing_unpair YES -sc_pairing_scan "$QR1" -sc_pairing_autoconfirm YES
sleep 40

act "Q2 start"
gw_restart Q2 --ez sc_link_test true --es sc_link_mode session
sleep 4
ios Q2
sleep 40

act "Q3 start"
gw Q3 --ez sc_pairing_unpair true
sleep 45

act "Q4 start"
gw_restart Q4 --ez sc_link_test true --es sc_link_mode session --ez sc_pairing_open true \
  --ez sc_pairing_allow_screenshot true
sleep 5
read_qr Q4 QR4
act "Q4 waiting 125 s for the window to expire"
sleep 125
ios Q4 -sc_pairing_unpair YES -sc_pairing_scan "$QR4" -sc_pairing_autoconfirm YES
sleep 40

act "Q5 start"
gw Q5 --ez sc_pairing_open true --ez sc_pairing_allow_screenshot true
sleep 5
read_qr Q5 QR5
ios Q5-stale-qr -sc_pairing_scan "$QR4" -sc_pairing_autoconfirm YES
sleep 30
gw Q5-cancel --ez sc_pairing_cancel true
sleep 3
ios Q5 -sc_pairing_scan "$QR5" -sc_pairing_autoconfirm YES
sleep 35

act "Q6 start"
gw Q6 --ez sc_pairing_open true --ez sc_pairing_allow_screenshot true
sleep 5
read_qr Q6 QR6
ios Q6 -sc_pairing_scan "$QR6" -sc_pairing_autoconfirm YES
sleep 30
gw Q6-codes-differ --ez sc_pairing_reject true
sleep 40

act "Q7 start"
gw Q7 --ez sc_pairing_open true --ez sc_pairing_autoconfirm true --ez sc_pairing_allow_screenshot true
sleep 5
read_qr Q7 QR7
ios Q7 -sc_pairing_unpair YES -sc_pairing_scan "$QR7" -sc_pairing_autoconfirm YES
sleep 40

act "Q8 start"
gw_restart Q8 --ez sc_link_test true --es sc_link_mode session
sleep 4
ios Q8
sleep 40

act "Q9 start"
gw Q9 --ez sc_pairing_unpair true
sleep 20
ios Q9 -sc_pairing_unpair YES
sleep 30
screen

# Leak count: occurrences of any QR text body, or of the QR prefix, in the capture and action logs.
n=0
for f in $OUT/lt1-ios-$STAMP.log $OUT/lt1-android-$STAMP.log $LOG; do
  [[ -f $f ]] || continue
  for v in $QRS; do
    c=$(grep -F -c -- "$v" $f)
    n=$(( n + c ))
  done
  c=$(grep -F -c -- "SCPB:" $f)
  n=$(( n + c ))
done
act "leak check: $n occurrences of QR text in the capture and action logs (${#QRS} QR texts read)"
act "pairing QA run ends"
