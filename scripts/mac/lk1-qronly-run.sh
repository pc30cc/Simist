#!/bin/zsh
# Pairing QA for ADR-0007 revision 2 (QR only, no code comparison; spec QA-001, QA-002) on the phones, through the
# apps' own pairing: the gateway's stored key and the QR its screen shows, the iPhone's scan path, the stored pins,
# unpair. Run while capture-lt1.sh is capturing, with both apps built at 0b507cf or later. For builds before rev 2
# (code comparison) use lk1-pairing-qa-run.sh.
#
# Nobody presses a confirmation button and no debug switch confirms anything: rev 2 has none. The pairing is stored by
# each app itself when the PAIRING session reaches READY (key confirmation). No key material is made here: the gateway
# draws the attempt id and PSK from its CSPRNG and draws the QR; this script takes a screenshot over adb, reads the QR
# with Vision (qr-decode.swift, built at the start), deletes the screenshot at once and hands the text to the iPhone
# app's scan path (debug launch argument -sc_pairing_scan) in place of its camera. The gateway's Cancel and Unpair are
# pressed by debug extras. The QR texts live only in this shell's variables, are never printed or logged, and the
# last step counts any occurrence of them in the capture logs.
#
#   R0  screen protection: a window opened without the debug extra sc_pairing_allow_screenshot is FLAG_SECURE: the
#       screenshot shows no QR and all three reads fail; then Cancel. Later windows are opened with that extra
#       (debug builds only), which lets this script read the QR.
#   R1  QA-001 pair: both apps unpaired; the gateway opens a window, the iPhone scans its QR: one PAIRING to READY,
#       the gateway's window CONSUMED, both PENDING_LOCAL_CONSENT -> PAIRED with the pin stored, no button; the QR is
#       no longer on the gateway's screen afterwards (one read, which must fail).
#   R2  consumed QR: at once, in the same gateway process (its window CONSUMED), the iPhone forgets its pairing and
#       scans R1's QR again: refused (no window), no READY; the gateway stays PAIRED (nothing forgotten or stored).
#   R3  the gateway restarted from its stored trust starts PAIRED; the iPhone, relaunched with no pairing and no scan,
#       starts no session (no unauthenticated fallback), so no handshake; then the gateway's Unpair: PAIRED -> REVOKED.
#   R4  QA-002 expired: a new window left 125 s (120 s), then the iPhone scans its QR: the gateway's attempt expired,
#       the PAIRING refused (no window), no READY.
#   R5  QA-002 wrong QR and cancel: a new window; the iPhone scans R4's stale QR (another attempt id and PSK): refused
#       and counted, no READY; the gateway's Cancel erases the window; the iPhone then scans the cancelled window's
#       own QR: refused (no window), no READY.
#   R6  pair again: PAIRED on both phones (as R1).
#   R7  QA-001 restart: both apps restarted from their stored trust: PAIRED at start, RECONNECT to READY, no PAIRING.
#   R8  unpair during a session: the gateway's Unpair closes it (no Pong after it); the iPhone is then relaunched with
#       its own unpair and no scan: no session, no handshake. The phones are left unpaired. Builds without the
#       authenticated Revoke: Close(SHUTDOWN) to the iPhone, its RECONNECT is refused, and its unpair at the relaunch
#       forgets its pin (PAIRED -> REVOKED). Builds with it (ADR-0007 decision 10 amendment, PROPOSED): the gateway
#       sends Revoke before its Close(SHUTDOWN); the iPhone forgets its pin on the Revoke (PAIRED -> REVOKED, "pairing
#       removed by the gateway") and stops, so it makes no handshake until the relaunch (its stop may leave the Close
#       unread), and the relaunched iPhone starts UNPAIRED, its unpair ignored.
# Two PAIRINGs on one QR at the same time (one iPhone cannot make them) are covered by host tests only
# (PairingKeyringTest, PairingBootstrapTests).
#
# Never locks or turns off a screen (the gateway keeps its screen on while its QR is shown; if it is off before a
# screenshot, KEYCODE_WAKEUP wakes it, which never unlocks a phone). It force-stops and restarts both apps and changes
# their stored pairings: not while a person uses the phones. The iPhone's devicectl id is read from logs/.dev17 and
# never printed. Each action is time-stamped in lk1-qronly-$STAMP.log next to the capture logs; check the run with
# lk1-qronly-report.py LOG_DIR STAMP.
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
LOG=$OUT/lk1-qronly-$STAMP.log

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
read_qr() { # read_qr LABEL VAR [TRIES]: screenshot, decode, delete; up to TRIES (default 3) tries
  local i t rc n=${3:-3}
  for (( i = 1; i <= n; i++ )); do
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
    (( i < n )) && sleep 3
  done
  typeset -g $2=""
  return 1
}

act "QR-only pairing QA run begins (capture $STAMP)"
screen

act "R0 start"
gw_restart R0 --ez sc_link_test true --es sc_link_mode session --ez sc_pairing_unpair true --ez sc_pairing_open true
sleep 5
read_qr R0 QR0
gw R0-cancel --ez sc_pairing_cancel true
sleep 5

act "R1 start"
gw_restart R1 --ez sc_link_test true --es sc_link_mode session --ez sc_pairing_unpair true --ez sc_pairing_open true \
  --ez sc_pairing_allow_screenshot true
sleep 5
read_qr R1 QR1
ios R1 -sc_pairing_unpair YES -sc_pairing_scan "$QR1"
sleep 40
read_qr R1-after QRX 1

act "R2 start"
ios R2 -sc_pairing_unpair YES -sc_pairing_scan "$QR1"
sleep 35

act "R3 start"
gw_restart R3 --ez sc_link_test true --es sc_link_mode session
sleep 4
ios R3-relaunch
sleep 20
gw R3-unpair --ez sc_pairing_unpair true
sleep 10

act "R4 start"
gw_restart R4 --ez sc_link_test true --es sc_link_mode session --ez sc_pairing_open true \
  --ez sc_pairing_allow_screenshot true
sleep 5
read_qr R4 QR4
act "R4 waiting 125 s for the window to expire"
sleep 125
ios R4 -sc_pairing_unpair YES -sc_pairing_scan "$QR4"
sleep 40

act "R5 start"
gw R5 --ez sc_pairing_open true --ez sc_pairing_allow_screenshot true
sleep 5
read_qr R5 QR5
ios R5-stale-qr -sc_pairing_scan "$QR4"
sleep 30
gw R5-cancel --ez sc_pairing_cancel true
sleep 3
ios R5 -sc_pairing_scan "$QR5"
sleep 35

act "R6 start"
gw R6 --ez sc_pairing_open true --ez sc_pairing_allow_screenshot true
sleep 5
read_qr R6 QR6
ios R6 -sc_pairing_unpair YES -sc_pairing_scan "$QR6"
sleep 40

act "R7 start"
gw_restart R7 --ez sc_link_test true --es sc_link_mode session
sleep 4
ios R7
sleep 40

act "R8 start"
gw R8 --ez sc_pairing_unpair true
sleep 20
ios R8 -sc_pairing_unpair YES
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
act "QR-only pairing QA run ends"
