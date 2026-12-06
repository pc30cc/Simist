#!/bin/bash
# LAB-001: start the shell-uid call-audio helper on the owner's USB-connected test phone (ADR-0006 R9, D04).
# Mac/host script — NOT run by this workstream; the coordinator runs it with the owner (D15). Compatible with the Mac's
# /bin/bash 3.2 (no mapfile, no associative arrays).
#
# It ONLY does this: over an existing USB adb connection, push nothing (the helper classes are already inside the
# installed `.lab` APK), mint a one-shot token, resolve the lab app's uid, and start the helper as the shell uid with
#   adb shell CLASSPATH=<lab apk> app_process / com.example.simcompanion.lab.helper.HelperMain serve <port> <token> <uid>
# then print the helper's state.
#
# The token: printed to this terminal only (the TOKEN line, for the lab screen's Connect), never written to a file by
# this script. It is also on the helper's command line on A, visible in A's process list while the helper runs
# (docs/PRIVACY_DATA_MAP.md RT4). The helper's own output goes to /data/local/tmp/sim-lab-helper.log on A.
#
# Lifetime: the helper is started with setsid, in its own session, so it is NOT in adbd's process group. Whether it
# ends when the USB session or debugging ends is UNKNOWN until LAB-001 H5 measures it (lab-001-run.sh); until then,
# stop it by hand (the pkill below) or by rebooting A, and turn USB debugging off after the session.
#
# It NEVER turns debugging on, never uses `adb tcpip`/Wireless-debugging/self-ADB, never pairs with adbd, never
# changes any setting (LAB-001 "Forbidden"; docs/product/2tell-old-comparison.md section 3). If the only adb transport
# is a network/emulator one (no USB device), it refuses. It never prints the phone's serial or name.
#
# Exit codes (CLAUDE.md): 0 ok, 1 fail, 2 usage, 3 BLOCKED (no adb / no USB device), 4 needs owner.
set -u

APPID="${LAB_APP_ID:-com.example.simcompanion.gateway.lab}"
PORT="${LAB_PORT:-$(( 47000 + RANDOM % 2000 ))}"
HELPER_CLASS="com.example.simcompanion.lab.helper.HelperMain"

ADB_BIN="$(command -v adb 2>/dev/null || true)"
[ -n "$ADB_BIN" ] || [ ! -x "$HOME/Library/Android/sdk/platform-tools/adb" ] || ADB_BIN="$HOME/Library/Android/sdk/platform-tools/adb"
[ -n "$ADB_BIN" ] || { echo "BLOCKED: adb not on PATH."; exit 3; }

# The USB devices only: adb marks USB transports with 'usb:'; network/emulator ones do not.
USB_LIST="$("$ADB_BIN" devices -l 2>/dev/null | awk '$2 == "device" && / usb:/ {print $1}')"
USB_COUNT="$(printf '%s\n' "$USB_LIST" | awk 'NF {n++} END {print n + 0}')"
if [ "$USB_COUNT" -eq 0 ]; then
  echo "BLOCKED: no USB-connected device. This script refuses Wireless debugging / network adb by design (LAB-001)."
  echo "Connect the test phone by cable, with USB debugging enabled by the owner on the phone (never scripted)."
  exit 3
fi
if [ -n "${ANDROID_SERIAL:-}" ]; then
  printf '%s\n' "$USB_LIST" | grep -qxF -- "$ANDROID_SERIAL" \
    || { echo "BLOCKED: ANDROID_SERIAL does not name a USB-connected device."; exit 3; }
  SERIAL="$ANDROID_SERIAL"
elif [ "$USB_COUNT" -gt 1 ]; then
  echo "usage: more than one USB device; set ANDROID_SERIAL to choose one."
  exit 2
else
  SERIAL="$(printf '%s\n' "$USB_LIST" | awk 'NF {print; exit}')"
fi
adbc() { "$ADB_BIN" -s "$SERIAL" "$@"; }

# The lab APK path and the app's uid, read from the phone (the APK must already be installed by the owner).
APK="$(adbc shell pm path "$APPID" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -n1)"
if [ -z "$APK" ]; then
  echo "needs owner: the lab app ($APPID) is not installed on the USB phone. Install the lab debug APK first."
  exit 4
fi
UID_LINE="$(adbc shell dumpsys package "$APPID" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'userId=[0-9]+')"
APP_UID="${UID_LINE#userId=}"
if [ -z "$APP_UID" ]; then echo "fail: could not resolve the lab app's uid."; exit 1; fi

TOKEN="$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')"
[[ $TOKEN =~ ^[0-9a-f]{32}$ ]] || { echo "fail: could not mint the token."; exit 1; }
echo "lab helper: app=$APPID uid=$APP_UID port=$PORT (token minted; printed below to this terminal only)"

# Stop an older helper, then start detached. The class name is spelled through a shell variable so pkill never
# matches this launching shell. No setting is changed; the helper binds 127.0.0.1 only.
adbc shell "pkill -f 'com[.]example[.]simcompanion[.]lab[.]helper[.]HelperMain serve' 2>/dev/null; sleep 0.3; \
  (M=HelperMain; setsid sh -c \"CLASSPATH=$APK exec app_process / com.example.simcompanion.lab.helper.\$M serve $PORT $TOKEN $APP_UID\" \
   </dev/null >/data/local/tmp/sim-lab-helper.log 2>&1 &); sleep 1; echo launched" >/dev/null 2>&1

sleep 1
if adbc shell "pgrep -f 'com[.]example[.]simcompanion[.]lab[.]helper[.]HelperMain serve' >/dev/null" 2>/dev/null; then
  echo "serving helper: running (its lifetime after USB or debugging ends is UNKNOWN until H5)"
else
  echo "serving helper: NOT running; see /data/local/tmp/sim-lab-helper.log on A"
fi
echo "--- helper probe (read-only, H2) ---"
adbc shell "CLASSPATH=$APK app_process / $HELPER_CLASS probe" 2>&1 | sed 's/^/  /' || true

# Hand the port/token to the lab app for its own connect, as intent extras (debug build).
echo
echo "To drive from the lab app on the phone (set ANDROID_SERIAL first if more than one phone is on USB):"
echo "  adb shell am start -n $APPID/com.example.simcompanion.gateway.lab.LabActivity --ei sc_lab_port $PORT --es sc_lab_token $TOKEN"
echo "To stop the helper: adb shell pkill -f 'lab[.]helper[.]HelperMain serve'"
echo
echo "PORT=$PORT"
echo "TOKEN=$TOKEN"
exit 0
