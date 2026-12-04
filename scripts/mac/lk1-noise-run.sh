#!/bin/zsh
# B02 spike on the phones: LK1 sessions authenticated by the Noise handshake (ADR-0005 candidate A,
# PROPOSED) over debug fixture keys. Run while capture-lt1.sh is capturing, with both apps built with
# the secure-session library. Fresh synthetic keys are made for this run with OpenSSL (two X25519 key
# pairs, a 32-byte PSK and a wrong PSK); they live only in this shell's variables (the key files
# are removed at once) and are never printed or logged. They reach the apps as launch arguments.
#
#   N1  gateway started with its keys, iPhone launched with its keys: PAIRING (XKpsk3) to an
#       authenticated READY.
#   N2  gateway paused 60 s (SIGSTOP via run-as, as lk1-stall-run.sh S3): after the resume the iPhone
#       reconnects with RECONNECT (KK) over the keys pinned in N1, both processes alive.
#   N3  negative: gateway force-stopped and started again with its keys; its pin died with the old
#       process, so the iPhone's RECONNECT must be refused (no READY), and the gateway must keep waiting
#       for a new connection (pauses logged, advertising again).
#   N4  iPhone relaunched with the right keys: a new process has no pin, so PAIRING to READY.
#   N5  negative: gateway restarted (no pin) and iPhone relaunched with a wrong PSK: the gateway must
#       refuse the PAIRING, and the iPhone's later RECONNECT attempts too (no READY at all).
#   N6  iPhone relaunched with the right keys: PAIRING to READY (the state left behind).
# Both apps log each handshake's mode and role ("LK1 Noise PAIRING as responder").
#
# Never locks or turns off a screen. The wired iPhone's devicectl id is read from logs/.dev17 and never
# printed. Each action is time-stamped in lk1-noise-$STAMP.log next to the capture logs.
emulate -L zsh
set -u
OUT=~/simist-work/logs
ADB=~/Library/Android/sdk/platform-tools/adb
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
DEV=$(cat $OUT/.dev17)
PKG=com.example.simcompanion.gateway.dev
APP=com.example.simcompanion.companion.dev
STAMP=$(cat $OUT/lt1-current)
LOG=$OUT/lk1-noise-$STAMP.log

ts() { python3 -c 'import datetime; print(datetime.datetime.now().strftime("%H:%M:%S.%f")[:-3])'; }
act() { print -r -- "$(ts) $1" >> $LOG; }

umask 077
TMP=$(mktemp -d $OUT/.nfx.XXXXXX)
openssl genpkey -algorithm X25519 -outform DER -out $TMP/gw.der 2>/dev/null
openssl genpkey -algorithm X25519 -outform DER -out $TMP/co.der 2>/dev/null
GW_PRIV=$(tail -c 32 $TMP/gw.der | xxd -p -c 64)
GW_PUB=$(openssl pkey -inform DER -in $TMP/gw.der -pubout -outform DER 2>/dev/null | tail -c 32 | xxd -p -c 64)
CO_PRIV=$(tail -c 32 $TMP/co.der | xxd -p -c 64)
rm -rf $TMP
PSK=$(openssl rand -hex 32)
BAD_PSK=$(openssl rand -hex 32)
for v in $GW_PRIV $GW_PUB $CO_PRIV $PSK $BAD_PSK; do
  (( ${#v} == 64 )) || { act "fixture key generation failed"; exit 1; }
done
act "noise run begins (capture $STAMP); fresh fixture keys made (not logged)"

gw_start() {
  $ADB shell am start --activity-single-top -n $PKG/com.example.simcompanion.gateway.MainActivity \
    --ez sc_link_test true --es sc_link_mode session --es sc_noise_static $GW_PRIV --es sc_noise_psk $PSK > /dev/null 2>&1
}
ios_launch() {
  xcrun devicectl device process launch --device "$DEV" --terminate-existing $APP -- \
    -sc_link_mode session -sc_noise_static $CO_PRIV -sc_noise_peer $GW_PUB -sc_noise_psk $1 > /dev/null 2>&1
  act "$2 iPhone launched rc=$?"
}
sig() {
  local pid out
  pid=$($ADB shell pidof $PKG | tr -d '\r')
  out=$($ADB shell "run-as $PKG kill -$1 $pid; echo rc=\$?" 2>&1 | tr -d '\r' | tr '\n' ' ')
  act "$2 $1 pid=$pid $out"
}
screen() {
  local k
  k=$($ADB shell 'dumpsys window | grep -m1 -oE "isKeyguardShowing=[a-z]+"' 2>/dev/null | tr -d '\r')
  act "gateway screen: $k"
}

screen
act "N1 start"
gw_start
act "N1 gateway started with fixture keys"
sleep 3
ios_launch $PSK N1
sleep 45

act "N2 pause 60 s"
sig STOP N2
sleep 60
sig CONT N2
act "N2 resumed"
sleep 75

act "N3 gateway restart"
$ADB shell am force-stop $PKG
act "N3 gateway force-stop"
sleep 3
gw_start
act "N3 gateway started with fixture keys"
sleep 75

act "N4 start"
ios_launch $PSK N4
sleep 45

act "N5 start"
$ADB shell am force-stop $PKG
act "N5 gateway force-stop"
sleep 3
gw_start
act "N5 gateway started with fixture keys"
sleep 3
ios_launch $BAD_PSK N5
sleep 75

act "N6 start"
ios_launch $PSK N6
sleep 45
screen
act "noise run ends"
