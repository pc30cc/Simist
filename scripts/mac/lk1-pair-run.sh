#!/bin/zsh
# PB1 pairing on the phones (packages/protocol/PAIRING.md; ADR-0007 and ADR-0005 candidate A, PROPOSED): the gateway's
# pairing window with its single-use PSK, the QR text's attempt id bound into the PAIRING prologue, the failure limit,
# expiry, and the confirmation code. Run while capture-lt1.sh is capturing, with both apps built at a commit that has
# the pairing fixture (NoiseFixture: sc_pairing_attempt on the gateway, sc_pairing_qr on the iPhone).
#
# Fresh synthetic material is made for this run with OpenSSL: two X25519 key pairs (the gateway's and the iPhone's
# static keys, the same for the whole run) and, for each window, an 8-byte attempt id and a 32-byte PSK. The gateway
# gets its window's attempt id and PSK as launch extras (its first window uses them; the product draws them from the
# CSPRNG and shows the QR); the iPhone gets the QR text built from the same values, "SCPB:" + base32 (PAIRING.md
# section 1), and decodes it as a scan would. Everything lives only in this shell's variables (key files are removed
# at once) and is never printed or logged; the last step counts any occurrence of it in the capture logs.
#
#   P1  window W1; iPhone launched with QR1: PAIRING to READY; the window is CONSUMED; both phones log the same
#       confirmation code.
#   P2  iPhone relaunched with QR1 (a new process has no pin, so it tries PAIRING): refused, "no pairing window"
#       (single use); no READY.
#   P3  gateway restarted with window W2; iPhone relaunched with the stale QR1 (another attempt id and PSK): every
#       PAIRING fails (prologue mismatch) and counts; after five the window closes TOO_MANY_FAILURES; no READY.
#       130 s: the iPhone notices a refusal at message 1 only by its 15 s timeout (R23), about 20 s per attempt.
#   P4  iPhone relaunched with QR2, W2's own QR: refused, the window is closed; no READY.
#   P5  gateway restarted with window W3; iPhone launched with W3's attempt id and gateway key but a wrong PSK for
#       about 12 s (a failure or two, under the limit), then relaunched with QR3: PAIRING to READY, CONSUMED.
#   P6  gateway restarted with window W4 and left 125 s (window 120 s); iPhone launched with QR4: refused, the gateway
#       logs the window EXPIRED; no READY.
#   P7  gateway restarted with window W5; iPhone launched with QR5: PAIRING to READY (the state left behind).
#
# A gateway restart while the previous iPhone process still runs can add a stray failed PAIRING (its old QR) to the
# new window's count; P5 stays under the limit even so.
#
# Never locks or turns off a screen. The wired iPhone's devicectl id is read from logs/.dev17 and never printed.
# Each action is time-stamped in lk1-pair-$STAMP.log next to the capture logs; lk1-pair-report.py checks the cases.
emulate -L zsh
set -u
OUT=~/simist-work/logs
ADB=~/Library/Android/sdk/platform-tools/adb
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
DEV=$(cat $OUT/.dev17)
PKG=com.example.simcompanion.gateway.dev
APP=com.example.simcompanion.companion.dev
STAMP=$(cat $OUT/lt1-current)
LOG=$OUT/lk1-pair-$STAMP.log

ts() { python3 -c 'import datetime; print(datetime.datetime.now().strftime("%H:%M:%S.%f")[:-3])'; }
act() { print -r -- "$(ts) $1" >> $LOG; }

umask 077
TMP=$(mktemp -d $OUT/.pfx.XXXXXX)
openssl genpkey -algorithm X25519 -outform DER -out $TMP/gw.der 2>/dev/null
openssl genpkey -algorithm X25519 -outform DER -out $TMP/co.der 2>/dev/null
GW_PRIV=$(tail -c 32 $TMP/gw.der | xxd -p -c 64)
GW_PUB=$(openssl pkey -inform DER -in $TMP/gw.der -pubout -outform DER 2>/dev/null | tail -c 32 | xxd -p -c 64)
CO_PRIV=$(tail -c 32 $TMP/co.der | xxd -p -c 64)
rm -rf $TMP
for v in $GW_PRIV $GW_PUB $CO_PRIV; do
  (( ${#v} == 64 )) || { act "fixture key generation failed"; exit 1; }
done
# Every secret value of the run, for the leak count at the end.
SECRETS=($GW_PRIV $CO_PRIV)

# new_window N: a fresh attempt id and PSK for window N (ATT_N, PSK_N); the gateway is not started here.
new_window() {
  local a p
  a=$(openssl rand -hex 8); p=$(openssl rand -hex 32)
  (( ${#a} == 16 && ${#p} == 64 )) || { act "fixture generation failed"; exit 1; }
  typeset -g ATT_$1=$a PSK_$1=$p
  SECRETS+=($p)
}
# qr ATT PSK: the PB1 text (PAIRING.md section 1); the values go to python on stdin, not on its command line.
qr() {
  print -r -- "$1 $GW_PUB $2" | python3 -I -c '
import base64, sys
a, k, p = (bytes.fromhex(x) for x in sys.stdin.read().split())
print("SCPB:" + base64.b32encode(bytes([1, 0]) + a + k + p).decode().rstrip("="))'
}
gw_start() { # gw_start N
  local a=ATT_$1 p=PSK_$1
  $ADB shell am start --activity-single-top -n $PKG/com.example.simcompanion.gateway.MainActivity \
    --ez sc_link_test true --es sc_link_mode session --es sc_noise_static $GW_PRIV --es sc_noise_public $GW_PUB \
    --es sc_noise_psk ${(P)p} --es sc_pairing_attempt ${(P)a} > /dev/null 2>&1
  act "$2 gateway started with pairing window W$1 rc=$?"
}
gw_restart() { # gw_restart N CASE
  $ADB shell am force-stop $PKG
  act "$2 gateway force-stop"
  sleep 3
  gw_start $1 $2
}
ios_launch() { # ios_launch QRTEXT LABEL
  xcrun devicectl device process launch --device "$DEV" --terminate-existing $APP -- \
    -sc_link_mode session -sc_noise_static $CO_PRIV -sc_pairing_qr $1 > /dev/null 2>&1
  act "$2 iPhone launched rc=$?"
}
screen() {
  local k
  k=$($ADB shell 'dumpsys window | grep -m1 -oE "isKeyguardShowing=[a-z]+"' 2>/dev/null | tr -d '\r')
  act "gateway screen: $k"
}

for n in 1 2 3 4 5; do new_window $n; done
BAD_PSK=$(openssl rand -hex 32)
SECRETS+=($BAD_PSK)
QR1=$(qr $ATT_1 $PSK_1); QR2=$(qr $ATT_2 $PSK_2); QR3=$(qr $ATT_3 $PSK_3); QR4=$(qr $ATT_4 $PSK_4)
QR5=$(qr $ATT_5 $PSK_5); QR3BAD=$(qr $ATT_3 $BAD_PSK)
for q in $QR1 $QR2 $QR3 $QR4 $QR5 $QR3BAD; do
  (( ${#q} == 124 )) || { act "QR text generation failed"; exit 1; }
  SECRETS+=(${q#SCPB:})
done
act "pairing run begins (capture $STAMP); fresh fixture keys, attempt ids and PSKs made (not logged)"

screen
act "P1 start"
gw_restart 1 P1
sleep 3
ios_launch $QR1 P1
sleep 40

act "P2 start"
ios_launch $QR1 P2
sleep 60

act "P3 start"
gw_restart 2 P3
sleep 3
ios_launch $QR1 P3
sleep 130

act "P4 start"
ios_launch $QR2 P4
sleep 60

act "P5 start"
gw_restart 3 P5
sleep 3
ios_launch $QR3BAD P5-wrong-psk
sleep 12
ios_launch $QR3 P5
sleep 40

act "P6 start"
gw_restart 4 P6
act "P6 waiting 125 s for the window to expire"
sleep 125
ios_launch $QR4 P6
sleep 60

act "P7 start"
gw_restart 5 P7
sleep 3
ios_launch $QR5 P7
sleep 40
screen

# Leak count: occurrences of any fixture secret (hex keys and PSKs, QR text bodies) or of the QR prefix in the logs.
n=0
for f in $OUT/lt1-ios-$STAMP.log $OUT/lt1-android-$STAMP.log $LOG; do
  [[ -f $f ]] || continue
  for v in $SECRETS; do
    c=$(grep -F -i -c -- "$v" $f)
    n=$(( n + c ))
  done
  c=$(grep -F -c -- "SCPB:" $f)
  n=$(( n + c ))
done
act "leak check: $n occurrences of fixture key material in the capture and action logs"
act "pairing run ends"
